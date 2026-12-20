"""Hosts the existing POS loops inside the hub (single writer per machine).

* orders  → sync_orders_to_fujitsu.run_live_tick (unchanged bridge logic)
* promos  → sync_promos_to_fujitsu.process_pending (5s queue polling)
* products→ sync_direct.sync_active_with_categories (3-min stock/cost sync)

Each loop holds the same localhost port as its standalone script, so the hub
and a standalone copy can never write to Fujitsu at the same time.

Offline POS push: while Supabase is unreachable (or for orders created on the
hub that are not yet in the cloud) the bridge's own `sync_one_order` runs with
its Supabase reads/writes redirected to SQLite + outbox. It still matches
Fujitsu strictly by Reserved1 = orders.id, so a replay never duplicates.
"""

from __future__ import annotations

import json
import socket
import threading
import time
import traceback
from contextlib import contextmanager
from datetime import datetime, timezone
from typing import Any, Iterator, Optional

from .cloud import Cloud, import_bridge_module
from .config import Settings
from .db import HubDB, utc_now_iso
from .orders_service import OrdersService
from .outbox import supersede_if_cloud_has_request

LOCK_PORTS = {"orders": 47811, "promos": 47812, "products": 47813}
POS_RETRY_SECONDS = 15
# Same as sync_orders_to_fujitsu.RECEPTION_UNDO_GRACE_SECONDS: a fresh
# Reception order waits so «تراجع» can cancel it before a cashier receipt.
RECEPTION_UNDO_GRACE_SECONDS = 20


def in_reception_grace(order: dict[str, Any]) -> bool:
    if str(order.get("order_source") or "").strip().lower() != "phone":
        return False
    if str(order.get("status") or "").strip().lower() not in ("pending", "new", ""):
        return False
    raw = str(order.get("created_at") or "").strip()
    if not raw:
        return False
    try:
        created = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return False
    if created.tzinfo is None:
        created = created.replace(tzinfo=timezone.utc)
    age = (datetime.now(timezone.utc) - created).total_seconds()
    return 0 <= age < RECEPTION_UNDO_GRACE_SECONDS
FUJITSU_PROBE_SECONDS = 15
PRODUCT_SYNC_SECONDS = 180


def acquire_port_lock(name: str) -> Optional[socket.socket]:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(("127.0.0.1", LOCK_PORTS[name]))
        sock.listen(1)
    except OSError:
        sock.close()
        return None
    return sock


