"""Local order reads / writes. Every write is one SQLite transaction that also
queues the matching idempotent cloud mutation in `sync_outbox`."""

from __future__ import annotations

import json
import uuid
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo
from typing import Any, Optional

from .arabic import build_search_text, like_any_group, search_token_groups
from .db import HubDB, utc_now_iso
from .weighted_item import product_is_weighted

ACTIVE_STATUSES = (
    "pending",
    "processing",
    "preparing",
    "ready_for_delivery",
    "out_for_delivery",
)

# Columns the dashboard writes directly with `orders.update(...)`.
PATCHABLE_COLUMNS = frozenset(
    {
        "status",
        "preparer_name",
        "preparer_id",
        "prep_started_at",
        "prep_completed_at",
        "prep_duration_seconds",
        "taker_name",
        "taker_staff_id",
        "driver_name",
        "driver_id",
        "picked_up_at",
        "is_switched",
        "switch_reason",
        "last_switched_by",
        "last_switched_at",
        "is_on_hold",
        "hold_reason",
        "hold_started_at",
        "total_hold_seconds",
        "last_preparer_changed_by",
        "last_preparer_changed_at",
        "last_preparer_from",
        "admin_note",
        "cancellation_reason",
        "delivery_instructions",
        "address_details",
        "delivery_area",
        "fujitsu_address_id",
        "customer_name",
        "customer_phone",
        "delivery_fee",
    }
)

# Real `orders` columns sent on the first upstream insert of a hub order.
INSERT_COLUMNS = (
    "id",
    "created_at",
    "user_id",
    "pos_customer_id",
    "customer_name",
    "customer_phone",
    "address_details",
    "delivery_area",
    "delivery_fee",
    "total_amount",
    "status",
    "payment_method",
    "payment_status",
    "receipt_url",
    "order_source",
    "taker_name",
    "taker_staff_id",
    "fujitsu_address_id",
    "is_supplemental",
    "admin_note",
    "fujitsu_order_id",
    "fujitsu_customer_no",
    "pos_receipt_number",
    "fujitsu_synced_at",
    "fujitsu_status_code",
    "daily_order_number",
    "items_updated_by",
)

PAYMENT_METHODS = ("cash", "visa_on_delivery", "instapay")


class OrderError(Exception):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


def _blank(v: Any) -> Optional[str]:
    s = str(v or "").strip()
    return s or None


def _f(v: Any, default: float = 0.0) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def business_day_start(now: Optional[datetime] = None) -> datetime:
    """Local 06:00 business-day boundary (same as BusinessDay.start in Flutter)."""
    local = (now or datetime.now()).astimezone()
    start = local.replace(hour=6, minute=0, second=0, microsecond=0)
    if local < start:
        start -= timedelta(days=1)
    return start.astimezone(timezone.utc)


