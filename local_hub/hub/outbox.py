"""Upstream push: `sync_outbox` → Supabase (FIFO per record, idempotent).

Hub-created orders go up in a fixed sequence so Supabase never re-pushes them
to Fujitsu or rebuilds their POS lines:
  1. insert order (is_being_edited + updated_by_fujitsu → no queue job)
  2. insert its items (skipped by the items trigger while editing)
  3. bridge-style update clearing both flags (no queue job)
  4. enqueue 'create' only when the hub has not already pushed it to the POS
All inserts are UUID-keyed upserts with ignore_duplicates, so replays are safe.
"""

from __future__ import annotations

import json
import time
import traceback
from typing import Any, Callable, Optional

from .cloud import Cloud, is_network_error
from .db import HubDB, utc_now_iso
from .orders_service import INSERT_COLUMNS

MAX_RETRIES = 8
POS_PUSH_GRACE_SECONDS = 45


def supersede_if_cloud_has_request(db: HubDB, cloud: Cloud, order: dict[str, Any]) -> bool:
    """True when `place_phone_order` already stored this client request.

    A dashboard falls back to the hub only after the cloud looked offline, but
    the RPC may still have landed. Its idempotency row then points at the real
    order, so the local copy must never reach the POS or Supabase.
    """
    request_id = str(order.get("_client_request_id") or "").strip()
    if not request_id or not cloud.online:
        return False
    res = cloud.call(
        lambda c: c.table("phone_order_submit_keys")
        .select("order_id")
        .eq("id", request_id)
        .limit(1)
        .execute()
    )
    rows = getattr(res, "data", None) or []
    if not rows:
        return False
    with db.tx() as c:
        c.execute(
            "UPDATE orders SET cloud_synced = 1, origin = 'superseded', "
            "pos_state = 'superseded', pos_error = ? WHERE id = ?",
            (f"cloud order {rows[0].get('order_id')}", str(order["id"])),
        )
    return True


