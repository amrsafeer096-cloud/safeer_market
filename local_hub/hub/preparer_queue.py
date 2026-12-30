"""Preparer queue discipline for offline hub writes.

Twin of `lib/features/admin/domain/preparer_queue_rules.dart` and
`public.preparer_order_action`: max 2 unfinished orders, overdue lockout and
oldest-first claiming.
"""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Optional

MAX_PREPARER_ORDERS = 2
MAX_ORDERS_MESSAGE = (
    "⛔ وصلت للحد الأقصى (طلبين كحد أقصى للمحضر) — يجب إنهاء أحد الطلبين الحاليين أولاً"
)
BUSY_MESSAGE = (
    "لديك طلب قيد التجهيز حالياً، بدّل الأوردر أولاً أو أتمّ تجهيزه قبل بدء طلب جديد"
)
ALREADY_CLAIMED_MESSAGE = "تم استلام هذا الطلب بالفعل — تم تحديث قائمة الطلبات"

_EPOCH = datetime.min.replace(tzinfo=timezone.utc)


class QueueBlock(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def _text(v: Any) -> str:
    return str(v or "").strip()


def _int(v: Any) -> int:
    try:
        return int(round(float(v)))
    except (TypeError, ValueError):
        return 0


def _time(v: Any) -> Optional[datetime]:
    raw = _text(v)
    if not raw:
        return None
    try:
        stamp = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return None
    return stamp if stamp.tzinfo else stamp.replace(tzinfo=timezone.utc)


def status_of(order: dict[str, Any]) -> str:
    compact = _text(order.get("status")).lower().replace("_", "").replace("-", "").replace(" ", "")
    return {"new": "pending", "processing": "preparing"}.get(compact, compact)


def order_number(order: dict[str, Any]) -> str:
    daily = _int(order.get("daily_order_number"))
    return f"#{daily}" if daily > 0 else f"#{_text(order.get('id'))[:6]}"


def overdue_message(order: dict[str, Any]) -> str:
    return (
        f"⛔ لديك طلب متأخر ({order_number(order)}) — "
        "يجب إنهاؤه أولاً قبل تبديل أو استلام أي طلب آخر"
    )


def fifo_message(order: dict[str, Any]) -> str:
    return f"يجب استلام الطلب الأقدم أولاً ({order_number(order)})"


def _item_count(order: dict[str, Any]) -> int:
    items = order.get("order_items")
    if isinstance(items, list):
        if len(items) == 1 and isinstance(items[0], dict) and "count" in items[0]:
            return _int(items[0]["count"])
        return len(items)
    return _int(order.get("item_count")) or _int(order.get("prep_item_count"))


def is_overdue(order: dict[str, Any], now: datetime) -> bool:
    if order.get("is_overdue") is True:
        return True
    created = _time(order.get("created_at"))
    if created is None:
        return False
    held = max(0, _int(order.get("total_hold_seconds")))
    if order.get("is_on_hold") is True:
        started = _time(order.get("hold_started_at"))
        if started is not None:
            held += max(0, int((now - started).total_seconds()))
    elapsed = max(0, int((now - created).total_seconds() - held))
    allowed = min(45, max(10, 10 + 2 * _item_count(order))) * 60
    return elapsed > allowed


def is_waiting(order: dict[str, Any], now: datetime) -> bool:
    if status_of(order) != "pending" or _text(order.get("preparer_name")):
        return False
    if order.get("prep_completed_at") is not None:
        return False
    for key in ("scheduled_at", "scheduled_for", "scheduled_delivery_at"):
        at = _time(order.get(key))
        if at is not None and at > now:
            return False
    return True


def is_unfinished(order: dict[str, Any], name: str) -> bool:
    return (
        bool(name)
        and _text(order.get("preparer_name")) == name
        and order.get("prep_completed_at") is None
        and status_of(order) == "preparing"
    )


def _queue_key(order: dict[str, Any]) -> tuple[int, datetime, str]:
    created = _time(order.get("created_at"))
    return (0 if created else 1, created or _EPOCH, _text(order.get("id")))


def preparer_action(target: dict[str, Any], patch: dict[str, Any]) -> Optional[str]:
    """Which guarded action a preparer's PATCH represents, if any."""
    new_status = status_of(patch) if "status" in patch else ""
    if new_status == "preparing" and _text(patch.get("preparer_name")):
        return "claim"
    if patch.get("is_switched") is True:
        return "switch"
    if patch.get("is_on_hold") is True:
        return "hold"
    if _text(patch.get("preparer_name")) and _text(patch.get("preparer_name")) != _text(
        target.get("preparer_name")
    ):
        return "reassign"
    return None


def check_preparer_patch(
    orders: list[dict[str, Any]],
    target: dict[str, Any],
    patch: dict[str, Any],
    preparer_name: str,
    now: Optional[datetime] = None,
) -> None:
    """Raise [QueueBlock] when the preparer's PATCH breaks the queue rules."""
    action = preparer_action(target, patch)
    if action is None:
        return
    now = now or datetime.now(timezone.utc)
    name = _text(preparer_name)
    target_id = _text(target.get("id"))
    owned = sorted((o for o in orders if is_unfinished(o, name)), key=_queue_key)

    def workload() -> None:
        for o in owned:
            if is_overdue(o, now):
                raise QueueBlock("overdue", overdue_message(o))
        if len(owned) >= MAX_PREPARER_ORDERS:
            raise QueueBlock("max_orders", MAX_ORDERS_MESSAGE)

    if action == "reassign":
        if _text(patch.get("preparer_name")) == name:
            workload()
        elif is_unfinished(target, name) and is_overdue(target, now):
            raise QueueBlock("overdue", overdue_message(target))
        return

    if action in ("switch", "hold"):
        workload()
        return

    waiting = sorted((o for o in orders if is_waiting(o, now)), key=_queue_key)
    if not is_waiting(target, now) or not any(_text(o.get("id")) == target_id for o in waiting):
        raise QueueBlock("already_claimed", ALREADY_CLAIMED_MESSAGE)
    workload()
    if any(o.get("is_switched") is not True for o in owned):
        raise QueueBlock("busy", BUSY_MESSAGE)
    if _text(waiting[0].get("id")) != target_id:
        raise QueueBlock("fifo", fifo_message(waiting[0]))