class OrdersService:
    def __init__(self, db: HubDB) -> None:
        self.db = db

    # ================================================================ reads
    def list_orders(
        self,
        *,
        since: Optional[str] = None,
        limit: int = 200,
        query: Optional[str] = None,
    ) -> list[dict[str, Any]]:
        """Rows shaped like `select('*, order_items(count)')`."""
        cutoff = since or business_day_start().isoformat()
        sql = (
            "SELECT data_json, item_count, daily_order_number FROM orders WHERE created_at >= ? "
            "AND origin != 'superseded'"
        )
        params: list[Any] = [cutoff]
        groups = search_token_groups(query or "", max_tokens=5)
        if groups:
            clause, like_params = like_any_group("search_text", groups)
            sql += " AND " + clause
            params.extend(like_params)
        sql += " ORDER BY created_at DESC LIMIT ?"
        params.append(max(1, min(int(limit), 1000)))
        out = []
        for r in self.db.query(sql, params):
            row = json.loads(r["data_json"])
            row["order_items"] = [{"count": int(r["item_count"] or 0)}]
            if not row.get("daily_order_number") and r.get("daily_order_number"):
                row["daily_order_number"] = r.get("daily_order_number")
            out.append(row)
        self._fill_daily_numbers(out)
        return out

    def get_order(self, order_id: str) -> dict[str, Any]:
        rows = self.db.query(
            "SELECT data_json, item_count, origin, cloud_synced, pos_state, "
            "pos_error FROM orders WHERE id = ?",
            (order_id,),
        )
        if not rows:
            raise OrderError(404, "not_found", "الطلب غير موجود على الهب")
        r = rows[0]
        row = json.loads(r["data_json"])
        row["order_items"] = [{"count": int(r["item_count"] or 0)}]
        row["_hub"] = {
            "origin": r["origin"],
            "cloud_synced": bool(r["cloud_synced"]),
            "pos_state": r["pos_state"],
            "pos_error": r["pos_error"],
        }
        return row

    def order_items(self, order_id: str) -> list[dict[str, Any]]:
        """Rows shaped like `order_items.select('…, products(…)')`."""
        rows = self.db.query(
            "SELECT i.data_json, p.data_json AS product_json "
            "FROM order_items i LEFT JOIN products p ON p.id = i.product_id "
            "WHERE i.order_id = ? ORDER BY i.created_at, i.id",
            (order_id,),
        )
        parsed: list[tuple[dict[str, Any], dict[str, Any]]] = []
        missing_barcodes: list[str] = []
        for r in rows:
            item = json.loads(r["data_json"])
            product = json.loads(r["product_json"]) if r["product_json"] else {}
            parsed.append((item, product))
            if not product:
                barcode = _blank(item.get("barcode"))
                if barcode:
                    missing_barcodes.append(barcode)
        by_barcode: dict[str, dict[str, Any]] = {}
        if missing_barcodes:
            placeholders = ",".join("?" for _ in missing_barcodes)
            for prow in self.db.query(
                "SELECT barcode, data_json FROM products "
                f"WHERE barcode IN ({placeholders})",
                tuple(missing_barcodes),
            ):
                code = _blank(prow["barcode"])
                if code and prow["data_json"]:
                    by_barcode[code] = json.loads(prow["data_json"])
        out = []
        for item, product in parsed:
            if not product:
                barcode = _blank(item.get("barcode"))
                if barcode:
                    product = by_barcode.get(barcode) or {}
            item["products"] = {
                k: product.get(k)
                for k in (
                    "name",
                    "image_url",
                    "barcode",
                    "pos_item_ean",
                    "unit",
                    "pieces",
                    "price",
                    "discount_price",
                    "is_weight_based",
                    "stock_quantity",
                    "category",
                    "subcategory",
                    "last_cost",
                )
            }
            out.append(item)
        return out

    def action_logs(self, order_id: str) -> list[dict[str, Any]]:
        rows = self.db.query(
            "SELECT data_json FROM order_action_logs WHERE order_id = ? "
            "ORDER BY created_at DESC",
            (order_id,),
        )
        return [json.loads(r["data_json"]) for r in rows]

    def receipt(self, order_id: str) -> dict[str, Any]:
        """Same JSON as `get_order_prep_receipt`, from live local order_items."""
        o = self.get_order(order_id)
        fj = _blank(o.get("fujitsu_order_id"))
        source_code = (
            1
            if str(o.get("order_source") or "").strip().lower() in ("app", "online", "1")
            else 0
        )
        fee = _f(o.get("delivery_fee"))
        fee_txt = f"{fee:.2f}"
        customer_no = str(o.get("fujitsu_customer_no") or 0)
        address_id = str(o.get("fujitsu_address_id") or 0)
        qr = (
            f"DlvOrd,001,01,{fj},{source_code},0,{customer_no},{address_id},0,{fee_txt}"
            if fj
            else None
        )
        phone2 = None
        if o.get("pos_customer_id") is not None:
            phone2 = self.db.scalar(
                "SELECT phone2 FROM customers WHERE pos_customer_id = ?",
                (o.get("pos_customer_id"),),
            )
        items = []
        for it in self.order_items(order_id):
            p = it.get("products") or {}
            grams = _f(it.get("weight_in_grams"))
            pieces = int(p.get("pieces") or 1)
            weighted = grams > 0
            price = _f(it.get("price_at_time"))
            qty = int(it.get("quantity") or 0)
            items.append(
                {
                    "id": it.get("id"),
                    "product_name": p.get("name") or "منتج",
                    "barcode": p.get("barcode"),
                    "unit": _blank(p.get("unit")),
                    "pieces": pieces,
                    "category_name": _blank(p.get("category")) or "أصناف أخرى",
                    "list_price": p.get("price"),
                    "discount_price": p.get("discount_price"),
                    "stock_quantity": p.get("stock_quantity"),
                    "image_url": p.get("image_url"),
                    "is_weight_based": pieces <= 1
                    and (product_is_weighted(p) or weighted),
                    "weight_in_grams": it.get("weight_in_grams"),
                    "quantity": 1 if weighted else qty,
                    "unit_price": round(price * 1000.0 / grams, 4) if weighted else price,
                    "line_total": price if weighted else price * qty,
                    "notes": _blank(it.get("notes")),
                }
            )
        items.sort(key=lambda x: (x["category_name"], x["product_name"]))
        return {
            "order_id": o.get("id"),
            "receipt_number": fj or o.get("pos_receipt_number"),
            "qr_payload": qr,
            "waiting_fujitsu": fj is None,
            "fujitsu_order_id": o.get("fujitsu_order_id"),
            "fujitsu_customer_no": o.get("fujitsu_customer_no"),
            "fujitsu_address_id": o.get("fujitsu_address_id"),
            "fujitsu_sync_error": o.get("fujitsu_sync_error"),
            "order_source": o.get("order_source"),
            "order_source_code": source_code,
            "commit_prices": 0,
            "pilot_no": 0,
            "branch_code": "001",
            "branch_name": "حي الزهور",
            "store_name": "سفير ماركت",
            "created_at": o.get("created_at"),
            "taker_name": o.get("taker_name"),
            "preparer_name": o.get("preparer_name"),
            "customer_name": o.get("customer_name"),
            "customer_phone": o.get("customer_phone"),
            "customer_phone2": _blank(phone2),
            "address": o.get("address_details"),
            "delivery_area": o.get("delivery_area"),
            "payment_method": o.get("payment_method"),
            "admin_note": o.get("admin_note"),
            "delivery_instructions": o.get("delivery_instructions") or [],
            "delivery_fee": fee,
            "total_amount": _f(o.get("total_amount")),
            "points_discount": _f(o.get("points_discount")),
            "points_redeemed": int(o.get("points_redeemed") or 0),
            "pos_customer_id": o.get("pos_customer_id"),
            "fujitsu_zone_id": _blank(o.get("fujitsu_zone_id")),
            "items": items,
            "_hub_sync": {
                "items_updated_at": o.get("items_updated_at"),
                "fujitsu_items_synced_at": o.get("fujitsu_items_synced_at"),
                "is_being_edited": o.get("is_being_edited"),
            },
        }

    # =============================================================== writes
    def create_order(self, payload: dict[str, Any], staff: dict[str, Any]) -> dict[str, Any]:
        """Offline-capable twin of `place_phone_order` (same pricing rules)."""
        request_id = _blank(payload.get("client_request_id"))
        if request_id:
            existing = self.db.get_state(f"req:{request_id}")
            if existing:
                return {"id": existing, "replayed": True}

        user_id = _blank(payload.get("user_id"))
        pos_customer_id = payload.get("pos_customer_id")
        name = _blank(payload.get("customer_name"))
        phone = _blank(payload.get("customer_phone"))
        if not user_id and pos_customer_id is None and not phone:
            raise OrderError(400, "customer_required", "اختر العميل أولاً")
        items_in = payload.get("items")
        if not isinstance(items_in, list) or not items_in:
            raise OrderError(400, "items_required", "أضف صنفاً واحداً على الأقل")
        fee = _f(payload.get("delivery_fee"), -1)
        if fee < 0 or fee > 500:
            raise OrderError(400, "invalid_delivery_fee", "رسوم توصيل غير صحيحة")
        method = str(payload.get("payment_method") or "cash").strip().lower()
        if method not in PAYMENT_METHODS:
            raise OrderError(400, "invalid_payment_method", "طريقة دفع غير صحيحة")
        receipt_url = _blank(payload.get("receipt_url"))
        if method == "instapay" and not receipt_url:
            raise OrderError(400, "receipt_required", "إيصال إنستاباي مطلوب")
        supplemental = bool(payload.get("is_supplemental"))
        note = _blank(payload.get("admin_note"))
        if supplemental and not note:
            note = "طلب ملحق"

        order_id = str(uuid.uuid4())
        now = utc_now_iso()
        daily_number = self._next_daily_number(now)
        lines: list[dict[str, Any]] = []
        items_total = 0.0
        for raw in items_in:
            pid = _blank((raw or {}).get("product_id"))
            prows = self.db.query(
                "SELECT id, price, discount_price FROM products WHERE id = ?", (pid,)
            )
            if not pid or not prows:
                raise OrderError(404, "product_not_found", "صنف غير موجود في الهب")
            qty = int(_f(raw.get("quantity"), 0))
            if qty < 1 or qty > 999:
                raise OrderError(400, "invalid_quantity", "كمية غير صحيحة")
            grams = raw.get("weight_in_grams")
            grams_i: Optional[int] = None
            if grams not in (None, ""):
                grams_i = int(_f(grams, 0))
                if grams_i < 1 or grams_i > 999000:
                    raise OrderError(400, "invalid_weight", "وزن غير صحيح")
                qty = 1
            p = prows[0]
            price = _f(p["price"])
            disc = _f(p["discount_price"])
            unit_price = disc if 0 < disc < price else price
            line_price = (
                round(unit_price * grams_i / 1000.0, 2) if grams_i else unit_price
            )
            items_total += line_price * qty
            lines.append(
                {
                    "id": str(uuid.uuid4()),
                    "order_id": order_id,
                    "product_id": pid,
                    "quantity": qty,
                    "price_at_time": line_price,
                    "weight_in_grams": grams_i,
                    "notes": _blank(raw.get("notes")),
                    "is_prepared": False,
                    "created_at": now,
                }
            )

        order = {
            "id": order_id,
            "created_at": now,
            "updated_at": now,
            "user_id": user_id,
            "pos_customer_id": pos_customer_id,
            "customer_name": name,
            "customer_phone": phone,
            "address_details": _blank(payload.get("address")),
            "delivery_area": _blank(payload.get("area")),
            "delivery_fee": fee,
            "total_amount": round(items_total + fee, 2),
            "status": "pending",
            "payment_method": method,
            "payment_status": "paid" if method == "instapay" else "unpaid",
            "receipt_url": receipt_url if method == "instapay" else None,
            "order_source": "phone",
            "taker_name": staff.get("name"),
            "taker_staff_id": staff.get("id"),
            "fujitsu_address_id": payload.get("fujitsu_address_id"),
            "is_supplemental": supplemental,
            "admin_note": note,
            "fujitsu_order_id": None,
            "pos_receipt_number": None,
            "is_being_edited": False,
            "points_discount": 0,
            "points_redeemed": 0,
            "delivery_instructions": payload.get("delivery_instructions") or [],
            "daily_order_number": daily_number,
            "_client_request_id": request_id,
        }
        with self.db.tx() as c:
            c.execute(
                "INSERT INTO orders(id, created_at, status, customer_name, "
                "customer_phone, total_amount, origin, cloud_synced, pos_state, "
                "item_count, local_updated_at, search_text, data_json, "
                "daily_order_number) "
                "VALUES(?,?,?,?,?,?,'hub',0,'pending',?,?,?,?,?)",
                (
                    order_id,
                    now,
                    "pending",
                    name,
                    phone,
                    order["total_amount"],
                    len(lines),
                    now,
                    build_search_text(name, phone, order["address_details"]),
                    json.dumps(order, ensure_ascii=False, default=str),
                    daily_number,
                ),
            )
            for ln in lines:
                c.execute(
                    "INSERT INTO order_items(id, order_id, product_id, quantity, "
                    "price_at_time, weight_in_grams, notes, is_prepared, "
                    "created_at, data_json) VALUES(?,?,?,?,?,?,?,?,?,?)",
                    (
                        ln["id"],
                        order_id,
                        ln["product_id"],
                        ln["quantity"],
                        ln["price_at_time"],
                        ln["weight_in_grams"],
                        ln["notes"],
                        0,
                        now,
                        json.dumps(ln, ensure_ascii=False),
                    ),
                )
            self.db.enqueue(
                c,
                entity="orders",
                action="create_local_order",
                record_id=order_id,
                payload={"order_id": order_id},
            )
            if request_id:
                c.execute(
                    "INSERT OR REPLACE INTO sync_state(key, value) VALUES(?, ?)",
                    (f"req:{request_id}", order_id),
                )
        return {"id": order_id, "replayed": False, "total_amount": order["total_amount"]}

    def _apply_local_patch(self, c: Any, order_id: str, patch: dict[str, Any]) -> dict[str, Any]:
        row = c.execute(
            "SELECT data_json FROM orders WHERE id = ?", (order_id,)
        ).fetchone()
        if row is None:
            raise OrderError(404, "not_found", "الطلب غير موجود على الهب")
        data = json.loads(row[0])
        previous_preparer = _blank(data.get("preparer_name"))
        data.update(patch)
        if (
            previous_preparer
            and not _blank(data.get("preparer_name"))
            and str(data.get("status") or "").lower() in ("cancelled", "canceled")
        ):
            data["cancelled_preparer_name"] = previous_preparer
            c.execute(
                "UPDATE orders SET cancelled_preparer_name = ? WHERE id = ?",
                (previous_preparer, order_id),
            )
        data["updated_at"] = utc_now_iso()
        c.execute(
            "UPDATE orders SET data_json = ?, status = ?, pos_receipt_number = ?, "
            "fujitsu_order_id = ?, customer_name = ?, customer_phone = ?, "
            "local_updated_at = ?, search_text = ? WHERE id = ?",
            (
                json.dumps(data, ensure_ascii=False, default=str),
                data.get("status"),
                data.get("pos_receipt_number"),
                data.get("fujitsu_order_id"),
                data.get("customer_name"),
                data.get("customer_phone"),
                utc_now_iso(),
                build_search_text(
                    data.get("customer_name"),
                    data.get("customer_phone"),
                    data.get("address_details"),
                    data.get("pos_receipt_number"),
                    data.get("fujitsu_order_id"),
                ),
                order_id,
            ),
        )
        return data

    def _check_preparer_queue(
        self, c: Any, order_id: str, patch: dict[str, Any], staff: dict[str, Any]
    ) -> None:
        from .auth import normalize_role
        from .preparer_queue import QueueBlock, check_preparer_patch, preparer_action

        if normalize_role(staff.get("role")) != "preparer":
            return
        row = c.execute(
            "SELECT data_json, item_count, daily_order_number FROM orders WHERE id = ?",
            (order_id,),
        ).fetchone()
        if row is None:
            return

        def shape(r: Any) -> dict[str, Any]:
            data = json.loads(r[0])
            data["order_items"] = [{"count": int(r[1] or 0)}]
            if not data.get("daily_order_number") and r[2]:
                data["daily_order_number"] = r[2]
            return data

        target = shape(row)
        if preparer_action(target, patch) is None:
            return
        rows = c.execute(
            "SELECT data_json, item_count, daily_order_number FROM orders "
            "WHERE created_at >= ? AND origin != 'superseded'",
            (business_day_start().isoformat(),),
        ).fetchall()
        orders = [shape(r) for r in rows]
        self._fill_daily_numbers(orders)
        for o in orders:
            if str(o.get("id")) == order_id:
                target = o
                break
        try:
            check_preparer_patch(orders, target, patch, str(staff.get("name") or ""))
        except QueueBlock as block:
            raise OrderError(409, block.code, block.message) from block

    def patch_order(
        self,
        order_id: str,
        patch: dict[str, Any],
        staff: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        bad = sorted(set(patch) - PATCHABLE_COLUMNS)
        if bad:
            raise OrderError(
                400, "column_not_allowed", f"حقول غير مسموحة عبر الهب: {', '.join(bad)}"
            )
        if not patch:
            raise OrderError(400, "empty_patch", "لا يوجد تعديل")
        local = dict(patch)
        closed_key = {"delivered": "delivered_at", "cancelled": "cancelled_at"}.get(
            str(patch.get("status") or "").strip().lower()
        )
        if closed_key:
            local.setdefault(closed_key, utc_now_iso())
        with self.db.tx() as c:
            if staff is not None:
                self._check_preparer_queue(c, order_id, patch, staff)
            data = self._apply_local_patch(c, order_id, local)
            self.db.enqueue(
                c,
                entity="orders",
                action="update",
                record_id=order_id,
                payload={"patch": patch},
            )
        return data

    def echo_cloud_patch(self, order_id: str, patch: dict[str, Any]) -> bool:
        """Mirror a write the dashboard already made on Supabase (no outbox).

        Keeps hub-served lists instant until the next pull confirms the row.
        """
        clean = {k: v for k, v in patch.items() if k in PATCHABLE_COLUMNS}
        if not clean:
            return False
        with self.db.tx() as c:
            exists = c.execute(
                "SELECT 1 FROM orders WHERE id = ?", (order_id,)
            ).fetchone()
            if exists is None:
                return False
            self._apply_local_patch(c, order_id, clean)
        return True

    def apply_bridge_patch(self, order_id: str, patch: dict[str, Any]) -> None:
        """Fujitsu write-back made offline (pos_receipt_number etc.)."""
        with self.db.tx() as c:
            self._apply_local_patch(c, order_id, patch)
            c.execute(
                "UPDATE orders SET pos_state = 'pushed', pos_error = NULL "
                "WHERE id = ? AND ? IS NOT NULL",
                (order_id, patch.get("fujitsu_order_id")),
            )
            self.db.enqueue(
                c,
                entity="orders",
                action="bridge_update",
                record_id=order_id,
                payload={"patch": patch},
            )

    def _cairo_day(self, iso: str) -> str:
        try:
            stamp = datetime.fromisoformat(iso.replace("Z", "+00:00"))
        except ValueError:
            stamp = datetime.now(timezone.utc)
        if stamp.tzinfo is None:
            stamp = stamp.replace(tzinfo=timezone.utc)
        return stamp.astimezone(ZoneInfo("Africa/Cairo")).date().isoformat()

    def _next_daily_number(self, created_at: str) -> int:
        day = self._cairo_day(created_at)
        highest = 0
        for row in self.db.query(
            "SELECT created_at, daily_order_number, data_json FROM orders"
        ):
            if self._cairo_day(str(row.get("created_at") or "")) != day:
                continue
            n = row.get("daily_order_number")
            if n is None:
                try:
                    n = json.loads(row.get("data_json") or "{}").get(
                        "daily_order_number"
                    )
                except ValueError:
                    n = None
            try:
                highest = max(highest, int(n or 0))
            except (TypeError, ValueError):
                pass
        return highest + 1

    def _fill_daily_numbers(self, orders: list[dict[str, Any]]) -> None:
        missing_days = {
            self._cairo_day(str(o.get("created_at") or ""))
            for o in orders
            if not o.get("daily_order_number")
        }
        if not missing_days:
            return
        by_day: dict[str, list[dict[str, Any]]] = {d: [] for d in missing_days}
        for row in self.db.query(
            "SELECT id, created_at, daily_order_number, data_json FROM orders"
        ):
            day = self._cairo_day(str(row.get("created_at") or ""))
            if day not in by_day:
                continue
            data = json.loads(row.get("data_json") or "{}")
            by_day[day].append(
                {
                    "id": row["id"],
                    "created_at": row.get("created_at"),
                    "daily_order_number": row.get("daily_order_number")
                    or data.get("daily_order_number"),
                }
            )
        assigned: dict[str, int] = {}
        for day, rows in by_day.items():
            rows.sort(key=lambda r: (str(r.get("created_at") or ""), str(r["id"])))
            used = {
                int(r["daily_order_number"])
                for r in rows
                if r.get("daily_order_number")
            }
            nxt = 1
            for r in rows:
                if r.get("daily_order_number"):
                    assigned[str(r["id"])] = int(r["daily_order_number"])
                    continue
                while nxt in used:
                    nxt += 1
                assigned[str(r["id"])] = nxt
                used.add(nxt)
                nxt += 1
        for order in orders:
            if not order.get("daily_order_number"):
                n = assigned.get(str(order.get("id")))
                if n:
                    order["daily_order_number"] = n

    def add_order_item(
        self,
        order_id: str,
        payload: dict[str, Any],
        staff: dict[str, Any],
    ) -> dict[str, Any]:
        staff_id = str(staff.get("sid") or staff.get("id") or "")
        rows = self.db.query("SELECT * FROM staff WHERE id = ? LIMIT 1", (staff_id,))
        from .auth import permission_keys

        keys = permission_keys(rows[0]) if rows else []
        role = str((rows[0].get("role") if rows else staff.get("role")) or "")
        allowed = role == "admin" or "__all__" in keys or "can_add_order_items" in keys
        if not allowed:
            raise OrderError(403, "forbidden", "لا تملك صلاحية إضافة صنف للطلب")
        product_id = _blank(payload.get("product_id"))
        products = self.db.query(
            "SELECT id, price, discount_price, data_json FROM products WHERE id = ?",
            (product_id,),
        )
        if not product_id or not products:
            raise OrderError(404, "product_not_found", "الصنف غير موجود")
        product = products[0]
        price = _f(product.get("price"))
        disc = _f(product.get("discount_price"))
        unit = disc if 0 < disc < price else price
        grams = payload.get("weight_in_grams")
        grams_i = int(_f(grams, 0)) if grams not in (None, "") else 0
        qty = 1 if grams_i > 0 else int(_f(payload.get("quantity"), 1))
        if qty < 1 or qty > 999:
            raise OrderError(400, "invalid_quantity", "كمية غير صحيحة")
        line_price = round(unit * grams_i / 1000.0, 2) if grams_i > 0 else unit
        item_id = str(uuid.uuid4())
        now = utc_now_iso()
        line = {
            "id": item_id,
            "order_id": order_id,
            "product_id": product_id,
            "quantity": qty,
            "price_at_time": line_price,
            "weight_in_grams": grams_i or None,
            "notes": None,
            "is_prepared": False,
            "created_at": now,
            "added_by": str(staff.get("name") or ""),
        }
        with self.db.tx() as c:
            order = c.execute(
                "SELECT data_json, item_count FROM orders WHERE id = ?", (order_id,)
            ).fetchone()
            if order is None:
                raise OrderError(404, "not_found", "الطلب غير موجود على الهب")
            data = json.loads(order[0])
            if data.get("status") in ("cancelled", "delivered") or data.get(
                "prep_completed_at"
            ):
                raise OrderError(409, "locked", "لا يمكن إضافة صنف لهذا الطلب الآن")
            c.execute(
                "INSERT INTO order_items(id, order_id, product_id, quantity, "
                "price_at_time, weight_in_grams, notes, is_prepared, created_at, data_json) "
                "VALUES(?,?,?,?,?,?,?,?,?,?)",
                (
                    item_id,
                    order_id,
                    product_id,
                    qty,
                    line_price,
                    grams_i or None,
                    None,
                    0,
                    now,
                    json.dumps(line, ensure_ascii=False),
                ),
            )
            rows = c.execute(
                "SELECT quantity, price_at_time, weight_in_grams FROM order_items "
                "WHERE order_id = ?",
                (order_id,),
            ).fetchall()
            items_total = 0.0
            for row in rows:
                items_total += float(row[1] or 0) * int(row[0] or 1)
            fee = _f(data.get("delivery_fee"))
            discount = _f(data.get("points_discount"))
            data["total_amount"] = max(0, round(items_total + fee - discount, 2))
            data["items_updated_at"] = now
            data["items_updated_by"] = str(staff.get("name") or "")
            data["item_count"] = len(rows)
            c.execute(
                "UPDATE orders SET total_amount = ?, item_count = ?, "
                "local_updated_at = ?, data_json = ? WHERE id = ?",
                (
                    data["total_amount"],
                    len(rows),
                    now,
                    json.dumps(data, ensure_ascii=False, default=str),
                    order_id,
                ),
            )
            self.db.enqueue(
                c,
                entity="order_items",
                action="add_item",
                record_id=order_id,
                payload={"item": line, "order_patch": {
                    "total_amount": data["total_amount"],
                    "items_updated_at": now,
                    "items_updated_by": data["items_updated_by"],
                }},
            )
        return {"id": item_id, "order_id": order_id, "total_amount": data["total_amount"]}

    def set_item_prepared(self, item_id: str, prepared: bool) -> dict[str, Any]:
        with self.db.tx() as c:
            row = c.execute(
                "SELECT order_id, data_json FROM order_items WHERE id = ?", (item_id,)
            ).fetchone()
            if row is None:
                raise OrderError(404, "not_found", "الصنف غير موجود على الهب")
            data = json.loads(row[1])
            data["is_prepared"] = bool(prepared)
            c.execute(
                "UPDATE order_items SET is_prepared = ?, data_json = ? WHERE id = ?",
                (1 if prepared else 0, json.dumps(data, ensure_ascii=False), item_id),
            )
            # Keyed by order id so the order's items are not re-pulled over it.
            self.db.enqueue(
                c,
                entity="order_items",
                action="set_prepared",
                record_id=str(row[0]),
                payload={"item_id": item_id, "prepared": bool(prepared)},
            )
        return data

    def add_action_log(self, payload: dict[str, Any], staff: dict[str, Any]) -> dict[str, Any]:
        order_id = _blank(payload.get("order_id"))
        action = _blank(payload.get("action_type"))
        if not order_id or not action:
            raise OrderError(400, "invalid_log", "order_id و action_type مطلوبين")
        row = {
            "id": _blank(payload.get("id")) or str(uuid.uuid4()),
            "order_id": order_id,
            "action_type": action,
            "actor_name": _blank(payload.get("actor_name")) or staff.get("name") or "غير معروف",
            "actor_role": _blank(payload.get("actor_role")) or staff.get("role"),
            "actor_staff_id": _blank(payload.get("actor_staff_id")) or staff.get("sid"),
            "previous_value": payload.get("previous_value"),
            "new_value": payload.get("new_value"),
            "reason": _blank(payload.get("reason")),
            "created_at": utc_now_iso(),
        }
        with self.db.tx() as c:
            c.execute(
                "INSERT OR IGNORE INTO order_action_logs(id, order_id, created_at, "
                "data_json) VALUES(?,?,?,?)",
                (row["id"], order_id, row["created_at"], json.dumps(row, ensure_ascii=False)),
            )
            self.db.enqueue(
                c,
                entity="order_action_logs",
                action="insert",
                record_id=row["id"],
                payload={"row": row},
            )
        return row
