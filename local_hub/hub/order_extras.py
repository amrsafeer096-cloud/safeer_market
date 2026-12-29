"""Mirrors for order activity logs, closed POS invoices and substitutes."""

from __future__ import annotations

import json
import uuid
from typing import Any, Optional

from .auth import normalize_role
from .db import HubDB, utc_now_iso

ACTIVITY_TYPES = frozenset(
    {
        "item_added",
        "item_cancelled",
        "item_substituted",
        "substitute_proposed",
        "substitute_rejected",
        "qty_updated",
    }
)
ROLE_LABELS = {
    "admin": "أدمن",
    "taker": "متلقي",
    "preparer": "محضر",
    "driver": "طيار",
}
SUBSTITUTE_DECIDERS = frozenset({"admin", "taker"})


def _text(v: Any, limit: int = 500) -> Optional[str]:
    s = str(v or "").strip()
    return s[:limit] if s else None


def _dump(row: dict[str, Any]) -> str:
    return json.dumps(row, ensure_ascii=False, default=str)


def staff_role(db: HubDB, staff: dict[str, Any]) -> Optional[str]:
    """Current role from the mirrored staff row, else the signed token."""
    rows = db.query("SELECT role FROM staff WHERE id = ?", (staff.get("sid"),))
    raw = rows[0]["role"] if rows else staff.get("role")
    return normalize_role(raw)


def can_resolve_substitutes(db: HubDB, staff: dict[str, Any]) -> bool:
    return staff_role(db, staff) in SUBSTITUTE_DECIDERS


def store_activity(c: Any, row: dict[str, Any]) -> None:
    c.execute(
        "INSERT OR IGNORE INTO order_activity_logs(id, order_id, action_type, "
        "item_name, details, actor_name, actor_role, created_at) "
        "VALUES(?,?,?,?,?,?,?,?)",
        (
            str(row["id"]),
            str(row["order_id"]),
            row.get("action_type"),
            row.get("item_name"),
            row.get("details"),
            row.get("actor_name"),
            row.get("actor_role"),
            row.get("created_at") or utc_now_iso(),
        ),
    )


def activity_logs(db: HubDB, order_id: str) -> list[dict[str, Any]]:
    return db.query(
        "SELECT * FROM order_activity_logs WHERE order_id = ? "
        "ORDER BY created_at, id",
        (order_id,),
    )


def add_activity(
    db: HubDB, payload: dict[str, Any], staff: dict[str, Any]
) -> dict[str, Any]:
    from .orders_service import OrderError

    order_id = _text(payload.get("order_id"), 64)
    action = _text(payload.get("action_type"), 40)
    if not order_id or action not in ACTIVITY_TYPES:
        raise OrderError(400, "invalid_log", "order_id و action_type غير صحيحين")
    raw_id = _text(payload.get("id"), 64)
    try:
        log_id = str(uuid.UUID(raw_id)) if raw_id else str(uuid.uuid4())
    except ValueError:
        log_id = str(uuid.uuid4())
    role = staff_role(db, staff)
    row = {
        "id": log_id,
        "order_id": order_id,
        "action_type": action,
        "item_name": _text(payload.get("item_name"), 200),
        "details": _text(payload.get("details"), 1000),
        # The signed hub session is authoritative for who acted.
        "actor_name": _text(staff.get("name"), 120)
        or _text(payload.get("actor_name"), 120)
        or "غير معروف",
        "actor_role": ROLE_LABELS.get(role or "")
        or _text(payload.get("actor_role"), 40),
        "created_at": utc_now_iso(),
    }
    with db.tx() as c:
        store_activity(c, row)
        db.enqueue(
            c,
            entity="order_activity_logs",
            action="insert",
            record_id=log_id,
            payload={"row": row},
        )
    return row


def store_invoice(c: Any, row: dict[str, Any]) -> None:
    c.execute(
        "INSERT OR REPLACE INTO order_fujitsu_invoices(order_id, invoice_code, "
        "closed_at, customer_no, salesdoc, total, paid, match_status, "
        "mismatch_count, match_method, updated_at, data_json) "
        "VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
        (
            str(row["order_id"]),
            str(row.get("invoice_code") or ""),
            row.get("closed_at"),
            row.get("customer_no"),
            row.get("salesdoc"),
            row.get("total"),
            row.get("paid"),
            row.get("match_status"),
            int(row.get("mismatch_count") or 0),
            row.get("match_method"),
            row.get("updated_at") or utc_now_iso(),
            _dump(row),
        ),
    )


def order_invoice(db: HubDB, order_id: str) -> Optional[dict[str, Any]]:
    rows = db.query(
        "SELECT data_json FROM order_fujitsu_invoices WHERE order_id = ?",
        (order_id,),
    )
    if not rows:
        return None
    row = json.loads(rows[0]["data_json"])
    return None if row.get("match_status") == "unlinked" else row


def store_alternative(c: Any, row: dict[str, Any]) -> None:
    c.execute(
        "INSERT OR REPLACE INTO order_item_alternatives(id, order_id, "
        "original_order_item_id, status, created_at, available_original_qty, "
        "proposed_substitute_qty, data_json) VALUES(?,?,?,?,?,?,?,?)",
        (
            str(row["id"]),
            str(row["order_id"]),
            row.get("original_order_item_id"),
            row.get("status"),
            row.get("created_at"),
            float(row.get("available_original_qty") or 0),
            row.get("proposed_substitute_qty"),
            _dump(row),
        ),
    )


def order_alternatives(db: HubDB, order_id: str) -> list[dict[str, Any]]:
    rows = db.query(
        "SELECT data_json FROM order_item_alternatives WHERE order_id = ? "
        "ORDER BY created_at DESC",
        (order_id,),
    )
    return [json.loads(r["data_json"]) for r in rows]


def preparer_orders(
    db: HubDB,
    name: str,
    *,
    since: Optional[str] = None,
    until: Optional[str] = None,
    limit: int = 500,
) -> list[dict[str, Any]]:
    """Orders prepared by exactly [name] (cancelled ones included)."""
    who = (name or "").strip()
    if not who:
        return []
    sql = (
        "SELECT data_json, item_count, daily_order_number, cancelled_preparer_name "
        "FROM orders "
        "WHERE origin != 'superseded' AND ("
        "TRIM(COALESCE(json_extract(data_json, '$.preparer_name'), '')) = ? "
        "OR (COALESCE(TRIM(json_extract(data_json, '$.preparer_name')), '') = '' "
        "AND status IN ('cancelled', 'canceled') "
        "AND TRIM(COALESCE(json_extract(data_json, '$.cancelled_preparer_name'), "
        "cancelled_preparer_name, '')) = ?))"
    )
    params: list[Any] = [who, who]
    if since:
        sql += " AND created_at >= ?"
        params.append(since)
    if until:
        sql += " AND created_at < ?"
        params.append(until)
    sql += " ORDER BY created_at DESC LIMIT ?"
    params.append(max(1, min(int(limit), 1000)))
    out = []
    for r in db.query(sql, params):
        row = json.loads(r["data_json"])
        row["order_items"] = [{"count": int(r["item_count"] or 0)}]
        if not row.get("daily_order_number") and r.get("daily_order_number"):
            row["daily_order_number"] = r["daily_order_number"]
        if not row.get("cancelled_preparer_name") and r.get("cancelled_preparer_name"):
            row["cancelled_preparer_name"] = r["cancelled_preparer_name"]
        out.append(row)
    return out
