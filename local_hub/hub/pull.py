"""Downstream mirror: Supabase → SQLite.

`orders.updated_at` is not maintained by a trigger, so orders are pulled by
window (recent + every active status) every few seconds and diffed locally.
Rows with pending outbox mutations are never overwritten.
"""

from __future__ import annotations

import hashlib
import json
import sqlite3
import time
import traceback
from datetime import datetime, timedelta, timezone
from typing import Any, Iterable, Optional

from .arabic import build_search_text, normalize_arabic_search, phone_digits
from .cloud import Cloud
from .config import Settings
from .db import HubDB, utc_now_iso
from .order_extras import store_activity, store_alternative, store_invoice
from .weighted_item import product_is_weighted

ACTIVE_STATUSES = (
    "pending",
    "processing",
    "preparing",
    "ready_for_delivery",
    "out_for_delivery",
)
STAFF_REFRESH_SECONDS = 60
LOGS_REFRESH_SECONDS = 5
EXTRAS_REFRESH_SECONDS = 10
CUSTOMERS_INCREMENTAL_SECONDS = 15
SUPPLIERS_REFRESH_SECONDS = 180
RECENT_WINDOW_HOURS = 36


def _json(row: dict[str, Any]) -> str:
    return json.dumps(row, ensure_ascii=False, sort_keys=True, default=str)


def _digest(text: str) -> str:
    return hashlib.sha1(text.encode("utf-8")).hexdigest()


def _num(v: Any) -> Optional[float]:
    try:
        return None if v is None else float(v)
    except (TypeError, ValueError):
        return None


def _supplier_nos_text(v: Any) -> Optional[str]:
    """`[11, 23]` → `",11,23,"` (matched with LIKE '%,11,%')."""
    if not isinstance(v, (list, tuple)):
        return None
    nos = []
    for item in v:
        try:
            nos.append(str(int(item)))
        except (TypeError, ValueError):
            continue
    return f",{','.join(nos)}," if nos else None


def _bool_int(v: Any) -> Optional[int]:
    if v is None:
        return None
    return 1 if bool(v) else 0


def _chunks(items: list[Any], size: int) -> Iterable[list[Any]]:
    for i in range(0, len(items), size):
        yield items[i : i + size]


def _fts_put(c: sqlite3.Connection, table: str, rowid: int, text: str) -> None:
    c.execute(f"DELETE FROM {table} WHERE rowid = ?", (rowid,))
    c.execute(f"INSERT INTO {table}(rowid, search_text) VALUES(?, ?)", (rowid, text))


def _upsert_returning_rowid(
    c: sqlite3.Connection, table: str, key_col: str, data: dict[str, Any]
) -> int:
    cols = list(data.keys())
    placeholders = ", ".join("?" for _ in cols)
    updates = ", ".join(f"{k} = excluded.{k}" for k in cols if k != key_col)
    c.execute(
        f"INSERT INTO {table}({', '.join(cols)}) VALUES({placeholders}) "
        f"ON CONFLICT({key_col}) DO UPDATE SET {updates}",
        tuple(data[k] for k in cols),
    )
    return int(
        c.execute(
            f"SELECT rowid FROM {table} WHERE {key_col} = ?", (data[key_col],)
        ).fetchone()[0]
    )