class OutboxWorker:
    def __init__(
        self,
        db: HubDB,
        cloud: Cloud,
        *,
        dry_run: bool,
        pos_bridge_enabled: bool,
        bridge_call: Optional[Callable[[str, dict[str, Any]], None]] = None,
        magazine: Optional[Any] = None,
    ) -> None:
        self.magazine = magazine
        self.db = db
        self.cloud = cloud
        self.dry_run = dry_run
        self.pos_bridge_enabled = pos_bridge_enabled
        self.bridge_call = bridge_call
        self.last_error: Optional[str] = None
        self.last_flush_at: Optional[str] = None

    # ------------------------------------------------------------- helpers
    def _mark(self, mutation_id: str, **fields: Any) -> None:
        sets = ", ".join(f"{k} = ?" for k in fields)
        with self.db.tx() as c:
            c.execute(
                f"UPDATE sync_outbox SET {sets}, updated_at = ? WHERE mutation_id = ?",
                (*fields.values(), utc_now_iso(), mutation_id),
            )

    def _local_order(self, order_id: str) -> Optional[dict[str, Any]]:
        rows = self.db.query(
            "SELECT data_json, pos_state, local_updated_at, created_at "
            "FROM orders WHERE id = ?",
            (order_id,),
        )
        if not rows:
            return None
        data = json.loads(rows[0]["data_json"])
        data["_pos_state"] = rows[0]["pos_state"]
        return data

    # ----------------------------------------------------------- mutations
    def _push_create_order(self, order_id: str, created_at_epoch: float) -> bool:
        """Returns False to defer (no retry burn) while the POS push runs."""
        order = self._local_order(order_id)
        if order is None:
            raise RuntimeError("local order missing")
        if order.get("_pos_state") == "superseded" or supersede_if_cloud_has_request(
            self.db, self.cloud, order
        ):
            return True
        pos_state = order.get("_pos_state")
        has_fj = bool(str(order.get("fujitsu_order_id") or "").strip())
        if (
            self.pos_bridge_enabled
            and not has_fj
            and pos_state in (None, "pending")
            and time.time() - created_at_epoch < POS_PUSH_GRACE_SECONDS
        ):
            return False

        header = {k: order.get(k) for k in INSERT_COLUMNS if k in order}
        header["is_being_edited"] = True
        header["updated_by_fujitsu"] = True
        items = [
            json.loads(r["data_json"])
            for r in self.db.query(
                "SELECT data_json FROM order_items WHERE order_id = ?", (order_id,)
            )
        ]
        item_rows = [
            {
                k: it.get(k)
                for k in (
                    "id",
                    "order_id",
                    "product_id",
                    "quantity",
                    "price_at_time",
                    "weight_in_grams",
                    "notes",
                    "created_at",
                )
            }
            for it in items
        ]

        def _run(c: Any) -> None:
            c.table("orders").upsert(
                header, on_conflict="id", ignore_duplicates=True
            ).execute()
            if item_rows:
                c.table("order_items").upsert(
                    item_rows, on_conflict="id", ignore_duplicates=True
                ).execute()
            finish = {"is_being_edited": False, "updated_by_fujitsu": True}
            for k in (
                "fujitsu_order_id",
                "fujitsu_customer_no",
                "fujitsu_address_id",
                "pos_receipt_number",
                "fujitsu_synced_at",
                "fujitsu_status_code",
            ):
                if order.get(k) is not None:
                    finish[k] = order.get(k)
            c.table("orders").update(finish).eq("id", order_id).execute()
            if not has_fj:
                c.rpc(
                    "enqueue_fujitsu_sync",
                    {"p_order_id": order_id, "p_action": "create"},
                ).execute()

        self.cloud.call(_run)
        with self.db.tx() as c:
            c.execute(
                "UPDATE orders SET cloud_synced = 1, "
                "pos_state = CASE WHEN pos_state = 'pending' THEN 'cloud' "
                "ELSE pos_state END WHERE id = ?",
                (order_id,),
            )
        return True

    def _push_update(self, order_id: str, patch: dict[str, Any], *, bridge: bool) -> None:
        payload = dict(patch)
        if bridge:
            payload["updated_by_fujitsu"] = True
        self.cloud.call(
            lambda c: c.table("orders").update(payload).eq("id", order_id).execute()
        )

    def _push_log(self, row: dict[str, Any]) -> None:
        self.cloud.call(
            lambda c: c.table("order_action_logs")
            .upsert(row, on_conflict="id", ignore_duplicates=True)
            .execute()
        )

    def _apply(self, m: dict[str, Any]) -> bool:
        payload = json.loads(m["payload_json"])
        entity, action = m["entity"], m["action"]
        if entity == "orders" and action == "create_local_order":
            created = m["created_at"]
            try:
                from datetime import datetime

                epoch = datetime.fromisoformat(created).timestamp()
            except ValueError:
                epoch = 0.0
            return self._push_create_order(payload["order_id"], epoch)
        if entity == "orders" and action in ("update", "bridge_update"):
            self._push_update(
                m["record_id"], payload["patch"], bridge=action == "bridge_update"
            )
            return True
        if entity == "order_action_logs" and action == "insert":
            self._push_log(payload["row"])
            return True
        if entity == "order_activity_logs" and action == "insert":
            row = payload["row"]
            try:
                self.cloud.call(
                    lambda c: c.table("order_activity_logs")
                    .upsert(row, on_conflict="id", ignore_duplicates=True)
                    .execute()
                )
            except Exception as exc:
                msg = str(exc).lower()
                if "order_activity_logs" in msg and (
                    "pgrst205" in msg or "schema cache" in msg or "does not exist" in msg
                ):
                    # Migration pending: hold quietly without burning retries.
                    self._mark(m["mutation_id"], next_attempt_at=time.time() + 300)
                    return False
                raise
            return True
        if entity == "order_items" and action == "add_item":
            item = dict(payload.get("item") or {})
            patch = dict(payload.get("order_patch") or {})
            self.cloud.call(
                lambda c: c.table("order_items").upsert(item).execute()
            )
            if patch and m.get("record_id"):
                self.cloud.call(
                    lambda c: c.table("orders")
                    .update(patch)
                    .eq("id", m["record_id"])
                    .execute()
                )
            return True
        if entity == "order_items" and action == "set_prepared":
            item_id, prepared = payload["item_id"], bool(payload["prepared"])
            self.cloud.call(
                lambda c: c.table("order_items")
                .update({"is_prepared": prepared})
                .eq("id", item_id)
                .execute()
            )
            return True
        if entity == "customers" and action in ("update", "soft_delete", "restore"):
            customer_id = int(payload["id"])
            fields = dict(payload["fields"])
            self.cloud.call(
                lambda c: c.table("pos_customers")
                .update(fields)
                .eq("id", customer_id)
                .execute()
            )
            return True
        if entity == "magazine_projects" and action == "upsert":
            if self.magazine is not None:
                self.magazine.push_project(str(payload["id"]))
            return True
        if entity == "magazine_assets" and action == "upload":
            if self.magazine is not None:
                self.magazine.push_asset(str(payload["project_id"]), str(payload["name"]))
            return True
        if entity == "bridge_call":
            if self.bridge_call is None:
                return True
            self.bridge_call(action, payload)
            return True
        raise RuntimeError(f"unknown outbox mutation {entity}/{action}")

    # ---------------------------------------------------------------- flush
    def flush(self, *, limit: int = 200) -> int:
        """Drain pending mutations in order. Stops quietly when offline."""
        if self.dry_run:
            return 0
        if self.cloud.in_backoff() and not self.cloud.online:
            return 0
        now = time.time()
        rows = self.db.query(
            "SELECT * FROM sync_outbox WHERE status IN ('pending', 'failed') "
            "ORDER BY created_at, rowid LIMIT ?",
            (limit,),
        )
        done = 0
        held: set[str] = set()
        for m in rows:
            rid = m["record_id"] or m["mutation_id"]
            # Per-record FIFO: a waiting/failed mutation holds later ones back.
            if rid in held or m["status"] == "failed" or m["next_attempt_at"] > now:
                held.add(rid)
                continue
            if self.cloud.in_backoff() and not self.cloud.online:
                break
            try:
                ok = self._apply(m)
            except Exception as exc:
                if is_network_error(exc):
                    self.last_error = f"offline: {exc}"[:300]
                    break
                retries = int(m["retry_count"] or 0) + 1
                self._mark(
                    m["mutation_id"],
                    retry_count=retries,
                    last_error=str(exc)[:500],
                    status="failed" if retries >= MAX_RETRIES else "pending",
                    next_attempt_at=now + min(300, 2**retries),
                )
                self.last_error = str(exc)[:300]
                traceback.print_exc()
                held.add(rid)
                continue
            if not ok:
                held.add(rid)
                continue
            self._mark(m["mutation_id"], status="done", last_error=None)
            done += 1
        if done:
            self.last_flush_at = utc_now_iso()
            self.db.set_state("last_cloud_sync_ok_at", self.last_flush_at)
        return done

    def retry_failed(self) -> int:
        with self.db.tx() as c:
            cur = c.execute(
                "UPDATE sync_outbox SET status = 'pending', next_attempt_at = 0 "
                "WHERE status = 'failed'"
            )
            return cur.rowcount

    def status(self) -> dict[str, Any]:
        counts = {
            r["status"]: r["n"]
            for r in self.db.query(
                "SELECT status, COUNT(*) AS n FROM sync_outbox GROUP BY status"
            )
        }
        recent = self.db.query(
            "SELECT mutation_id, entity, action, record_id, status, retry_count, "
            "last_error, created_at FROM sync_outbox "
            "WHERE status IN ('pending', 'failed') ORDER BY created_at LIMIT 50"
        )
        return {
            "counts": counts,
            "pending": recent,
            "last_error": self.last_error,
            "last_flush_at": self.last_flush_at,
        }