class BridgeHost:
    def __init__(
        self, settings: Settings, db: HubDB, cloud: Cloud, orders: OrdersService
    ) -> None:
        self.s = settings
        self.db = db
        self.cloud = cloud
        self.orders = orders
        self.bridge: Any = None
        self.fujitsu_online: Optional[bool] = None
        self.fujitsu_checked_at: Optional[str] = None
        self.fujitsu_error: Optional[str] = None
        self.loops: dict[str, str] = {}
        self._locks: dict[str, socket.socket] = {}
        self._tick_lock = threading.Lock()
        self._stop = threading.Event()
        self._last_pos_attempt: dict[str, float] = {}

    # ------------------------------------------------------------ bridge mod
    def bridge_module(self) -> Any:
        if self.bridge is None:
            self.bridge = import_bridge_module(self.s.bridge_dir, "sync_orders_to_fujitsu")
        return self.bridge

    # ------------------------------------------------------------- startup
    def start(self) -> None:
        threading.Thread(target=self._fujitsu_probe_loop, daemon=True, name="fj-probe").start()
        if self.s.dry_run:
            self.loops = {k: "dry_run" for k in LOCK_PORTS}
            return
        for name, enabled, target in (
            ("orders", self.s.run_orders_bridge, self._orders_loop),
            ("promos", self.s.run_promo_sync, self._promos_loop),
            ("products", self.s.run_product_sync, self._products_loop),
        ):
            if not enabled:
                self.loops[name] = "disabled"
                continue
            sock = acquire_port_lock(name)
            if sock is None:
                self.loops[name] = "held_by_other_process"
                print(
                    f"[hub] ⚠️ {name} loop NOT started: another process already "
                    f"holds the POS writer lock (stop the standalone script).",
                    flush=True,
                )
                continue
            self._locks[name] = sock
            self.loops[name] = "running"
            threading.Thread(target=target, daemon=True, name=f"bridge-{name}").start()

    def stop(self) -> None:
        self._stop.set()

    # ------------------------------------------------------------ fujitsu
    def _fujitsu_probe_loop(self) -> None:
        while not self._stop.is_set():
            self.probe_fujitsu()
            self._stop.wait(FUJITSU_PROBE_SECONDS)

    def probe_fujitsu(self) -> bool:
        try:
            import pyodbc

            conn = pyodbc.connect(
                self.bridge_module().connection_string, timeout=3, autocommit=True
            )
            try:
                conn.cursor().execute("SELECT 1").fetchone()
            finally:
                conn.close()
            self.fujitsu_online = True
            self.fujitsu_error = None
        except Exception as exc:
            self.fujitsu_online = False
            self.fujitsu_error = str(exc)[:300]
        self.fujitsu_checked_at = utc_now_iso()
        return bool(self.fujitsu_online)

    # --------------------------------------------------------- orders loop
    def _orders_loop(self) -> None:
        s = self.bridge_module()
        state: dict[str, Any] = {"last_staff_sync": 0.0}
        bootstrapped = False
        cashier_started = False
        while not self._stop.is_set():
            try:
                with self._tick_lock:
                    if self.cloud.online:
                        if not bootstrapped:
                            try:
                                s._ensure_claimed_invoice_codes_loaded()
                            except Exception as exc:
                                print(f"[hub] claimed invoice bootstrap: {exc}", flush=True)
                            bootstrapped = True
                        if not cashier_started:
                            s.start_cashier_fast_thread()
                            cashier_started = True
                        s.run_live_tick(state)
                    if self.fujitsu_online is not False:
                        self.push_local_orders_to_pos()
            except Exception:
                traceback.print_exc()
            self._stop.wait(float(getattr(s, "POLL_SECONDS", 5)))

    def _promos_loop(self) -> None:
        p = import_bridge_module(self.s.bridge_dir, "sync_promos_to_fujitsu")
        try:
            conn = p.connect_sql()
            cur = conn.cursor()
            p.refresh_next_prom_id(cur)
            conn.commit()
            conn.close()
        except Exception as exc:
            print(f"[hub] promo next-id refresh: {exc}", flush=True)
        while not self._stop.is_set():
            if self.cloud.online:
                try:
                    p.process_pending()
                except Exception:
                    traceback.print_exc()
            self._stop.wait(float(getattr(p, "POLL_SECONDS", 5)))

    def _products_loop(self) -> None:
        d = import_bridge_module(self.s.bridge_dir, "sync_direct")
        try:
            d._self_check_unit_stock()
        except Exception:
            traceback.print_exc()
        while not self._stop.is_set():
            if self.cloud.online and self.fujitsu_online is not False:
                try:
                    d.sync_active_with_categories(purge_missing=False)
                except Exception:
                    traceback.print_exc()
            self._stop.wait(PRODUCT_SYNC_SECONDS)

    # ----------------------------------------------------- offline pos push
    def _pos_candidates(self) -> list[dict[str, Any]]:
        """Orders that need a Fujitsu insert done locally.

        * hub-created orders not yet in the cloud (any connectivity), or
        * any mirrored order while Supabase is unreachable.
        The cloud queue handles everything else once online.
        """
        rows = self.db.query(
            "SELECT id, origin, cloud_synced, pos_state, data_json FROM orders "
            "WHERE (fujitsu_order_id IS NULL OR TRIM(fujitsu_order_id) = '') "
            "AND status NOT IN ('cancelled', 'canceled') "
            "AND created_at >= ? ORDER BY created_at LIMIT 20",
            (
                time.strftime(
                    "%Y-%m-%dT%H:%M:%S", time.gmtime(time.time() - 36 * 3600)
                ),
            ),
        )
        out = []
        for r in rows:
            data = json.loads(r["data_json"])
            if str(data.get("order_source") or "").lower() == "external":
                continue
            if str(data.get("fujitsu_order_id") or "").upper() == "SKIPPED":
                continue
            if r["origin"] == "superseded":
                continue
            if in_reception_grace(data):
                continue
            hub_unsynced = r["origin"] == "hub" and not r["cloud_synced"]
            if not hub_unsynced and self.cloud.online:
                continue
            last = self._last_pos_attempt.get(r["id"], 0.0)
            if time.time() - last < POS_RETRY_SECONDS:
                continue
            if hub_unsynced:
                try:
                    if supersede_if_cloud_has_request(self.db, self.cloud, data):
                        continue
                except Exception:
                    if self.cloud.online:
                        # Could not confirm — retry later rather than risk a duplicate.
                        self._last_pos_attempt[r["id"]] = time.time()
                        continue
            out.append(data)
        return out

    def push_local_orders_to_pos(self) -> int:
        candidates = self._pos_candidates()
        if not candidates:
            return 0
        s = self.bridge_module()
        pushed = 0
        for order in candidates:
            oid = str(order["id"])
            self._last_pos_attempt[oid] = time.time()
            with self._redirect_bridge_io(s, {oid}):
                try:
                    s.sync_one_order(order)
                    pushed += 1
                except Exception as exc:
                    with self.db.tx() as c:
                        c.execute(
                            "UPDATE orders SET pos_state = 'failed', pos_error = ? "
                            "WHERE id = ?",
                            (str(exc)[:500], oid),
                        )
        return pushed

    @contextmanager
    def _redirect_bridge_io(self, s: Any, local_ids: set[str]) -> Iterator[None]:
        """Point the bridge's Supabase touchpoints at SQLite for [local_ids]."""
        originals = {
            name: getattr(s, name)
            for name in (
                "fetch_order_items",
                "load_pos_customer_extras",
                "pos_receipt_claimed_by_other",
                "_orders_bridge_update",
                "write_back_customer_link",
            )
        }
        db = self.db
        orders = self.orders

        def fetch_order_items(order_id: str) -> list[dict[str, Any]]:
            if str(order_id) not in local_ids:
                return originals["fetch_order_items"](order_id)
            out = []
            for it in orders.order_items(str(order_id)):
                p = it.get("products") or {}
                out.append(
                    {
                        "id": it.get("id"),
                        "quantity": it.get("quantity"),
                        "price_at_time": it.get("price_at_time"),
                        "weight_in_grams": it.get("weight_in_grams"),
                        "notes": it.get("notes"),
                        "products": {
                            "name": p.get("name"),
                            "barcode": p.get("barcode"),
                            "price": p.get("price"),
                            "discount_price": p.get("discount_price"),
                        },
                    }
                )
            return out

        def load_pos_customer_extras(pos_customer_id: Any) -> Any:
            if not pos_customer_id:
                return None, None, None, None, None
            rows = db.query(
                "SELECT phone, phone2, phone3, phone4, phone5, notes FROM customers "
                "WHERE pos_customer_id = ? LIMIT 1",
                (pos_customer_id,),
            )
            if not rows:
                return None, None, None, None, None
            r = rows[0]
            mobile = s.normalize_phone(r.get("phone")) or ""
            _, p2, p3, p4, all_phones = s._distinct_phones(
                mobile, r.get("phone2"), r.get("phone3"), r.get("phone4"), r.get("phone5")
            )
            p5 = all_phones[4] if len(all_phones) > 4 else None
            notes = str(r.get("notes") or "").strip() or None
            return p2, p3, p4, p5, notes

        def pos_receipt_claimed_by_other(receipt: str, order_id: str) -> bool:
            number = str(receipt or "").strip()
            if not number:
                return False
            return bool(
                db.scalar(
                    "SELECT 1 FROM orders WHERE pos_receipt_number = ? AND id <> ? "
                    "LIMIT 1",
                    (number, str(order_id)),
                )
            )

        def orders_bridge_update(order_id: str, patch: dict[str, Any]) -> None:
            if str(order_id) not in local_ids:
                return originals["_orders_bridge_update"](order_id, patch)
            orders.apply_bridge_patch(str(order_id), dict(patch))

        def write_back_customer_link(**kwargs: Any) -> None:
            if not kwargs.get("pos_customer_id"):
                return
            with db.tx() as c:
                db.enqueue(
                    c,
                    entity="bridge_call",
                    action="write_back_customer_link",
                    record_id=f"cust:{kwargs.get('pos_customer_id')}",
                    payload=kwargs,
                )

        s.fetch_order_items = fetch_order_items
        s.load_pos_customer_extras = load_pos_customer_extras
        s.pos_receipt_claimed_by_other = pos_receipt_claimed_by_other
        s._orders_bridge_update = orders_bridge_update
        s.write_back_customer_link = write_back_customer_link
        try:
            yield
        finally:
            for name, fn in originals.items():
                setattr(s, name, fn)

    def replay_bridge_call(self, action: str, payload: dict[str, Any]) -> None:
        """Outbox replay of bridge-side cloud writes once online."""
        if action == "write_back_customer_link":
            self.bridge_module().write_back_customer_link(**payload)

    # ------------------------------------------------------- comparison
    def live_invoice_compare(self, order: dict[str, Any]) -> Optional[dict[str, Any]]:
        """Read-only: recompute finalized/net invoice lines from Fujitsu."""
        code = str(order.get("fujitsu_invoice_code") or "").strip()
        if not code or self.fujitsu_online is False:
            return None
        s = self.bridge_module()
        parts = s._parse_invoice_code_parts(code)
        if not parts:
            return None
        invoiceno, pos_id, branch, idate = parts
        conn = s.connect_sql()
        try:
            cur = conn.cursor()
            cur.execute(
                "SELECT TOP 1 invoicedate, totalvalue FROM sal_invoices WITH (NOLOCK) "
                "WHERE branch = ? AND pos_id = ? AND invoiceno = ? "
                "AND CONVERT(date, invoicedate) = CONVERT(date, ?)",
                (branch, pos_id, invoiceno, idate),
            )
            head = cur.fetchone()
            if not head:
                return None
            inv = {
                "branch": branch,
                "pos_id": pos_id,
                "invoiceno": invoiceno,
                "invoicedate": head[0],
            }
            lines = s._fetch_sal_invoice_items(cur, inv)
        finally:
            try:
                conn.rollback()
            except Exception:
                pass
            conn.close()
        goods = [ln for ln in lines if not ln.get("is_service")]
        return {
            "invoice_code": code,
            "invoice_total": round(float(head[1] or 0), 3),
            "items": goods,
        }

    def live_system_receipt(self, order: dict[str, Any]) -> Optional[dict[str, Any]]:
        """Read-only: the finalized cashier receipt for the order's invoice."""
        code = str(order.get("fujitsu_invoice_code") or "").strip()
        if not code or self.fujitsu_online is False:
            return None
        s = self.bridge_module()
        conn = s.connect_sql()
        try:
            return s.fetch_system_receipt(conn.cursor(), code)
        finally:
            try:
                conn.rollback()
            except Exception:
                pass
            conn.close()