class Mirror:
    def __init__(self, settings: Settings, db: HubDB, cloud: Cloud) -> None:
        self.s = settings
        self.db = db
        self.cloud = cloud
        self._last_staff = 0.0
        self._last_logs = 0.0
        self._last_customers_inc = 0.0
        self._last_customers_full = 0.0
        self._last_products_full = 0.0
        self._last_suppliers = 0.0
        self._last_extras = 0.0
        self._extras_skip: dict[str, float] = {}
        self._order_digests: dict[str, str] = {}
        self.last_error: Optional[str] = None
        self.bootstrapped = db.get_state("bootstrap_done") == "1"

    # ============================================================ customers
    def _customer_from_pos(self, r: dict[str, Any]) -> dict[str, Any]:
        address = (
            r.get("address")
            or r.get("full_address")
            or r.get("street_address")
            or r.get("street")
        )
        return {
            "key": f"pos:{r['id']}",
            "source": "app" if r.get("profile_id") else "pos",
            "pos_customer_id": int(r["id"]),
            "user_id": r.get("profile_id"),
            "full_name": r.get("full_name"),
            "phone": r.get("phone"),
            "phone2": r.get("phone2"),
            "phone3": r.get("phone3"),
            "phone4": r.get("phone4"),
            "phone5": r.get("phone5"),
            "notes": r.get("notes"),
            "address": address,
            "street": r.get("street") or r.get("street_address"),
            "zone": r.get("zone") or r.get("zone_name"),
            "fujitsu_zone_id": None
            if r.get("fujitsu_zone_id") is None
            else str(r.get("fujitsu_zone_id")),
            "fujitsu_customer_no": r.get("fujitsu_customer_no"),
            "last_seen": r.get("last_seen"),
            "is_deleted": 1 if r.get("is_deleted") else 0,
            "deleted_at": r.get("deleted_at"),
            "deleted_by": r.get("deleted_by"),
            "phone_digits": phone_digits(r.get("phone")),
            "search_text": build_search_text(
                r.get("full_name"),
                r.get("phone"),
                r.get("phone2"),
                r.get("phone3"),
                r.get("phone4"),
                r.get("phone5"),
                address,
                r.get("street"),
                r.get("area"),
                r.get("district"),
                r.get("landmark"),
                r.get("zone") or r.get("zone_name"),
                r.get("fujitsu_customer_no"),
            ),
        }

    def _store_customers(self, mapped: list[dict[str, Any]]) -> int:
        if not mapped:
            return 0
        pending = self.db.pending_record_ids()
        with self.db.tx() as c:
            for data in mapped:
                pos_id = data.get("pos_customer_id")
                if pos_id is not None and f"customer:{pos_id}" in pending:
                    continue
                rowid = _upsert_returning_rowid(c, "customers", "key", data)
                if self.db.has_fts:
                    _fts_put(c, "customers_fts", rowid, data["search_text"])
        return len(mapped)

    def pull_customers_full(self) -> int:
        rows = self.cloud.select_all("pos_customers", "*", order="id")
        n = self._store_customers([self._customer_from_pos(r) for r in rows])
        profiles = self.cloud.select_all(
            "profiles", "id, full_name, phone, role, staff_disabled", order="id"
        )
        app = []
        for p in profiles:
            if str(p.get("role") or "").lower() not in ("", "customer", "user"):
                continue
            app.append(
                {
                    "key": f"app:{p['id']}",
                    "source": "app",
                    "pos_customer_id": None,
                    "user_id": p["id"],
                    "full_name": p.get("full_name"),
                    "phone": p.get("phone"),
                    "phone2": None,
                    "phone3": None,
                    "phone4": None,
                    "phone5": None,
                    "notes": None,
                    "address": None,
                    "street": None,
                    "zone": None,
                    "fujitsu_zone_id": None,
                    "fujitsu_customer_no": None,
                    "last_seen": None,
                    "phone_digits": phone_digits(p.get("phone")),
                    "search_text": build_search_text(p.get("full_name"), p.get("phone")),
                }
            )
        n += self._store_customers(app)
        self._last_customers_full = time.monotonic()
        self._last_customers_inc = time.monotonic()
        return n

    def pull_customers_incremental(self) -> int:
        max_id = int(
            self.db.scalar("SELECT MAX(pos_customer_id) FROM customers") or 0
        )
        rows = self.cloud.call(
            lambda c: list(
                c.table("pos_customers")
                .select("*")
                .gt("id", max_id)
                .order("id")
                .limit(500)
                .execute()
                .data
                or []
            )
        )
        self._last_customers_inc = time.monotonic()
        return self._store_customers([self._customer_from_pos(r) for r in rows])

    # ============================================================= products
    def pull_products_full(self) -> int:
        rows = self.cloud.select_all("products", "*", order="id")
        existing = {
            r["id"]: r["data_json"]
            for r in self.db.query("SELECT id, data_json FROM products")
        }
        changed = 0
        with self.db.tx() as c:
            for r in rows:
                raw = _json(r)
                if existing.get(str(r["id"])) == raw:
                    continue
                data = {
                    "id": str(r["id"]),
                    "barcode": r.get("barcode"),
                    "item_code": r.get("pos_item_ean"),
                    "name": r.get("name"),
                    "normalized_name": normalize_arabic_search(r.get("name")),
                    "price": _num(r.get("price")),
                    "discount_price": _num(r.get("discount_price")),
                    "offer_price": _num(r.get("offer_price")),
                    "is_offer": _bool_int(r.get("is_offer")),
                    "last_cost": _num(r.get("last_cost")),
                    "stock_quantity": r.get("stock_quantity"),
                    "is_active": _bool_int(r.get("is_active")),
                    "category": r.get("category"),
                    "subcategory": r.get("subcategory"),
                    "category_id": r.get("category_id"),
                    "unit": r.get("unit"),
                    "pieces": r.get("pieces"),
                    "is_weight_based": _bool_int(product_is_weighted(r)),
                    "image_url": r.get("image_url"),
                    "updated_at": utc_now_iso(),
                    "search_text": normalize_arabic_search(
                        " ".join(
                            str(part)
                            for part in (r.get("name"), r.get("barcode"), r.get("pos_item_ean"))
                            if part
                        )
                    ),
                    "supplier_nos": _supplier_nos_text(r.get("supplier_nos")),
                    "data_json": raw,
                }
                rowid = _upsert_returning_rowid(c, "products", "id", data)
                if self.db.has_fts:
                    _fts_put(c, "products_fts", rowid, data["search_text"])
                changed += 1
        self._last_products_full = time.monotonic()
        try:
            self.pull_suppliers()
        except Exception as exc:  # optional table / older cloud schema
            print(f"[hub] suppliers pull skipped: {exc}", flush=True)
        return changed

    def pull_suppliers(self) -> int:
        """Upsert every `app_suppliers` row (new Fujitsu suppliers included)."""
        rows = self.cloud.select_all("app_suppliers", "id, name", order="id")
        self._last_suppliers = time.monotonic()
        now = utc_now_iso()
        with self.db.tx() as c:
            for r in rows:
                try:
                    sid = int(r["id"])
                except (KeyError, TypeError, ValueError):
                    continue
                c.execute(
                    "INSERT INTO suppliers(id, name, updated_at) VALUES(?, ?, ?) "
                    "ON CONFLICT(id) DO UPDATE SET name = excluded.name, "
                    "updated_at = excluded.updated_at",
                    (sid, str(r.get("name") or "").strip(), now),
                )
        return len(rows)

    # ================================================================ staff
    def pull_staff(self) -> int:
        rows = self.cloud.call(
            lambda c: list(c.table("staff").select("*").execute().data or [])
        )
        profile_ids = [str(r["profile_id"]) for r in rows if r.get("profile_id")]
        disabled: dict[str, bool] = {}
        if profile_ids:
            prof = self.cloud.call(
                lambda c: list(
                    c.table("profiles")
                    .select("id, staff_disabled")
                    .in_("id", profile_ids)
                    .execute()
                    .data
                    or []
                )
            )
            disabled = {str(p["id"]): bool(p.get("staff_disabled")) for p in prof}
        with self.db.tx() as c:
            seen = []
            for r in rows:
                sid = str(r["id"])
                seen.append(sid)
                c.execute(
                    "INSERT INTO staff(id, name, username, username_lower, "
                    "password_hash, role, phone, profile_id, permissions_json, "
                    "permissions_set, is_active, profile_disabled, updated_at) "
                    "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) "
                    "ON CONFLICT(id) DO UPDATE SET name=excluded.name, "
                    "username=excluded.username, "
                    "username_lower=excluded.username_lower, "
                    "password_hash=excluded.password_hash, role=excluded.role, "
                    "phone=excluded.phone, profile_id=excluded.profile_id, "
                    "permissions_json=excluded.permissions_json, "
                    "permissions_set=excluded.permissions_set, "
                    "is_active=excluded.is_active, "
                    "profile_disabled=excluded.profile_disabled, "
                    "updated_at=excluded.updated_at",
                    (
                        sid,
                        r.get("name"),
                        r.get("username"),
                        str(r.get("username") or "").strip().lower() or None,
                        r.get("password_hash"),
                        r.get("role"),
                        r.get("phone"),
                        r.get("profile_id"),
                        json.dumps(r.get("permissions") or []),
                        _bool_int(r.get("permissions_set")) or 0,
                        0 if r.get("is_active") is False else 1,
                        1 if disabled.get(str(r.get("profile_id") or "")) else 0,
                        utc_now_iso(),
                    ),
                )
            if seen:
                # Staff removed in the cloud must not keep logging in offline.
                c.execute(
                    f"UPDATE staff SET is_active = 0 WHERE id NOT IN "
                    f"({', '.join('?' for _ in seen)})",
                    seen,
                )
        self._last_staff = time.monotonic()
        return len(rows)

    # =============================================================== orders
    def _store_orders(
        self, rows: list[dict[str, Any]], *, force_items: bool = False
    ) -> list[str]:
        """Upsert order headers; returns ids whose items must be re-pulled."""
        blocked = self.db.pending_record_ids()
        local_unsynced = {
            r["id"]
            for r in self.db.query(
                "SELECT id FROM orders WHERE origin = 'hub' AND cloud_synced = 0"
            )
        }
        need_items: list[str] = []
        with self.db.tx() as c:
            for r in rows:
                oid = str(r["id"])
                if oid in blocked or oid in local_unsynced:
                    continue
                count = r.pop("order_items", None)
                item_count = 0
                if isinstance(count, list) and count:
                    item_count = int((count[0] or {}).get("count") or 0)
                raw = _json(r)
                dig = _digest(raw)
                if not force_items and self._order_digests.get(oid) == dig:
                    continue
                self._order_digests[oid] = dig
                c.execute(
                    "INSERT INTO orders(id, created_at, status, customer_name, "
                    "customer_phone, total_amount, pos_receipt_number, "
                    "fujitsu_order_id, origin, cloud_synced, item_count, "
                    "local_updated_at, search_text, data_json, daily_order_number) "
                    "VALUES(?,?,?,?,?,?,?,?,'cloud',1,?,?,?,?,?) "
                    "ON CONFLICT(id) DO UPDATE SET created_at=excluded.created_at, "
                    "status=excluded.status, customer_name=excluded.customer_name, "
                    "customer_phone=excluded.customer_phone, "
                    "total_amount=excluded.total_amount, "
                    "pos_receipt_number=excluded.pos_receipt_number, "
                    "fujitsu_order_id=excluded.fujitsu_order_id, "
                    "cloud_synced=1, item_count=excluded.item_count, "
                    "local_updated_at=excluded.local_updated_at, "
                    "search_text=excluded.search_text, data_json=excluded.data_json, "
                    "daily_order_number=excluded.daily_order_number",
                    (
                        oid,
                        r.get("created_at"),
                        r.get("status"),
                        r.get("customer_name"),
                        r.get("customer_phone"),
                        _num(r.get("total_amount")),
                        r.get("pos_receipt_number"),
                        r.get("fujitsu_order_id"),
                        item_count,
                        utc_now_iso(),
                        build_search_text(
                            r.get("customer_name"),
                            r.get("customer_phone"),
                            r.get("address_details"),
                            r.get("pos_receipt_number"),
                            r.get("fujitsu_order_id"),
                        ),
                        raw,
                        r.get("daily_order_number"),
                    ),
                )
                need_items.append(oid)
        return need_items

    def _store_items(self, order_ids: list[str]) -> int:
        if not order_ids:
            return 0
        blocked = self.db.pending_record_ids()
        ids = [o for o in order_ids if o not in blocked]
        total = 0
        for chunk in _chunks(ids, 60):
            rows = self.cloud.call(
                lambda c, chunk=chunk: list(
                    c.table("order_items")
                    .select("*")
                    .in_("order_id", chunk)
                    .limit(5000)
                    .execute()
                    .data
                    or []
                )
            )
            by_order: dict[str, list[dict[str, Any]]] = {o: [] for o in chunk}
            for r in rows:
                by_order.setdefault(str(r["order_id"]), []).append(r)
            with self.db.tx() as c:
                for oid, items in by_order.items():
                    # Local mirror only: replace this order's lines wholesale.
                    c.execute("DELETE FROM order_items WHERE order_id = ?", (oid,))
                    for it in items:
                        c.execute(
                            "INSERT OR REPLACE INTO order_items(id, order_id, "
                            "product_id, quantity, price_at_time, weight_in_grams, "
                            "notes, is_prepared, created_at, data_json) "
                            "VALUES(?,?,?,?,?,?,?,?,?,?)",
                            (
                                str(it["id"]),
                                oid,
                                it.get("product_id"),
                                it.get("quantity"),
                                _num(it.get("price_at_time")),
                                _num(it.get("weight_in_grams")),
                                it.get("notes"),
                                _bool_int(it.get("is_prepared")),
                                it.get("created_at"),
                                _json(it),
                            ),
                        )
                    c.execute(
                        "UPDATE orders SET item_count = ? WHERE id = ?",
                        (len(items), oid),
                    )
                    total += len(items)
        return total

    def pull_orders_window(self) -> int:
        since = (
            datetime.now(timezone.utc) - timedelta(hours=RECENT_WINDOW_HOURS)
        ).strftime("%Y-%m-%dT%H:%M:%SZ")
        active = ",".join(ACTIVE_STATUSES)
        rows = self.cloud.call(
            lambda c: list(
                c.table("orders")
                .select("*, order_items(count)")
                .or_(f"created_at.gte.{since},status.in.({active})")
                .order("created_at", desc=True)
                .limit(1000)
                .execute()
                .data
                or []
            )
        )
        changed = self._store_orders(rows)
        self._store_items(changed)
        return len(changed)

    def pull_orders_history(self, days: int) -> int:
        since = (datetime.now(timezone.utc) - timedelta(days=days)).isoformat()
        rows = self.cloud.select_all(
            "orders",
            "*, order_items(count)",
            build=lambda q: q.gte("created_at", since),
            order="created_at",
        )
        changed = self._store_orders(rows, force_items=True)
        self._store_items(changed)
        return len(changed)

    def pull_action_logs(self) -> int:
        cursor = self.db.get_state("logs_cursor") or (
            datetime.now(timezone.utc) - timedelta(days=self.s.orders_history_days)
        ).isoformat()
        rows = self.cloud.call(
            lambda c: list(
                c.table("order_action_logs")
                .select("*")
                .gte("created_at", cursor)
                .order("created_at")
                .limit(1000)
                .execute()
                .data
                or []
            )
        )
        newest = cursor
        with self.db.tx() as c:
            for r in rows:
                c.execute(
                    "INSERT OR IGNORE INTO order_action_logs(id, order_id, "
                    "created_at, data_json) VALUES(?,?,?,?)",
                    (str(r["id"]), str(r["order_id"]), r.get("created_at"), _json(r)),
                )
                if str(r.get("created_at") or "") > newest:
                    newest = str(r["created_at"])
        if newest != cursor:
            self.db.set_state("logs_cursor", newest)
        self._last_logs = time.monotonic()
        return len(rows)

    def pull_order_extras(self) -> int:
        """Activity logs, closed POS invoices and substitutes (optional tables)."""
        self._last_extras = time.monotonic()
        floor = (
            datetime.now(timezone.utc) - timedelta(days=self.s.orders_history_days)
        ).isoformat()
        total = 0
        for table, col, store in (
            ("order_activity_logs", "created_at", store_activity),
            ("order_fujitsu_invoices", "updated_at", store_invoice),
        ):
            if time.monotonic() < self._extras_skip.get(table, 0.0):
                continue
            key = f"{table}_cursor"
            cursor = self.db.get_state(key) or floor
            try:
                rows = self.cloud.call(
                    lambda c, t=table, k=col, cur=cursor: list(
                        c.table(t).select("*").gte(k, cur).order(k)
                        .limit(500).execute().data or []
                    )
                )
            except Exception:
                if not self.cloud.online:
                    raise
                self._extras_skip[table] = time.monotonic() + 300
                continue
            newest = cursor
            with self.db.tx() as c:
                for r in rows:
                    store(c, r)
                    if str(r.get(col) or "") > newest:
                        newest = str(r[col])
            if newest != cursor:
                self.db.set_state(key, newest)
            total += len(rows)

        since = (datetime.now(timezone.utc) - timedelta(hours=RECENT_WINDOW_HOURS)).isoformat()
        try:
            alts = self.cloud.call(
                lambda c: list(
                    c.table("order_item_alternatives").select("*")
                    .gte("created_at", since).order("created_at", desc=True)
                    .limit(1000).execute().data or []
                )
            )
        except Exception:
            if not self.cloud.online:
                raise
            alts = []
        with self.db.tx() as c:
            for r in alts:
                store_alternative(c, r)
        return total + len(alts)

    def pull_order(self, order_id: str) -> bool:
        """Fetch one order (any age) into the mirror."""
        rows = self.cloud.call(
            lambda c: list(
                c.table("orders").select("*, order_items(count)")
                .eq("id", order_id).limit(1).execute().data or []
            )
        )
        if not rows:
            return False
        changed = self._store_orders(rows, force_items=True)
        self._store_items(changed)
        return True

    # ================================================================ loop
    def bootstrap(self) -> None:
        """First boot: bulk mirror (idempotent; reruns refresh everything)."""
        t0 = time.monotonic()
        staff = self.pull_staff()
        customers = self.pull_customers_full()
        products = self.pull_products_full()
        orders = self.pull_orders_history(self.s.orders_history_days)
        self.pull_action_logs()
        self.db.set_state("bootstrap_done", "1")
        self.db.set_state("last_pull_at", utc_now_iso())
        self.bootstrapped = True
        print(
            f"[hub] mirror ready: staff={staff} customers={customers} "
            f"products={products} orders={orders} "
            f"({time.monotonic() - t0:.1f}s)",
            flush=True,
        )

    def tick(self) -> None:
        """One incremental pull round (called every pull_interval seconds)."""
        now = time.monotonic()
        if not self.bootstrapped:
            self.bootstrap()
            return
        self.pull_orders_window()
        if now - self._last_logs >= LOGS_REFRESH_SECONDS:
            self.pull_action_logs()
        if now - self._last_extras >= EXTRAS_REFRESH_SECONDS:
            self.pull_order_extras()
        if now - self._last_staff >= STAFF_REFRESH_SECONDS:
            self.pull_staff()
        if now - self._last_customers_inc >= CUSTOMERS_INCREMENTAL_SECONDS:
            self.pull_customers_incremental()
        if now - self._last_customers_full >= self.s.customers_refresh_minutes * 60:
            self.pull_customers_full()
        if now - self._last_products_full >= self.s.products_refresh_minutes * 60:
            self.pull_products_full()
        if now - self._last_suppliers >= SUPPLIERS_REFRESH_SECONDS:
            try:
                self.pull_suppliers()
            except Exception as exc:  # optional table / older cloud schema
                self._last_suppliers = time.monotonic()
                print(f"[hub] suppliers pull skipped: {exc}", flush=True)
        self.db.set_state("last_pull_at", utc_now_iso())
        self.db.set_state("last_cloud_sync_ok_at", utc_now_iso())

    def safe_tick(self) -> None:
        try:
            self.tick()
            self.last_error = None
        except Exception as exc:
            self.last_error = str(exc)[:300]
            if not self.cloud.online:
                return  # offline: quiet, outbox/backoff handles recovery
            traceback.print_exc()
