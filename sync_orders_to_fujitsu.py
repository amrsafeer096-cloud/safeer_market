"""
Two-way delivery-order bridge: Supabase ↔ Fujitsu POS (retail).

Parity target: TrustyDelivery (hd_orders / hd_order_items / hd_order_log /
Customers / CustomerAddresses / hd_sequence) + PosPrintouts QR.

Picks up newly placed orders (no fujitsu_order_id yet), creates/matches the
customer in Fujitsu, allocates a real daily OrderId (YYMMDD######) using the
Trusty ServerWorkingDate (GETDATE minus hd_settings «order processing
shift hours»), inserts hd_orders + hd_order_items at StatusCode=2 with
empty PickerNo/PickerName, writes hd_order_log, then writes Fujitsu ids
back to Supabase. When a preparer starts the order (status→preparing),
updates StatusCode=3 with the real PickerNo/PickerName.

Also:
  - unified App→Fujitsu queue (`fujitsu_sync_queue`) with ordered jobs:
    create / update_items / update_header / update_status /
    assign_preparer / assign_driver / cancel (idempotent + retries)
  - rebuilds hd_order_items after edits / substitutions (barcode merge)
  - syncs cancellations → StatusCode 200 + audit log
  - syncs lifecycle status transitions + audit log (Supabase → Fujitsu)
  - syncs preparer/driver reassignment (PickerNo / PilotNo only —
    no status change, anti-loop guarded via updated_by_fujitsu)
  - reverse sync: Fujitsu StatusCode / PickerNo / PilotNo → Supabase
    orders.status / preparer_name / driver_name (anti-loop guarded)
  - cashier auto-complete: when hd_orders.StatusCode reaches 4+
    («تم تجهيز الطلب» / invoice rung on POS), stamp prep_completed_at
    + prep_score_pct KPI and free the preparer
  - 2-way staff sync: Fujitsu hd_pickers ↔ staff(preparer) and
    sal_cashier(jobtype=2) pilots ↔ staff(driver)
  - on out_for_delivery/delivered writes real PilotNo/PilotName (not «طيار»)

Cashier completion signal (read-only inspect on 40.40.40.2 / retail):
  - hd_orders often STAYS at StatusCode=3 after the POS rings the delivery
    invoice (InvoiceNo/CashierNo on hd_orders stay null).
  - The real signal is retail.dbo.sal_invoices with is_delivery=1 /
    delivery=1 for the same Fujitsu CustomerNo (invoice code
    `{invoiceno}/{pos_id}/{branch}/{ddmmyy}` e.g. `1/7/101/291126`).
  - Invoice must be strictly AFTER order.created_at and within 30s
    of prep_started_at; each invoice code is claimed once
    (orders.fujitsu_invoice_code + in-memory set).
  - Match salesdoc → fujitsu_order_id first; else same customer,
    age ≤ 12h, exact total, newest-first (never yesterday steals today).
  - Cashier detection runs on a dedicated 1.5s thread with a reused
    SQL connection; heavy staff/reverse sync stays on the 5s loop.
  - Reverse sync is forward-only: never pull ready_for_delivery
    back to preparing when hd_orders is stuck at StatusCode=3.
  - StatusCode 4/5/6 on hd_orders remains a valid secondary signal.

Reuse the same SQL Server + Supabase config as sync_direct.py.
Run next to sync_direct.py:  python sync_orders_to_fujitsu.py

One-shot historical pull (Fujitsu → Supabase, no live loop):
  python sync_orders_to_fujitsu.py --backfill-orders
  python sync_orders_to_fujitsu.py --backfill-orders --days 365
  python sync_orders_to_fujitsu.py --backfill-orders --days 0   # all history
"""

from __future__ import annotations

import re
import threading
import time
import traceback
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Optional, TypeVar

import httpx
import pyodbc
from supabase import Client, create_client
from supabase.lib.client_options import SyncClientOptions

# ==========================================
# 1. إعدادات سوبابيز (نفس sync_direct.py)
# ==========================================
SUPABASE_URL = "https://jugdxfhmjakmzjvfltjv.supabase.co"
SUPABASE_KEY = (
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9."
    "eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp1Z2R4ZmhtamFrbXpqdmZsdGp2Iiwicm9sZSI6"
    "InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc5MDg1ODQ4MiwiZXhwIjoyMTA2NDM0NDgyfQ."
    "mYevkOHQRX0dYIl73LMm8XI37yd5_i5paUU23uhpUVE"
)

_T = TypeVar("_T")
_supabase_tls = threading.local()


def _is_transient_supabase_error(exc: BaseException) -> bool:
    """WinError 10035 / HTTP/2 RemoteProtocolError — recreate the client."""
    msg = str(exc).lower()
    name = type(exc).__name__.lower()
    return any(
        token in msg or token in name
        for token in (
            "10035",
            "remoteprotocolerror",
            "server disconnected",
            "connection reset",
            "connection aborted",
            "readerror",
            "writeerror",
            "broken pipe",
            "temporarily unavailable",
        )
    )


def _new_supabase_client() -> Client:
    """One HTTP/1.1 client per caller — HTTP/2 multiplex is not thread-safe."""
    http = httpx.Client(
        http2=False,
        timeout=httpx.Timeout(60.0, connect=15.0),
    )
    return create_client(
        SUPABASE_URL,
        SUPABASE_KEY,
        options=SyncClientOptions(httpx_client=http),
    )


def _close_supabase_client(client: Optional[Client]) -> None:
    if client is None:
        return
    try:
        session = getattr(client, "postgrest", None)
        session = getattr(session, "session", None) or getattr(
            client, "_session", None
        )
        # Prefer closing the httpx client we injected.
        http = getattr(client, "options", None)
        http_client = getattr(http, "httpx_client", None) if http else None
        if http_client is not None:
            http_client.close()
    except Exception:
        pass


def get_supabase() -> Client:
    client = getattr(_supabase_tls, "client", None)
    if client is None:
        client = _new_supabase_client()
        _supabase_tls.client = client
    return client


def reset_supabase() -> Client:
    """Drop the thread-local client after a protocol / socket failure."""
    old = getattr(_supabase_tls, "client", None)
    _close_supabase_client(old)
    client = _new_supabase_client()
    _supabase_tls.client = client
    return client


def supabase_call(fn: Callable[[Client], _T], *, retries: int = 2) -> _T:
    """Run [fn] with automatic client recreate on transient HTTP errors."""
    last: Optional[BaseException] = None
    for attempt in range(retries + 1):
        try:
            return fn(get_supabase())
        except Exception as exc:
            last = exc
            if attempt >= retries or not _is_transient_supabase_error(exc):
                raise
            log(
                f"⚠️ supabase transient error "
                f"(retry {attempt + 1}/{retries}): {exc}"
            )
            reset_supabase()
            time.sleep(0.25 * (attempt + 1))
    assert last is not None
    raise last


class _SupabaseProxy:
    """Module-level `supabase.table(...)` keeps working; resolves per-thread."""

    def table(self, *args: Any, **kwargs: Any) -> Any:
        return get_supabase().table(*args, **kwargs)

    def rpc(self, *args: Any, **kwargs: Any) -> Any:
        return get_supabase().rpc(*args, **kwargs)

    def __getattr__(self, name: str) -> Any:
        return getattr(get_supabase(), name)


# Back-compat name used throughout this module (now thread-local + HTTP/1.1).
supabase: Any = _SupabaseProxy()

# Queue consumer knobs (fujitsu_sync_queue).
QUEUE_BATCH_SIZE = 40
QUEUE_MAX_ATTEMPTS = 5
_QUEUE_DISABLED = False


def _orders_bridge_update(order_id: str, patch: dict[str, Any]) -> None:
    """Write App←Fujitsu watermarks without re-enqueuing (updated_by_fujitsu)."""
    if not order_id or not patch:
        return
    payload = dict(patch)
    payload["updated_by_fujitsu"] = True

    def _do(client: Client) -> None:
        try:
            client.table("orders").update(payload).eq("id", order_id).execute()
        except Exception as exc:
            msg = str(exc).lower()
            if "updated_by_fujitsu" in msg:
                slim = dict(payload)
                slim.pop("updated_by_fujitsu", None)
                client.table("orders").update(slim).eq("id", order_id).execute()
                return
            raise

    supabase_call(_do)


# ==========================================
# 2. إعدادات سيستم المحل (فوجيتسو) — نفس sync_direct.py
# ==========================================
SQL_SERVER = "40.40.40.2"
SQL_DATABASE = "retail"
SQL_USER = "sa"
SQL_PASSWORD = "retipr"

connection_string = (
    "DRIVER={ODBC Driver 18 for SQL Server};"
    f"SERVER={SQL_SERVER};DATABASE={SQL_DATABASE};"
    f"UID={SQL_USER};PWD={SQL_PASSWORD};TrustServerCertificate=yes;"
)

BRANCH_ID = 101
# Live TrustyDelivery writes TerminalNo=0 / OrderVersion=0 despite config.txt
# TerminalNo=19 — match the production write path, not the unused config value.
TERMINAL_NO = 0
ORDER_VERSION = 0
APP_VERSION = "1.0.0.56"
POLL_SECONDS = 5
# Dedicated cashier thread — keep detection under ~2s after POS print.
CASHIER_POLL_SECONDS = 1.5
# Never let stale preparing orders (yesterday) steal today's invoices.
INVOICE_MATCH_MAX_AGE_HOURS = 12
INVOICE_TOTAL_EXACT_TOLERANCE = 0.50
STAFF_SYNC_INTERVAL_SECONDS = 300
# Back-compat alias (older loops / docs referred to picker-only sync).
PICKER_SYNC_INTERVAL_SECONDS = STAFF_SYNC_INTERVAL_SECONDS
DEFAULT_PICKER_ID = 10
DEFAULT_PICKER_NAME = "محضر"
# Fujitsu pilots live in sal_cashier with jobtype=2 (PilotNo = cashier).
FUJITSU_PILOT_JOBTYPE = 2
# In sal_cashier, status=0 is the value used by currently delivering pilots.
FUJITSU_PILOT_STATUS_ACTIVE = 0
STAFF_USER_ID = 7
STAFF_USER_NAME = "سفير ماركت"

# DocType codes in hd_sequence
DOC_CUSTOMER = 101
DOC_ADDRESS = 105
DOC_ORDER = 4  # OrderTaking

# TrustyDelivery.OrderStatus
STATUS = {
    1: "جارى تلقى الطلب",
    2: "فى إنتظار التجهيز",
    3: "جارى تجهيز الطلب",
    4: "تم تجهيز الطلب",
    5: "جارى توصيل الطلب",
    6: "تم توصيل الطلب",
    7: "جارى إعادة تلقى الطلب",
    101: "تم رد الطلب للتلقى",
    102: "تم رد الطلب للتجهيز",
    200: "تم إلغاء الطلب",
    201: "تم طلب الإلغاء",
}
STATUS_WAITING_PREP = 2
STATUS_PREPARING = 3
STATUS_PREP_DONE = 4  # تم تجهيز الطلب — cashier / POS completion
STATUS_CANCELLED = 200

# Preparer KPI: 5 base minutes + 1 minute per order line.
PREP_SCORE_BASE_SECONDS = 300
PREP_SCORE_SECONDS_PER_ITEM = 60
# SQL Server wall-clock on 40.40.40.2 is Egypt local (EET, UTC+2; no DST).
EGYPT_TZ = timezone(timedelta(hours=2))

# Supabase orders.status → Fujitsu StatusCode
STATUS_MAP = {
    "pending": 2,  # we sync after preparer assigned → WaitingPicking
    "preparing": 3,
    "processing": 3,
    "ready_for_delivery": 4,
    "out_for_delivery": 5,
    "delivered": 6,
    "cancelled": 200,
    "canceled": 200,
}

# Fujitsu StatusCode → Supabase orders.status
STATUS_REVERSE_MAP = {
    1: "pending",  # جارى تلقى الطلب
    2: "pending",  # فى إنتظار التجهيز
    3: "preparing",  # جارى تجهيز الطلب
    4: "ready_for_delivery",  # تم تجهيز الطلب
    5: "out_for_delivery",  # جارى توصيل الطلب
    6: "delivered",  # تم توصيل الطلب
    7: "pending",  # جارى إعادة تلقى الطلب
    101: "pending",  # تم رد الطلب للتلقى
    102: "preparing",  # تم رد الطلب للتجهيز
    200: "cancelled",  # تم إلغاء الطلب
    201: "cancelled",  # تم طلب الإلغاء
}

# Anti-loop: last (StatusCode, PickerNo, PilotNo) we intentionally bridged
# for each Fujitsu OrderId (string). Updated after App→Fujitsu pushes and
# after Fujitsu→App pulls so the opposite direction does not echo.
_last_bridged_state: dict[str, tuple[int, int, int]] = {}

# Invoice codes already claimed by an order (e.g. "1/7/101/291126").
# Seeded from today's Supabase orders on startup; never reuse across orders.
_claimed_invoice_codes: set[str] = set()
_claimed_invoice_codes_loaded: bool = False
_FUJITSU_INVOICE_CODE_DISABLED: bool = False

# Forward-only lifecycle ranks for Fujitsu→App reverse sync.
# Never allow StatusCode=3 to pull ready_for_delivery back to preparing.
_STATUS_FORWARD_RANK: dict[str, int] = {
    "pending": 0,
    "processing": 1,
    "preparing": 2,
    "ready_for_delivery": 3,
    "out_for_delivery": 4,
    "delivered": 5,
}
# Clock-skew tolerance for invoice vs prep_started_at (seconds only).
INVOICE_PREP_START_SKEW_SECONDS = 30


def log(msg: str) -> None:
    print(f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] {msg}", flush=True)


def _bridge_tuple(
    status_code: Any, picker_no: Any = 0, pilot_no: Any = 0
) -> tuple[int, int, int]:
    def _i(v: Any) -> int:
        try:
            return int(v or 0)
        except (TypeError, ValueError):
            return 0

    return (_i(status_code), _i(picker_no), _i(pilot_no))


def _remember_bridged_state(
    fujitsu_order_id: str,
    status_code: Any,
    picker_no: Any = 0,
    pilot_no: Any = 0,
) -> None:
    key = str(fujitsu_order_id or "").strip()
    if not key or key.upper() == "SKIPPED":
        return
    _last_bridged_state[key] = _bridge_tuple(status_code, picker_no, pilot_no)


def _was_just_bridged(
    fujitsu_order_id: str,
    status_code: Any,
    picker_no: Any = 0,
    pilot_no: Any = 0,
) -> bool:
    key = str(fujitsu_order_id or "").strip()
    if not key:
        return False
    return _last_bridged_state.get(key) == _bridge_tuple(
        status_code, picker_no, pilot_no
    )


def connect_sql():
    return pyodbc.connect(connection_string, autocommit=False)


class _PersistentSqlConnection:
    """Reuse one SQL Server connection; reconnect automatically on failure."""

    def __init__(self, *, label: str = "sql") -> None:
        self._label = label
        self._conn: Any = None
        self._lock = threading.Lock()

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                try:
                    self._conn.close()
                except Exception:
                    pass
                self._conn = None

    def _ensure(self) -> Any:
        if self._conn is None:
            self._conn = connect_sql()
        return self._conn

    def run(self, fn: Callable[[Any], Any]) -> Any:
        """Call fn(cursor); reconnect once on failure."""
        with self._lock:
            last_exc: Optional[BaseException] = None
            for attempt in range(2):
                try:
                    conn = self._ensure()
                    cur = conn.cursor()
                    try:
                        return fn(cur)
                    finally:
                        try:
                            cur.close()
                        except Exception:
                            pass
                except Exception as exc:
                    last_exc = exc
                    try:
                        if self._conn is not None:
                            self._conn.close()
                    except Exception:
                        pass
                    self._conn = None
                    if attempt == 0:
                        log(
                            f"⚠️ {self._label} SQL reconnect after error: {exc}"
                        )
            assert last_exc is not None
            raise last_exc


def truncate(value: Optional[str], max_len: int, fallback: str = "") -> str:
    text = (value or "").strip() or fallback
    return text[:max_len]


def normalize_phone(raw: Optional[str]) -> str:
    if not raw:
        return ""
    digits = re.sub(r"\D+", "", str(raw))
    if digits.startswith("0020"):
        digits = "0" + digits[4:]
    elif digits.startswith("20") and len(digits) >= 11:
        digits = "0" + digits[2:]
    if len(digits) == 10 and digits.startswith("1"):
        digits = "0" + digits
    return digits[:20]


def payment_code(method: Optional[str]) -> int:
    m = (method or "").strip().lower()
    if m in ("card", "visa", "visa_on_delivery"):
        return 2
    if m in ("instapay",):
        return 3
    return 1  # نقدي / cash_on_delivery


def fujitsu_order_source(raw: Optional[str]) -> int:
    """Trusty OrderSource: 0=call center, 1=online."""
    v = (raw or "").strip().lower()
    if v in ("app", "online", "1"):
        return 1
    return 0


def item_count_of(qty: float) -> int:
    """Trusty: (Qty == (int)Qty) ? (int)Qty : 1"""
    try:
        if float(qty) == float(int(qty)):
            return int(qty)
    except (TypeError, ValueError):
        pass
    return 1


def line_qty_and_unit_price(item: dict[str, Any]) -> tuple[float, float]:
    """Return (Qty, charged unit price).

    Weight lines store price_at_time as the *line total* with quantity=1 and
    weight_in_grams set → Qty is kg fraction, unit is per-kg charged.
    Piece lines store unit price × quantity.
    """
    grams_raw = item.get("weight_in_grams")
    try:
        grams = int(grams_raw) if grams_raw is not None else 0
    except (TypeError, ValueError):
        grams = 0
    stored = float(item.get("price_at_time") or 0)
    if grams > 0:
        # Exact kg to 3 decimals (1 g = 0.001 kg) — never coerce to int/quarters.
        qty = round(grams / 1000.0, 3)
        if qty <= 0:
            qty = 0.001
        unit = stored / qty if qty else stored
        return qty, unit
    qty = float(item.get("quantity") or 1)
    if qty <= 0:
        qty = 1.0
    return qty, stored


def unit_discount_value(
    retail: float, discount_value: float, discount_type: int
) -> float:
    """Trusty ItemDiscount.CalculateItemDiscount."""
    if discount_type in (102, 3):
        return float(discount_value or 0)
    if discount_type == 101:
        return float(retail or 0) * float(discount_value or 0) / 100.0
    return 0.0


def build_qr(
    *,
    order_id: str | int,
    order_source: int,
    commit_prices: int,
    customer_no: int | str,
    address_id: int | str,
    pilot_no: int,
    delivery_fees: float,
) -> str:
    """Exact TrustyDelivery Order.GetQrCodeString."""
    fee = f"{float(delivery_fees):.2f}"
    return (
        f"DlvOrd,001,01,{order_id},{order_source},{commit_prices},"
        f"{customer_no},{address_id},{pilot_no},{fee}"
    )


def _fetch_first_row(cursor):
    """Skip non-result batches (IF/INSERT) until OUTPUT row appears."""
    while True:
        try:
            row = cursor.fetchone()
            if row is not None:
                return row
        except pyodbc.ProgrammingError:
            pass
        if not cursor.nextset():
            return None


def _fetch_last_result(cursor):
    cols, rows = None, []
    while True:
        try:
            if cursor.description:
                cols = [d[0] for d in cursor.description]
                rows = cursor.fetchall()
        except Exception:
            pass
        if not cursor.nextset():
            break
    return cols, rows


def _as_date(value: Any) -> date:
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    return date.fromisoformat(str(value)[:10])


def utc_now_iso() -> str:
    """UTC timestamp for Supabase write-backs (avoids deprecated utcnow())."""
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def order_processing_shift_hours(cursor) -> int:
    """Trusty hd_settings: «order processing shift hours» (positive hours)."""
    cursor.execute(
        """
        SELECT TOP 1 TRY_CAST(setting_value AS int)
        FROM hd_settings
        WHERE setting_name = N'order processing shift hours'
        """
    )
    row = cursor.fetchone()
    try:
        hours = int(row[0]) if row and row[0] is not None else 0
    except (TypeError, ValueError):
        hours = 0
    return abs(hours)


def sql_server_working_date(cursor) -> date:
    """Trusty ``ServerWorkingDate`` used for OrderDate / OrderId / GetPrepOrders.

    Exact Trusty filter (report §5 RefreshProcessingOrders / GetPrepOrders):
      OrderDate = CONVERT(date, DATEADD(hh, {offset}, GETDATE()))

    ``offset`` is ``-hd_settings['order processing shift hours']`` (e.g. -5), so
    until that many hours after midnight the business day is still yesterday —
    e.g. 02:30 on Nov 26 with shift=5 → working date Nov 25.

    Never use Python ``date.today()`` / ``utcnow()`` / plain ``CAST(GETDATE() AS DATE)``.
    """
    shift = order_processing_shift_hours(cursor)
    cursor.execute(
        """
        SELECT CONVERT(date, DATEADD(hh, ?, GETDATE()))
        """,
        (-shift,),
    )
    row = cursor.fetchone()
    if not row or row[0] is None:
        raise RuntimeError("SQL Server ServerWorkingDate returned no date")
    return _as_date(row[0])


def next_hd_sequence(cursor, doc_type: int, *, daily: bool) -> int:
    """Atomically increment hd_sequence and return the new Sequence value."""
    working = sql_server_working_date(cursor)
    if daily:
        cursor.execute(
            """
            IF NOT EXISTS (
                SELECT 1 FROM hd_sequence WITH (UPDLOCK, HOLDLOCK)
                WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
                  AND DocType = ? AND SequenceDate = ?
            )
            INSERT INTO hd_sequence
                (Branch, Param1, Param2, Param3, DocType, SequenceDate,
                 Sequence, ModifiedTime)
            VALUES (0, 0, 0, 0, ?, ?, 0, GETDATE());
            """,
            (doc_type, working, doc_type, working),
        )
        cursor.execute(
            """
            UPDATE hd_sequence
            SET Sequence = Sequence + 1,
                ModifiedTime = GETDATE()
            OUTPUT INSERTED.Sequence
            WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
              AND DocType = ? AND SequenceDate = ?;
            """,
            (doc_type, working),
        )
    else:
        cursor.execute(
            """
            IF NOT EXISTS (
                SELECT 1 FROM hd_sequence WITH (UPDLOCK, HOLDLOCK)
                WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
                  AND DocType = ?
            )
            INSERT INTO hd_sequence
                (Branch, Param1, Param2, Param3, DocType, SequenceDate,
                 Sequence, ModifiedTime)
            VALUES (0, 0, 0, 0, ?, ?, 0, GETDATE());
            """,
            (doc_type, doc_type, working),
        )
        cursor.execute(
            """
            UPDATE hd_sequence
            SET Sequence = Sequence + 1,
                ModifiedTime = GETDATE()
            OUTPUT INSERTED.Sequence
            WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
              AND DocType = ?;
            """,
            (doc_type,),
        )

    row = _fetch_first_row(cursor)
    if row is None:
        raise RuntimeError(f"hd_sequence returned no value for DocType={doc_type}")
    return int(row[0])


def allocate_daily_order_identity(cursor) -> tuple[int, int, date]:
    """Allocate a unique (OrderId, OrderNo, OrderDate) for DocType=4.

    Uses Trusty ServerWorkingDate (shift-hours business day). OrderNo =
    max(hd_sequence, MAX(OrderNo for that OrderDate))+1 and the resulting
    OrderId must not already exist in hd_orders.
    """
    working = sql_server_working_date(cursor)
    shift = order_processing_shift_hours(cursor)
    log(
        f"📅 ServerWorkingDate={working} "
        f"(GETDATE()-{shift}h order-processing shift)"
    )
    cursor.execute(
        """
        IF NOT EXISTS (
            SELECT 1 FROM hd_sequence WITH (UPDLOCK, HOLDLOCK)
            WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
              AND DocType = ? AND SequenceDate = ?
        )
        INSERT INTO hd_sequence
            (Branch, Param1, Param2, Param3, DocType, SequenceDate,
             Sequence, ModifiedTime)
        VALUES (0, 0, 0, 0, ?, ?, 0, GETDATE());
        """,
        (DOC_ORDER, working, DOC_ORDER, working),
    )

    cursor.execute(
        """
        SELECT ISNULL(MAX(OrderNo), 0)
        FROM hd_orders WITH (UPDLOCK, HOLDLOCK)
        WHERE CAST(OrderDate AS DATE) = ?
        """,
        (working,),
    )
    max_existing = int((cursor.fetchone() or [0])[0] or 0)

    cursor.execute(
        """
        SELECT Sequence
        FROM hd_sequence WITH (UPDLOCK, HOLDLOCK)
        WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
          AND DocType = ? AND SequenceDate = ?
        """,
        (DOC_ORDER, working),
    )
    seq_row = cursor.fetchone()
    seq_val = int(seq_row[0] or 0) if seq_row else 0

    order_no = max(seq_val, max_existing) + 1
    yymmdd = working.strftime("%y%m%d")

    for _ in range(50):
        order_id = int(f"{yymmdd}{str(order_no).zfill(6)}")
        cursor.execute(
            "SELECT 1 FROM hd_orders WHERE OrderId = ?",
            (order_id,),
        )
        if cursor.fetchone() is None:
            cursor.execute(
                """
                UPDATE hd_sequence
                SET Sequence = ?, ModifiedTime = GETDATE()
                WHERE Branch = 0 AND Param1 = 0 AND Param2 = 0 AND Param3 = 0
                  AND DocType = ? AND SequenceDate = ?
                """,
                (order_no, DOC_ORDER, working),
            )
            return order_id, order_no, working
        order_no += 1

    raise RuntimeError(
        f"Could not allocate unique OrderId for OrderDate={working}"
    )

def find_customer(cursor, phone: str) -> Optional[tuple[int, Optional[int]]]:
    if not phone:
        return None
    pattern = f"%{phone}%"
    cursor.execute(
        """
        SELECT TOP 1 CustomerNo, DefaultAddressId
        FROM Customers
        WHERE REPLACE(REPLACE(REPLACE(ISNULL(Mobile,''),'+',''),' ',''),'-','') LIKE ?
           OR REPLACE(REPLACE(REPLACE(ISNULL(Phone1,''),'+',''),' ',''),'-','') LIKE ?
           OR REPLACE(REPLACE(REPLACE(ISNULL(Phone2,''),'+',''),' ',''),'-','') LIKE ?
           OR REPLACE(REPLACE(REPLACE(ISNULL(Phone3,''),'+',''),' ',''),'-','') LIKE ?
        ORDER BY CustomerNo DESC
        """,
        (pattern, pattern, pattern, pattern),
    )
    row = cursor.fetchone()
    if not row:
        return None
    return int(row[0]), (int(row[1]) if row[1] is not None else None)


def _distinct_phones(
    primary: Optional[str], *secondaries: Optional[str]
) -> tuple[Optional[str], Optional[str], Optional[str], Optional[str], list[str]]:
    """Mobile + up to 3 Fujitsu secondaries; also return all distinct phones.

    Fujitsu Customers has Mobile + Phone1..Phone3 (4 slots). Extra numbers
    (5th) are returned in ``all_phones`` for AddressPhones.
    """
    mobile = truncate(normalize_phone(primary) or (primary or ""), 20) or None
    seen = {mobile} if mobile else set()
    extras: list[str] = []
    all_phones: list[str] = ([mobile] if mobile else [])
    for raw in secondaries:
        normalized = normalize_phone(raw) or (str(raw).strip() if raw else "")
        p = truncate(normalized, 20) or None
        if not p or p in seen:
            continue
        seen.add(p)
        extras.append(p)
        all_phones.append(p)
    p1 = extras[0] if len(extras) > 0 else None
    p2 = extras[1] if len(extras) > 1 else None
    p3 = extras[2] if len(extras) > 2 else None
    return mobile, p1, p2, p3, all_phones


def update_customer_phones(
    cursor,
    *,
    customer_no: int,
    phone: str,
    phone2: Optional[str] = None,
    phone3: Optional[str] = None,
    phone4: Optional[str] = None,
    phone5: Optional[str] = None,
    name: Optional[str] = None,
    notes: Optional[str] = None,
) -> None:
    """Update Fujitsu customer phones without duplicating Mobile into Phone1."""
    mobile, p1, p2, p3, _ = _distinct_phones(
        phone, phone2, phone3, phone4, phone5
    )
    display = truncate(name or "", 200) or None
    comments = truncate(notes or "", 500) or None
    try:
        cursor.execute(
            """
            UPDATE Customers
            SET ArabicName = COALESCE(?, ArabicName),
                EnglishName = COALESCE(?, EnglishName),
                Mobile = COALESCE(?, Mobile),
                Phone1 = ?,
                Phone2 = ?,
                Phone3 = ?,
                Notes = CASE WHEN ? IS NULL THEN Notes ELSE ? END,
                ModifiedBy = ?,
                DateModified = GETDATE(),
                last_modified_time = GETDATE()
            WHERE CustomerNo = ?
            """,
            (
                display,
                display,
                mobile,
                p1,
                p2,
                p3,
                comments,
                comments,
                STAFF_USER_ID,
                customer_no,
            ),
        )
    except Exception as exc:
        log(f"⚠️ could not update customer {customer_no}: {exc}")


def insert_customer_address(
    cursor,
    *,
    address_id: int,
    customer_no: int,
    address: str,
    phones: str = "",
    is_primary: int = 0,
    zone_id: int = 2,
    zone_name: str = "الحى السابع",
    town_name: str = "مدينة نصر",
    gov_name: str = "القاهرة",
    building: str = "",
    floor: str = "",
    apartment: str = "",
    landmark: str = "",
    title: str = "",
) -> None:
    street = truncate(address, 2000, "بدون عنوان")
    full = truncate(address, 3000, street)
    cursor.execute(
        """
        INSERT INTO CustomerAddresses (
            AddressId, CustomerNo, Title,
            CountryId, CountryName,
            GovId, GovName, TownId, TownName,
            CityId, CityName,
            Building, Floor, Apartment, Landmark,
            StreetAddress, FullAddress, AddressPhones,
            IsPrimary, BranchId, AddedFrom, IsDisabled,
            NeedsConfirmation, IsConfirmed,
            AppVersion, DateCreated, DateModified,
            SourceRowVersion, CreatedRowVersion, CreatedAt, ModifiedAt,
            last_modified_time
        ) VALUES (
            ?, ?, ?,
            0, N'مصر',
            1, ?, 1, ?,
            ?, ?,
            ?, ?, ?, ?,
            ?, ?, ?,
            ?, ?, 0, 0,
            0, 0,
            ?, GETDATE(), GETDATE(),
            0, 0, 0, 0,
            GETDATE()
        )
        """,
        (
            address_id,
            customer_no,
            truncate(title, 100) or None,
            gov_name,
            town_name,
            zone_id,
            zone_name,
            truncate(building, 50) or None,
            truncate(floor, 50) or None,
            truncate(apartment, 50) or None,
            truncate(landmark, 200) or None,
            street,
            full,
            truncate(phones, 100) or None,
            int(is_primary),
            BRANCH_ID,
            APP_VERSION,
        ),
    )


def create_customer(
    cursor,
    *,
    name: str,
    phone: str,
    address: str,
    phone2: Optional[str] = None,
    phone3: Optional[str] = None,
    phone4: Optional[str] = None,
    phone5: Optional[str] = None,
    notes: Optional[str] = None,
) -> tuple[int, int]:
    seq_cust = next_hd_sequence(cursor, DOC_CUSTOMER, daily=False)
    customer_no = 2000000 + seq_cust
    seq_addr = next_hd_sequence(cursor, DOC_ADDRESS, daily=False)
    address_id = seq_addr

    display_name = truncate(name, 200, "عميل")
    mobile, p1, p2, p3, all_phones = _distinct_phones(
        phone, phone2, phone3, phone4, phone5
    )
    phone_blob = " - ".join(all_phones)

    cursor.execute(
        """
        INSERT INTO Customers (
            CustomerNo, ArabicName, EnglishName,
            CustomerType, CompanyId, BranchId,
            IsDisabled, RegistrationDate, CreatedFrom,
            Mobile, Phone1, Phone2, Phone3, DefaultAddressId, CustomerCategory,
            Notes, CreatedBy, ModifiedBy, AppVersion,
            DateCreated, DateModified,
            SourceRowVersion, CreatedRowVersion, CreatedAt, ModifiedAt,
            last_modified_time
        ) VALUES (
            ?, ?, ?,
            1, 0, 0,
            0, GETDATE(), 1,
            ?, ?, ?, ?, ?, 0,
            ?, ?, ?, ?,
            GETDATE(), GETDATE(),
            0, 0, 0, 0,
            GETDATE()
        )
        """,
        (
            customer_no,
            display_name,
            display_name,
            mobile,
            p1,  # distinct secondary only — never copy Mobile
            p2,
            p3,
            address_id,
            truncate(notes or "", 500) or None,
            STAFF_USER_ID,
            STAFF_USER_ID,
            APP_VERSION,
        ),
    )
    insert_customer_address(
        cursor,
        address_id=address_id,
        customer_no=customer_no,
        address=address,
        phones=phone_blob,
        is_primary=1,
        title="افتراضي",
    )
    return customer_no, address_id


def find_matching_address(
    cursor, *, customer_no: int, address: str
) -> Optional[int]:
    full = truncate(address, 3000, "").strip()
    if not full:
        return None
    cursor.execute(
        """
        SELECT AddressId, FullAddress, StreetAddress
        FROM CustomerAddresses
        WHERE CustomerNo = ? AND ISNULL(IsDisabled, 0) = 0
        ORDER BY AddressId DESC
        """,
        (customer_no,),
    )
    for row in cursor.fetchall() or []:
        existing = (str(row[1] or "").strip() or str(row[2] or "").strip())
        if existing == full:
            return int(row[0])
    return None


def ensure_address(
    cursor,
    *,
    customer_no: int,
    address_id: Optional[int],
    address: str,
    phones: str = "",
) -> int:
    """
    Resolve Fujitsu AddressId for an order.

    Prefer the exact selected ``address_id`` when it belongs to this customer
    (order-taking may choose a non-default address). Only create a new row when
    no matching id/text exists.
    """
    full = truncate(address, 3000, "بدون عنوان")
    if address_id:
        cursor.execute(
            """
            SELECT AddressId, FullAddress, StreetAddress
            FROM CustomerAddresses
            WHERE AddressId = ?
              AND CustomerNo = ?
              AND ISNULL(IsDisabled, 0) = 0
            """,
            (address_id, customer_no),
        )
        row = cursor.fetchone()
        if row:
            # Trust the taker's chosen AddressId even when the printed text
            # differs slightly from FullAddress (structured vs free-form).
            return int(row[0])

        # Id may exist under another customer — fall through to match/create.
        cursor.execute(
            "SELECT FullAddress, StreetAddress FROM CustomerAddresses WHERE AddressId = ?",
            (address_id,),
        )
        orphan = cursor.fetchone()
        if orphan and not (address or "").strip():
            return int(address_id)

    matched = find_matching_address(
        cursor, customer_no=customer_no, address=address
    )
    if matched is not None:
        return matched

    seq_addr = next_hd_sequence(cursor, DOC_ADDRESS, daily=False)
    new_id = seq_addr
    insert_customer_address(
        cursor,
        address_id=new_id,
        customer_no=customer_no,
        address=address,
        phones=phones,
        is_primary=0,
    )
    # Do NOT overwrite Customers.DefaultAddressId — the order may use a
    # secondary address while the Fujitsu default stays unchanged.
    return new_id


def load_pos_customer_extras(
    pos_customer_id: Any,
) -> tuple[Optional[str], Optional[str], Optional[str], Optional[str], Optional[str]]:
    """phone2..phone5 / notes from Supabase pos_customers."""
    if not pos_customer_id:
        return None, None, None, None, None
    try:
        res = (
            supabase.table("pos_customers")
            .select("phone, phone2, phone3, phone4, phone5, notes")
            .eq("id", pos_customer_id)
            .limit(1)
            .execute()
        )
        rows = res.data or []
        if not rows:
            return None, None, None, None, None
        row = rows[0]
        mobile = normalize_phone(row.get("phone")) or ""
        _, p2, p3, p4, all_phones = _distinct_phones(
            mobile,
            row.get("phone2"),
            row.get("phone3"),
            row.get("phone4"),
            row.get("phone5"),
        )
        p5 = all_phones[4] if len(all_phones) > 4 else None
        notes = (str(row.get("notes") or "").strip() or None)
        return p2, p3, p4, p5, notes
    except Exception as exc:
        log(f"⚠️ pos_customers extras lookup failed: {exc}")
        return None, None, None, None, None


def write_back_customer_link(
    *,
    pos_customer_id: Any,
    customer_no: int,
    address_id: int,
    address: str,
) -> None:
    if not pos_customer_id:
        return
    try:
        supabase.table("pos_customers").update(
            {
                "fujitsu_customer_no": customer_no,
                "synced_to_fujitsu": True,
            }
        ).eq("id", pos_customer_id).execute()
    except Exception as exc:
        log(f"⚠️ pos_customers fujitsu_customer_no write-back failed: {exc}")
    try:
        res = (
            supabase.table("customer_addresses")
            .select("id, address")
            .eq("pos_customer_id", pos_customer_id)
            .execute()
        )
        for row in res.data or []:
            if (str(row.get("address") or "").strip() == (address or "").strip()):
                supabase.table("customer_addresses").update(
                    {"fujitsu_address_id": address_id}
                ).eq("id", row["id"]).execute()
                break
    except Exception as exc:
        log(f"⚠️ customer_addresses fujitsu_address_id write-back failed: {exc}")


def match_picker_optional(
    cursor, preparer_name: str
) -> Optional[tuple[int, str]]:
    name = (preparer_name or "").strip()
    if not name:
        return None
    cursor.execute(
        """
        SELECT TOP 1 picker_id, picker_arabic_name
        FROM hd_pickers
        WHERE LTRIM(RTRIM(picker_arabic_name)) = ?
        """,
        (name,),
    )
    row = cursor.fetchone()
    if row:
        return int(row[0]), truncate(str(row[1] or name).strip(), 150, name)
    cursor.execute(
        """
        SELECT TOP 1 picker_id, picker_arabic_name
        FROM hd_pickers
        WHERE picker_arabic_name LIKE ?
        """,
        (f"%{name}%",),
    )
    row = cursor.fetchone()
    if row:
        return int(row[0]), truncate(str(row[1] or name).strip(), 150, name)
    return None


def match_picker(cursor, preparer_name: str) -> tuple[int, str]:
    found = match_picker_optional(cursor, preparer_name)
    if found:
        return found
    return DEFAULT_PICKER_ID, DEFAULT_PICKER_NAME


def _staff_picker_no(preparer_name: str) -> Optional[int]:
    """Exact PickerNo stored on Supabase staff after hd_pickers sync."""
    name = (preparer_name or "").strip()
    if not name:
        return None
    try:
        res = (
            supabase.table("staff")
            .select("fujitsu_picker_no, name")
            .eq("role", "preparer")
            .eq("name", name)
            .not_.is_("fujitsu_picker_no", "null")
            .limit(1)
            .execute()
        )
        rows = res.data or []
        if not rows:
            # Trim / soft match on name (Fujitsu names often have trailing spaces).
            res = (
                supabase.table("staff")
                .select("fujitsu_picker_no, name")
                .eq("role", "preparer")
                .not_.is_("fujitsu_picker_no", "null")
                .limit(200)
                .execute()
            )
            needle = name.casefold()
            rows = [
                r
                for r in (res.data or [])
                if str(r.get("name") or "").strip().casefold() == needle
            ]
        if not rows:
            return None
        raw = rows[0].get("fujitsu_picker_no")
        return int(raw) if raw is not None else None
    except Exception as exc:
        log(f"⚠️ staff fujitsu_picker_no lookup failed: {exc}")
        return None


def resolve_picker(
    cursor, preparer_name: str, *, allow_default: bool = True
) -> tuple[int, str]:
    """Prefer synced staff.fujitsu_picker_no, else match hd_pickers by name.

    When [allow_default] is False (preparer start), never fall back to the
    generic «محضر» picker — keep the actual name with PickerNo=0 if unmatched.
    """
    name = (preparer_name or "").strip()
    if not name:
        return (
            (DEFAULT_PICKER_ID, DEFAULT_PICKER_NAME)
            if allow_default
            else (0, "")
        )

    picker_no = _staff_picker_no(name)
    if picker_no is not None:
        cursor.execute(
            """
            SELECT TOP 1 picker_id, picker_arabic_name
            FROM hd_pickers
            WHERE picker_id = ?
            """,
            (picker_no,),
        )
        row = cursor.fetchone()
        if row:
            return int(row[0]), truncate(str(row[1] or name).strip(), 150, name)
        return picker_no, truncate(name, 150)

    found = match_picker_optional(cursor, name)
    if found:
        return found
    if allow_default:
        return DEFAULT_PICKER_ID, DEFAULT_PICKER_NAME
    return 0, truncate(name, 150)


def _egypt_mobile(raw: Optional[str]) -> Optional[str]:
    phone_val = (raw or "").strip()
    if not re.fullmatch(r"01[0125]\d{8}", phone_val):
        return None
    return phone_val


def _norm_name(value: Optional[str]) -> str:
    return re.sub(r"\s+", " ", (value or "").strip()).casefold()


def _names_match(a: Optional[str], b: Optional[str]) -> bool:
    """Exact or containment match (e.g. «محمود» ↔ «محمود يحيي»)."""
    na, nb = _norm_name(a), _norm_name(b)
    if not na or not nb:
        return False
    return na == nb or na in nb or nb in na


def _is_junk_person_name(name: str) -> bool:
    """Skip masked / generic Fujitsu placeholders."""
    cleaned = (name or "").strip()
    if not cleaned:
        return True
    if set(cleaned) <= {"*", " "}:
        return True
    compact = re.sub(r"\s+", "", cleaned)
    if compact in {"طيار", "طيار1", "محضر"}:
        return True
    return False


def _find_staff_by_name(
    *,
    role: str,
    name: str,
    id_column: str,
) -> Optional[dict[str, Any]]:
    """Match a dashboard staff row missing its Fujitsu id (exact, then soft)."""
    needle = (name or "").strip()
    if not needle:
        return None
    try:
        exact = (
            supabase.table("staff")
            .select(f"id, name, {id_column}")
            .eq("role", role)
            .eq("name", needle)
            .is_(id_column, "null")
            .limit(1)
            .execute()
        )
        if exact.data:
            return exact.data[0]

        soft = (
            supabase.table("staff")
            .select(f"id, name, {id_column}")
            .eq("role", role)
            .is_(id_column, "null")
            .limit(200)
            .execute()
        )
        hits = [
            r
            for r in (soft.data or [])
            if _names_match(str(r.get("name") or ""), needle)
        ]
        if len(hits) == 1:
            return hits[0]
    except Exception as exc:
        log(f"⚠️ staff name lookup ({role}/{needle}) failed: {exc}")
    return None


def sync_fujitsu_pickers(cursor) -> int:
    """Upsert active/inactive hd_pickers into public.staff (role=preparer).

    Manual dashboard preparers (no fujitsu_picker_no) are kept. Matching names
    without a Fujitsu id get fujitsu_picker_no attached when possible.
    """
    cursor.execute(
        """
        SELECT
            picker_id,
            LTRIM(RTRIM(picker_arabic_name)) AS picker_name,
            LTRIM(RTRIM(ISNULL(Phone, N''))) AS phone,
            CAST(ISNULL(active, 0) AS INT) AS is_active
        FROM hd_pickers
        WHERE picker_arabic_name IS NOT NULL
          AND LTRIM(RTRIM(picker_arabic_name)) <> N''
        """
    )
    rows = cursor.fetchall() or []
    if not rows:
        return 0

    changed = 0
    for picker_id, picker_name, phone, is_active in rows:
        name = (picker_name or "").strip()
        if not name or _is_junk_person_name(name):
            continue
        pid = int(picker_id)
        active = int(is_active or 0) == 1
        phone_val = _egypt_mobile(phone)

        try:
            by_id = (
                supabase.table("staff")
                .select("id, name, phone, is_active")
                .eq("fujitsu_picker_no", pid)
                .limit(1)
                .execute()
            )
            existing = (by_id.data or [None])[0]
            if existing:
                patch: dict[str, Any] = {}
                if str(existing.get("name") or "").strip() != name:
                    patch["name"] = name
                if phone_val and str(existing.get("phone") or "").strip() != phone_val:
                    patch["phone"] = phone_val
                if bool(existing.get("is_active", True)) != active:
                    patch["is_active"] = active
                if patch:
                    supabase.table("staff").update(patch).eq(
                        "id", existing["id"]
                    ).execute()
                    changed += 1
                continue

            named = _find_staff_by_name(
                role="preparer", name=name, id_column="fujitsu_picker_no"
            )
            if named:
                patch = {"fujitsu_picker_no": pid, "is_active": active}
                if phone_val:
                    patch["phone"] = phone_val
                supabase.table("staff").update(patch).eq(
                    "id", named["id"]
                ).execute()
                changed += 1
                continue

            if not active:
                continue

            payload: dict[str, Any] = {
                "name": name,
                "role": "preparer",
                "fujitsu_picker_no": pid,
                "is_active": True,
            }
            if phone_val:
                payload["phone"] = phone_val
            supabase.table("staff").insert(payload).execute()
            changed += 1
        except Exception as exc:
            log(f"⚠️ picker upsert {pid}/{name} failed: {exc}")
    return changed


def sync_fujitsu_pilots(cursor) -> int:
    """Upsert sal_cashier pilots (jobtype=2) into public.staff (role=driver).

    PilotNo on hd_orders is sal_cashier.cashier. Phone is stored in l_name.
    status=0 means active for currently delivering pilots.
    """
    cursor.execute(
        """
        SELECT
            cashier,
            LTRIM(RTRIM(ISNULL(a_name, ''))) AS pilot_name,
            LTRIM(RTRIM(ISNULL(l_name, ''))) AS phone,
            CAST(ISNULL(status, 1) AS INT) AS status_code
        FROM sal_cashier
        WHERE jobtype = ?
          AND a_name IS NOT NULL
          AND LTRIM(RTRIM(a_name)) <> ''
        """,
        (FUJITSU_PILOT_JOBTYPE,),
    )
    rows = cursor.fetchall() or []
    if not rows:
        return 0

    changed = 0
    for cashier, pilot_name, phone, status_code in rows:
        name = (pilot_name or "").strip()
        if not name or _is_junk_person_name(name):
            continue
        pid = int(cashier)
        active = int(status_code) == FUJITSU_PILOT_STATUS_ACTIVE
        phone_val = _egypt_mobile(phone)

        try:
            by_id = (
                supabase.table("staff")
                .select("id, name, phone, is_active")
                .eq("fujitsu_pilot_no", pid)
                .limit(1)
                .execute()
            )
            existing = (by_id.data or [None])[0]
            if existing:
                patch: dict[str, Any] = {}
                if str(existing.get("name") or "").strip() != name:
                    patch["name"] = name
                if phone_val and str(existing.get("phone") or "").strip() != phone_val:
                    patch["phone"] = phone_val
                if bool(existing.get("is_active", True)) != active:
                    patch["is_active"] = active
                if patch:
                    supabase.table("staff").update(patch).eq(
                        "id", existing["id"]
                    ).execute()
                    changed += 1
                continue

            named = _find_staff_by_name(
                role="driver", name=name, id_column="fujitsu_pilot_no"
            )
            if named:
                patch = {"fujitsu_pilot_no": pid, "is_active": active}
                if phone_val:
                    patch["phone"] = phone_val
                # Keep the dashboard short name (e.g. محمود) when it already
                # soft-matches the Fujitsu full name.
                supabase.table("staff").update(patch).eq(
                    "id", named["id"]
                ).execute()
                changed += 1
                continue

            if not active:
                continue

            payload: dict[str, Any] = {
                "name": name,
                "role": "driver",
                "fujitsu_pilot_no": pid,
                "is_active": True,
            }
            if phone_val:
                payload["phone"] = phone_val
            supabase.table("staff").insert(payload).execute()
            changed += 1
        except Exception as exc:
            log(f"⚠️ pilot upsert {pid}/{name} failed: {exc}")
    return changed


def _next_picker_id(cursor) -> int:
    cursor.execute("SELECT ISNULL(MAX(picker_id), 0) + 1 FROM hd_pickers")
    return int((cursor.fetchone() or [1])[0] or 1)


def _next_pilot_cashier_no(cursor) -> int:
    """Allocate the next PilotNo in the modern 1xxx range (avoid 8xxxx legacy)."""
    cursor.execute(
        """
        SELECT ISNULL(MAX(cashier), 1000) + 1
        FROM sal_cashier
        WHERE cashier >= 1000 AND cashier < 80000
        """
    )
    candidate = int((cursor.fetchone() or [1001])[0] or 1001)
    while True:
        cursor.execute(
            "SELECT 1 FROM sal_cashier WHERE cashier = ?", (candidate,)
        )
        if not cursor.fetchone():
            return candidate
        candidate += 1


def push_new_staff_pickers(cursor) -> int:
    """Insert dashboard preparers missing fujitsu_picker_no into hd_pickers."""
    try:
        res = (
            supabase.table("staff")
            .select("id, name, phone, is_active")
            .eq("role", "preparer")
            .is_("fujitsu_picker_no", "null")
            .eq("is_active", True)
            .limit(100)
            .execute()
        )
    except Exception as exc:
        log(f"⚠️ push pickers query failed: {exc}")
        return 0

    pushed = 0
    for row in res.data or []:
        name = str(row.get("name") or "").strip()
        if not name or _is_junk_person_name(name):
            continue
        phone_val = _egypt_mobile(str(row.get("phone") or ""))
        try:
            # Re-use an existing Fujitsu picker with the same name when present.
            cursor.execute(
                """
                SELECT TOP 1 picker_id
                FROM hd_pickers
                WHERE LTRIM(RTRIM(picker_arabic_name)) = ?
                ORDER BY picker_id
                """,
                (name,),
            )
            existing = cursor.fetchone()
            if existing:
                pid = int(existing[0])
            else:
                pid = _next_picker_id(cursor)
                cursor.execute(
                    """
                    INSERT INTO hd_pickers (
                        picker_id, picker_arabic_name, picker_english_name,
                        active, branch_id, last_modified_time, Phone
                    ) VALUES (?, ?, N'', 1, ?, GETDATE(), ?)
                    """,
                    (pid, truncate(name, 50), BRANCH_ID, phone_val or ""),
                )
            supabase.table("staff").update(
                {"fujitsu_picker_no": pid}
            ).eq("id", row["id"]).execute()
            pushed += 1
            log(f"👷 pushed preparer «{name}» → hd_pickers #{pid}")
        except Exception as exc:
            log(f"⚠️ push preparer {name} failed: {exc}")
    return pushed


def push_new_staff_pilots(cursor) -> int:
    """Insert dashboard drivers missing fujitsu_pilot_no into sal_cashier."""
    try:
        res = (
            supabase.table("staff")
            .select("id, name, phone, is_active")
            .eq("role", "driver")
            .is_("fujitsu_pilot_no", "null")
            .eq("is_active", True)
            .limit(100)
            .execute()
        )
    except Exception as exc:
        log(f"⚠️ push pilots query failed: {exc}")
        return 0

    pushed = 0
    for row in res.data or []:
        name = str(row.get("name") or "").strip()
        if not name or _is_junk_person_name(name):
            continue
        phone_val = _egypt_mobile(str(row.get("phone") or "")) or ""
        try:
            cursor.execute(
                """
                SELECT TOP 1 cashier, a_name
                FROM sal_cashier
                WHERE jobtype = ?
                  AND LTRIM(RTRIM(a_name)) = ?
                ORDER BY cashier
                """,
                (FUJITSU_PILOT_JOBTYPE, name),
            )
            existing = cursor.fetchone()
            if existing:
                pid = int(existing[0])
            else:
                # Soft-match full Fujitsu names («محمود يحيي») to short dashboard names.
                cursor.execute(
                    """
                    SELECT cashier, LTRIM(RTRIM(a_name)) AS a_name
                    FROM sal_cashier
                    WHERE jobtype = ?
                      AND a_name IS NOT NULL
                    """,
                    (FUJITSU_PILOT_JOBTYPE,),
                )
                soft_hits = [
                    r
                    for r in (cursor.fetchall() or [])
                    if _names_match(str(r[1] or ""), name)
                    and not _is_junk_person_name(str(r[1] or ""))
                ]
                if len(soft_hits) == 1:
                    pid = int(soft_hits[0][0])
                else:
                    pid = _next_pilot_cashier_no(cursor)
                    cursor.execute(
                        """
                        INSERT INTO sal_cashier (
                            cashier, a_name, l_name, company, branch, job,
                            education, hire_date, commission, status, govern,
                            city, emp_privileges, user_id, password,
                            accesslevel, jobtype, ledger, subledger,
                            last_modified_time
                        ) VALUES (
                            ?, ?, ?, NULL, ?, NULL,
                            NULL, NULL, 0, ?, NULL,
                            NULL, NULL, NULL, NULL,
                            0, ?, NULL, NULL,
                            GETDATE()
                        )
                        """,
                        (
                            pid,
                            truncate(name, 50),
                            truncate(phone_val, 50) if phone_val else "",
                            BRANCH_ID,
                            FUJITSU_PILOT_STATUS_ACTIVE,
                            FUJITSU_PILOT_JOBTYPE,
                        ),
                    )
            supabase.table("staff").update(
                {"fujitsu_pilot_no": pid}
            ).eq("id", row["id"]).execute()
            pushed += 1
            log(f"🛵 pushed pilot «{name}» → sal_cashier #{pid}")
        except Exception as exc:
            log(f"⚠️ push pilot {name} failed: {exc}")
    return pushed


def sync_fujitsu_staff(cursor) -> tuple[int, int, int, int]:
    """Pull Fujitsu pickers/pilots then push any new dashboard-only staff."""
    pulled_pickers = sync_fujitsu_pickers(cursor)
    pulled_pilots = sync_fujitsu_pilots(cursor)
    pushed_pickers = push_new_staff_pickers(cursor)
    pushed_pilots = push_new_staff_pilots(cursor)
    return pulled_pickers, pulled_pilots, pushed_pickers, pushed_pilots


def _staff_pilot_no(driver_name: str) -> Optional[int]:
    """Exact / soft PilotNo from public.staff after sal_cashier sync."""
    name = (driver_name or "").strip()
    if not name:
        return None
    try:
        res = (
            supabase.table("staff")
            .select("fujitsu_pilot_no, name")
            .eq("role", "driver")
            .eq("name", name)
            .not_.is_("fujitsu_pilot_no", "null")
            .limit(1)
            .execute()
        )
        rows = res.data or []
        if not rows:
            res = (
                supabase.table("staff")
                .select("fujitsu_pilot_no, name")
                .eq("role", "driver")
                .not_.is_("fujitsu_pilot_no", "null")
                .limit(200)
                .execute()
            )
            rows = [
                r
                for r in (res.data or [])
                if _names_match(str(r.get("name") or ""), name)
            ]
        if not rows:
            return None
        raw = rows[0].get("fujitsu_pilot_no")
        return int(raw) if raw is not None else None
    except Exception as exc:
        log(f"⚠️ staff fujitsu_pilot_no lookup failed: {exc}")
        return None


def resolve_pilot(cursor, driver_name: str) -> tuple[int, str]:
    """Prefer staff.fujitsu_pilot_no, else match sal_cashier pilots by name.

    Never falls back to a generic «طيار» placeholder — unmatched keeps the
    real name with PilotNo=0.
    """
    name = (driver_name or "").strip()
    if not name:
        return 0, ""

    pilot_no = _staff_pilot_no(name)
    if pilot_no is not None:
        cursor.execute(
            """
            SELECT TOP 1 cashier, LTRIM(RTRIM(a_name))
            FROM sal_cashier
            WHERE cashier = ? AND jobtype = ?
            """,
            (pilot_no, FUJITSU_PILOT_JOBTYPE),
        )
        row = cursor.fetchone()
        if row:
            return int(row[0]), truncate(str(row[1] or name).strip(), 150, name)
        return pilot_no, truncate(name, 150)

    cursor.execute(
        """
        SELECT TOP 1 cashier, LTRIM(RTRIM(a_name))
        FROM sal_cashier
        WHERE jobtype = ?
          AND LTRIM(RTRIM(a_name)) = ?
        ORDER BY cashier
        """,
        (FUJITSU_PILOT_JOBTYPE, name),
    )
    row = cursor.fetchone()
    if row:
        return int(row[0]), truncate(str(row[1] or name).strip(), 150, name)

    cursor.execute(
        """
        SELECT cashier, LTRIM(RTRIM(a_name))
        FROM sal_cashier
        WHERE jobtype = ?
          AND a_name IS NOT NULL
        """,
        (FUJITSU_PILOT_JOBTYPE,),
    )
    soft = [
        r
        for r in (cursor.fetchall() or [])
        if _names_match(str(r[1] or ""), name)
        and not _is_junk_person_name(str(r[1] or ""))
    ]
    if len(soft) == 1:
        return int(soft[0][0]), truncate(str(soft[0][1] or name).strip(), 150, name)

    return 0, truncate(name, 150)


def lookup_item(cursor, barcode: str) -> Optional[dict[str, Any]]:
    """Prefer v_hd_items (Trusty item cache) then fall back to sys_item_units."""
    code = (barcode or "").strip()
    if not code:
        return None

    cursor.execute(
        """
        SELECT TOP 1
            LTRIM(RTRIM(CAST(ItemEan AS NVARCHAR(50)))) AS itemean,
            LTRIM(RTRIM(CAST(Barcode AS NVARCHAR(50)))) AS barcode,
            AName AS item_name,
            RetailPrice AS retail_price,
            Unit AS unit_code,
            ISNULL(Pieces, 1) AS pieces,
            CAST(ISNULL(ItemClass, 0) AS INT) AS class_id,
            ISNULL(ItemClassName, N'') AS class_name,
            CAST(ISNULL(ItemSection, 0) AS INT) AS section_id,
            ISNULL(ItemSectionName, N'') AS section_name,
            CAST(ISNULL(ItemGroup, 0) AS INT) AS group_id,
            ISNULL(ItemGroupName, N'') AS group_name,
            CAST(ISNULL(Department, 0) AS INT) AS department_id,
            ISNULL(DepartmentName, N'') AS department_name
        FROM dbo.v_hd_items
        WHERE LTRIM(RTRIM(CAST(Barcode AS NVARCHAR(50)))) = ?
        """,
        (code,),
    )
    row = cursor.fetchone()
    cost = 0.0
    if row:
        try:
            cursor.execute(
                """
                SELECT TOP 1 ISNULL(costprice, 0)
                FROM sys_item_units
                WHERE LTRIM(RTRIM(CAST(barcode AS NVARCHAR(50)))) = ?
                """,
                (code,),
            )
            crow = cursor.fetchone()
            if crow:
                cost = float(crow[0] or 0)
        except Exception:
            cost = 0.0
        return {
            "itemean": str(row.itemean or code).strip(),
            "barcode": str(row.barcode or code).strip(),
            "item_name": str(row.item_name or "").strip(),
            "retail_price": float(row.retail_price or 0),
            "cost_price": cost,
            "unit": int(row.unit_code or 1001),
            "pieces": int(row.pieces or 1),
            "class_id": int(row.class_id or 0),
            "class_name": str(row.class_name or "").strip(),
            "section_id": int(row.section_id or 0),
            "section_name": str(row.section_name or "").strip(),
            "group_id": int(row.group_id or 0),
            "group_name": str(row.group_name or "").strip(),
            "department_id": int(row.department_id or 0),
            "department_name": str(row.department_name or "").strip(),
        }

    cursor.execute(
        """
        SELECT TOP 1
            LTRIM(RTRIM(CAST(u.itemean AS NVARCHAR(50)))) AS itemean,
            LTRIM(RTRIM(CAST(u.barcode AS NVARCHAR(50)))) AS barcode,
            i.a_name AS item_name,
            u.retailprice AS retail_price,
            u.costprice AS cost_price,
            u.unit AS unit_code,
            ISNULL(u.peices, 1) AS pieces,
            CAST(ISNULL(i.itemclass, 0) AS INT) AS class_id,
            CAST(ISNULL(i.section, 0) AS INT) AS section_id,
            CAST(ISNULL(i.itemgroup, 0) AS INT) AS group_id,
            CAST(ISNULL(i.department, 0) AS INT) AS department_id
        FROM sys_item_units u
        JOIN sys_item i ON u.itemean = i.itemean
        WHERE LTRIM(RTRIM(CAST(u.barcode AS NVARCHAR(50)))) = ?
        """,
        (code,),
    )
    row = cursor.fetchone()
    if not row:
        return None
    return {
        "itemean": str(row.itemean or code).strip(),
        "barcode": str(row.barcode or code).strip(),
        "item_name": str(row.item_name or "").strip(),
        "retail_price": float(row.retail_price or 0),
        "cost_price": float(row.cost_price or 0),
        "unit": int(row.unit_code or 1001),
        "pieces": int(row.pieces or 1),
        "class_id": int(row.class_id or 0),
        "class_name": "",
        "section_id": int(row.section_id or 0),
        "section_name": "",
        "group_id": int(row.group_id or 0),
        "group_name": "",
        "department_id": int(row.department_id or 0),
        "department_name": "",
    }


def fetch_active_discounts(
    cursor, barcodes: list[str]
) -> dict[str, dict[str, Any]]:
    """
    Active item discounts (types 101=% / 102|3=fixed).

    Live retail: Func_ActiveItemDiscountsOf(101, …) returns 0 because many
    pos_promotion_items offers have no sys_discount_branchs row for branch 101.
    Use the function's @Branch<=0 body (same as Trusty yellow-star offers).
    """
    wanted = {(b or "").strip() for b in barcodes if (b or "").strip()}
    if not wanted:
        return {}
    try:
        cursor.execute(
            """
            SELECT
                LTRIM(RTRIM(CAST(barcode AS NVARCHAR(50)))) AS barcode,
                DiscountValue,
                DiscountNo,
                DiscountType
            FROM (
                SELECT
                    i.barcode,
                    i.discountvalue AS DiscountValue,
                    i.discountno AS DiscountNo,
                    d.discounttype AS DiscountType
                FROM sys_discount d WITH (NOLOCK)
                INNER JOIN sys_discount_items i WITH (NOLOCK)
                    ON d.discountno = i.discountno
                WHERE GETDATE() BETWEEN i.date_from AND i.date_to
                  AND d.discounttype IN (101, 102)
                  AND i.usage = 1

                UNION ALL

                SELECT
                    pi.barcode,
                    pi.sales_price - pi.prom_price,
                    pi.prom_id,
                    pi.prom_type
                FROM pos_promotion_items pi WITH (NOLOCK)
                WHERE pi.prom_type = 3
                  AND pi.postflag = 0
                  AND pi.sdate IS NOT NULL
                  AND pi.edate IS NOT NULL
                  AND GETDATE() BETWEEN pi.sdate AND pi.edate
            ) active_discounts
            """
        )
        out: dict[str, dict[str, Any]] = {}
        for row in cursor.fetchall() or []:
            bc = str(row[0] or "").strip()
            if not bc or bc not in wanted:
                continue
            out[bc] = {
                "discount_value": float(row[1] or 0),
                "discount_no": int(row[2] or 0),
                "discount_type": int(row[3] or 0),
            }
        return out
    except Exception as exc:
        log(f"⚠️ active-discount lookup failed: {exc}")
        return {}


def product_of(item: dict[str, Any]) -> dict[str, Any]:
    p = item.get("products")
    if isinstance(p, list) and p:
        p = p[0]
    return p if isinstance(p, dict) else {}


def merge_items_by_barcode(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Trusty: same barcode on one order → Qty += addedQty (kg for weight)."""
    merged: dict[str, dict[str, Any]] = {}
    passthrough: list[dict[str, Any]] = []
    for item in items:
        product = product_of(item)
        barcode = str(product.get("barcode") or "").strip()
        qty, _ = line_qty_and_unit_price(item)
        if qty <= 0:
            qty = 1.0
        if not barcode:
            passthrough.append(item)
            continue
        if barcode in merged:
            prev = merged[barcode]
            prev_qty, _ = line_qty_and_unit_price(prev)
            new_qty = round(prev_qty + qty, 3)
            prev_grams = int(prev.get("weight_in_grams") or 0)
            add_grams = int(item.get("weight_in_grams") or 0)
            if prev_grams > 0 or add_grams > 0:
                total_grams = prev_grams + add_grams
                prev["weight_in_grams"] = total_grams
                prev["quantity"] = 1
                # Line totals (price_at_time) sum for weight lines.
                prev["price_at_time"] = float(prev.get("price_at_time") or 0) + float(
                    item.get("price_at_time") or 0
                )
            else:
                prev["quantity"] = new_qty
            # Keep first charged unit when piece lines merge.
        else:
            copy = dict(item)
            if int(item.get("weight_in_grams") or 0) > 0:
                copy["quantity"] = 1
            else:
                copy["quantity"] = qty
            merged[barcode] = copy
    return list(merged.values()) + passthrough


def insert_hd_order_log(
    cursor,
    *,
    order_id: int,
    order_date: datetime,
    order_no: int,
    old_status: int,
    new_status: int,
    notes: str = "",
) -> None:
    """Trusty writes hd_order_log on every meaningful status change."""
    now = datetime.now()
    order_day = datetime(order_date.year, order_date.month, order_date.day)
    old_name = STATUS.get(old_status, "")
    new_name = STATUS.get(new_status, "")
    cursor.execute(
        """
        INSERT INTO hd_order_log (
            OrderId, OrderDate, OrderNo, SessionNo, TransTime,
            TransTerminalNo, TransBranch, TransUserCode, TransUserName,
            TransType, TransName,
            OldOrderBranch, NewOrderBranch, OldVersion, NewVersion,
            OldStatusCode, OldStatusName, NewStatusCode, NewStatusName,
            ReasonCode, ReasonName, Notes, TransData, ModifiedTime,
            SourceRowVersion, CreatedRowVersion, CreatedAt, ModifiedAt,
            DateCreated, DateModified
        ) VALUES (
            ?, ?, ?, 0, ?,
            ?, ?, ?, ?,
            0, N'',
            ?, ?, ?, ?,
            ?, ?, ?, ?,
            NULL, NULL, ?, NULL, ?,
            0, 0, 0, 0,
            GETDATE(), GETDATE()
        )
        """,
        (
            order_id,
            order_day,
            order_no,
            now,
            TERMINAL_NO,
            BRANCH_ID,
            STAFF_USER_ID,
            STAFF_USER_NAME,
            BRANCH_ID,
            BRANCH_ID,
            ORDER_VERSION,
            ORDER_VERSION,
            old_status,
            old_name,
            new_status,
            new_name,
            truncate(notes, 500) or None,
            now,
        ),
    )


def fetch_pending_orders() -> list[dict[str, Any]]:
    """Orders ready for first Fujitsu insert (no fujitsu_order_id yet).

    Syncs immediately after «إتمام وتسجيل الطلب» into إنتظار التجهيز (2)
    with empty picker — does NOT wait for a preparer.
    """

    def _run(client: Client) -> list[dict[str, Any]]:
        res = (
            client.table("orders")
            .select(
                "id, created_at, status, preparer_name, taker_name, "
                "customer_name, customer_phone, address_details, delivery_fee, "
                "total_amount, payment_method, order_source, pos_customer_id, "
                "fujitsu_order_id, fujitsu_address_id, fujitsu_synced_at"
            )
            .is_("fujitsu_order_id", "null")
            .neq("status", "cancelled")
            .neq("status", "canceled")
            .neq("order_source", "external")
            .order("created_at")
            .limit(20)
            .execute()
        )
        return list(res.data or [])

    return supabase_call(_run)


def fetch_order_items(order_id: str) -> list[dict[str, Any]]:
    def _run(client: Client) -> list[dict[str, Any]]:
        res = (
            client.table("order_items")
            .select(
                "id, quantity, price_at_time, weight_in_grams, notes, "
                "products(name, barcode, price, discount_price)"
            )
            .eq("order_id", order_id)
            .execute()
        )
        return res.data or []

    return supabase_call(_run)


def insert_hd_order(
    cursor,
    *,
    order_id: int,
    order_date: datetime,
    order_no: int,
    picker_id: int,
    picker_name: str,
    taker_name: str,
    customer_no: int,
    customer_name: str,
    customer_phone: str,
    shipping_address: str,
    address_id: int,
    payment_method: int,
    delivery_fees: float,
    merchandise_total: float,
    order_discount: float,
    additional_fees: float,
    line_count: int,
    order_source: int,
    commit_prices: int = 0,
    reserved1: Optional[str] = None,
) -> float:
    """Insert header. Persisted TotalValue = NetTotalValue (Trusty).

    [reserved1] stores the Supabase `orders.id` so a failed write-back cannot
    cause a second Fujitsu insert for the same app order.
    """
    now = datetime.now()
    order_day = datetime(order_date.year, order_date.month, order_date.day)
    net_total = (
        float(merchandise_total)
        - float(order_discount)
        + float(delivery_fees)
        + float(additional_fees)
    )
    cursor.execute(
        """
        INSERT INTO hd_orders (
            OrderId, OrderVersion, OrderDate, OrderNo, TerminalNo, OrderBranch,
            StatusCode, StatusName, SessionNo, StartTime, TotalMinutes,
            TakerNo, TakerName, TakingStartTime, TakingEndTime, TakingMinutes,
            PickingDocPrintCount, PickerNo, PickerName,
            DeliveryDocPrintCount, IsReturned,
            CustomerNo, CustomerName, CustomerPhone, ShippingAddress,
            OrderLineCount, DiscountValue, DiscountNo, DiscountType, DiscountCoupon,
            PaymentMethod, DeliveryFees, AdditionalFees, TotalValue,
            OrderSource, CreatedTime, ModifiedTime, AddressId,
            GovId, GovName, TownId, TownName, CityId, CityName,
            IsFirstOrder, NeedsConfirmation, IsConfirmed, IsReviewed, CommitPrices,
            AppVersion, SourceRowVersion, CreatedRowVersion, CreatedAt, ModifiedAt,
            DateCreated, DateModified, Reserved1
        ) VALUES (
            ?, ?, ?, ?, ?, ?,
            ?, ?, 0, ?, 0,
            ?, ?, ?, ?, 0,
            0, ?, ?,
            0, 0,
            ?, ?, ?, ?,
            ?, ?, 0, 0, NULL,
            ?, ?, ?, ?,
            ?, ?, ?, ?,
            1, N'القاهرة', 1, N'مدينة نصر', 2, N'الحى السابع',
            0, 0, 0, 0, ?,
            ?, 0, 0, 0, 0,
            GETDATE(), GETDATE(), ?
        )
        """,
        (
            order_id,
            ORDER_VERSION,
            order_day,
            order_no,
            TERMINAL_NO,
            BRANCH_ID,
            STATUS_WAITING_PREP,
            STATUS[STATUS_WAITING_PREP],
            now,
            STAFF_USER_ID,
            truncate(taker_name, 150, "التطبيق"),
            now,
            now,
            int(picker_id or 0),
            # Empty string is intentional for إنتظار التجهيز (no preparer yet).
            truncate(picker_name, 150, ""),
            customer_no,
            truncate(customer_name, 150, "عميل"),
            truncate(customer_phone, 200, "0"),
            truncate(shipping_address, 1000, "بدون عنوان"),
            line_count,
            float(order_discount),
            payment_method,
            delivery_fees,
            additional_fees,
            net_total,
            order_source,
            now,
            now,
            address_id,
            commit_prices,
            APP_VERSION,
            truncate(reserved1, 100) if reserved1 else None,
        ),
    )
    return net_total


def should_reuse_fujitsu_order(
    *,
    reserved1_matches_order: bool,
    receipt_owned_by_other: bool,
) -> bool:
    """Relink only when this exact Supabase order id was already inserted.

    Identical phone / items / total on the same day must NOT reuse another
    order's POS receipt.
    """
    return reserved1_matches_order and not receipt_owned_by_other


def pos_receipt_claimed_by_other(receipt: str, order_id: str) -> bool:
    """True when another Supabase order already stores this receipt number."""
    number = str(receipt or "").strip()
    sid = str(order_id or "").strip()
    if not number or not sid:
        return False

    def _run(client: Client) -> bool:
        res = (
            client.table("orders")
            .select("id")
            .eq("pos_receipt_number", number)
            .neq("id", sid)
            .limit(1)
            .execute()
        )
        return bool(res.data)

    try:
        return bool(supabase_call(_run))
    except Exception as exc:
        log(f"⚠️ pos_receipt ownership check failed: {exc}")
        return False


def find_existing_fujitsu_order(
    cursor,
    *,
    supabase_order_id: str,
    customer_no: int = 0,
    total_value: float = 0.0,
    line_count: int = 0,
) -> Optional[tuple[int, int, datetime]]:
    """Return (OrderId, OrderNo, OrderDate) only for this Supabase order id.

    Match is Reserved1 = orders.id. Customer phone, line count, and total are
    ignored so repeat identical orders each get a new POS receipt.
    """
    del customer_no, total_value, line_count  # kept for call-site compatibility
    sid = truncate(supabase_order_id, 100)
    if not sid:
        return None
    cursor.execute(
        """
        SELECT TOP 1 OrderId, OrderNo, OrderDate
        FROM hd_orders
        WHERE Reserved1 = ?
        ORDER BY CreatedTime DESC
        """,
        (sid,),
    )
    row = cursor.fetchone()
    if row:
        return int(row[0]), int(row[1] or 0), row[2]
    return None


def insert_hd_order_item(
    cursor,
    *,
    order_id: int,
    order_no: int,
    order_date: datetime,
    line_no: int,
    customer_no: int,
    picker_id: int,
    picker_name: str,
    item: dict[str, Any],
    discount_info: Optional[dict[str, Any]] = None,
) -> float:
    """Insert one line. Returns line TotalValue (after discount)."""
    product = product_of(item)
    barcode = truncate(str(product.get("barcode") or ""), 20)
    item_name = truncate(str(product.get("name") or "صنف"), 150, "صنف")
    qty, charged_unit = line_qty_and_unit_price(item)
    list_price = float(product.get("price") or charged_unit)

    fj = lookup_item(cursor, barcode) if barcode else None
    itemean = truncate((fj or {}).get("itemean") or barcode or f"UNK{line_no}", 20, "0")
    barcode = truncate(barcode or itemean, 20, itemean)
    retail = float((fj or {}).get("retail_price") or list_price or charged_unit)
    cost = float((fj or {}).get("cost_price") or 0)
    unit = int((fj or {}).get("unit") or 1001)
    pieces = int((fj or {}).get("pieces") or 1)
    if fj and fj.get("item_name"):
        item_name = truncate(fj["item_name"], 150, item_name)

    # Prefer active Fujitsu discount; else derive from charged vs retail.
    disc_no = 0
    disc_type = 0
    if discount_info:
        disc_no = int(discount_info.get("discount_no") or 0)
        disc_type = int(discount_info.get("discount_type") or 0)
        unit_disc = unit_discount_value(
            retail,
            float(discount_info.get("discount_value") or 0),
            disc_type,
        )
    else:
        unit_disc = max(0.0, retail - charged_unit) if charged_unit > 0 else 0.0

    discount_value = qty * unit_disc
    line_total = qty * retail - discount_value
    # If we only know charged price and no retail delta, keep charged math.
    if retail <= 0 and charged_unit > 0:
        line_total = charged_unit * qty
        discount_value = 0.0

    class_id = int((fj or {}).get("class_id") or 0)
    section_id = int((fj or {}).get("section_id") or 0)
    group_id = int((fj or {}).get("group_id") or 0)
    department_id = int((fj or {}).get("department_id") or 0)
    class_name = truncate((fj or {}).get("class_name") or "", 100)
    section_name = truncate((fj or {}).get("section_name") or "", 100)
    group_name = truncate((fj or {}).get("group_name") or "", 100)
    department_name = truncate((fj or {}).get("department_name") or "", 100)

    order_item_id = int(f"{order_id}{str(line_no).zfill(4)}")
    order_day = datetime(order_date.year, order_date.month, order_date.day)
    now = datetime.now()
    count = item_count_of(qty)

    cursor.execute(
        """
        INSERT INTO hd_order_items (
            OrderItemId, OrderItemVersion, OrderId, OrderVersion,
            OrderDate, OrderNo, TerminalNo, SessionNo, OrderLineNo, DocType,
            ItemEan, Barcode, ItemName, IsOpenItem,
            Qty, ItemCount, RetailPrice, CostPrice,
            DiscountValue, TotalValue, TaxValue, TaxRate,
            DiscountNo, DiscountType, DiscountCoupon,
            Unit, Pieces, TakerNo, IsPicked, PickerNo, PickerName,
            IsReturned, CustomerNo,
            ItemClass, ItemClassName, ItemSection, ItemSectionName,
            ItemGroup, ItemGroupName, ItemDepartment, ItemDepartmentName,
            RegistrationWay, SelectedFrom,
            CustomerNotes, Notes,
            CreatedTime, ModifiedTime,
            SourceRowVersion, CreatedRowVersion, CreatedAt, ModifiedAt,
            DateCreated, DateModified
        ) VALUES (
            ?, ?, ?, ?,
            ?, ?, ?, 0, ?, 2080,
            ?, ?, ?, 0,
            ?, ?, ?, ?,
            ?, ?, 0, 0,
            ?, ?, NULL,
            ?, ?, ?, 0, ?, ?,
            0, ?,
            ?, ?, ?, ?,
            ?, ?, ?, ?,
            3, 0,
            ?, ?,
            ?, ?,
            0, 0, 0, 0,
            GETDATE(), GETDATE()
        )
        """,
        (
            order_item_id,
            ORDER_VERSION,
            order_id,
            ORDER_VERSION,
            order_day,
            order_no,
            TERMINAL_NO,
            line_no,
            itemean,
            barcode,
            item_name,
            qty,
            count,
            retail,
            cost,
            discount_value,
            line_total,
            disc_no,
            disc_type,
            unit,
            pieces,
            STAFF_USER_ID,
            int(picker_id or 0),
            truncate(picker_name, 150, ""),
            customer_no,
            class_id,
            class_name,
            section_id,
            section_name,
            group_id,
            group_name,
            department_id,
            department_name,
            truncate(str(item.get("notes") or "").strip() or None, 1000) or None,
            truncate(str(item.get("notes") or "").strip() or None, 1000) or None,
            now,
            now,
        ),
    )
    return float(line_total)


def sync_one_order(order: dict[str, Any]) -> None:
    order_id = str(order["id"])
    phone = normalize_phone(order.get("customer_phone"))
    name = (order.get("customer_name") or "عميل").strip()
    address = (order.get("address_details") or "").strip()
    preparer = (order.get("preparer_name") or "").strip()
    taker = (order.get("taker_name") or "").strip() or "التطبيق"
    delivery_fee = float(order.get("delivery_fee") or 0)
    pay = payment_code(order.get("payment_method"))
    order_source = fujitsu_order_source(order.get("order_source"))
    pos_customer_id = order.get("pos_customer_id")
    preferred_address_id = order.get("fujitsu_address_id")
    try:
        preferred_address_id = (
            int(preferred_address_id) if preferred_address_id is not None else None
        )
    except (TypeError, ValueError):
        preferred_address_id = None

    phone2, phone3, phone4, phone5, notes = load_pos_customer_extras(
        pos_customer_id
    )
    _, phone2, phone3, phone4, all_phones = _distinct_phones(
        phone, phone2, phone3, phone4, phone5
    )
    phone_blob = " - ".join(all_phones)

    raw_items = fetch_order_items(order_id)
    if not raw_items:
        raise RuntimeError("order has no items")
    items = merge_items_by_barcode(raw_items)

    conn = connect_sql()
    cursor = conn.cursor()
    try:
        found = find_customer(cursor, phone)
        if found:
            customer_no, default_address_id = found
            update_customer_phones(
                cursor,
                customer_no=customer_no,
                phone=phone,
                phone2=phone2,
                phone3=phone3,
                phone4=phone4,
                phone5=phone5,
                name=name,
                notes=notes,
            )
            address_id = ensure_address(
                cursor,
                customer_no=customer_no,
                address_id=preferred_address_id or default_address_id,
                address=address,
                phones=phone_blob,
            )
        else:
            customer_no, address_id = create_customer(
                cursor,
                name=name,
                phone=phone,
                address=address,
                phone2=phone2,
                phone3=phone3,
                phone4=phone4,
                phone5=phone5,
                notes=notes,
            )

        # First insert always lands in إنتظار التجهيز with empty picker.
        # Preparer name/PickerNo are written later when status → 3.
        _ = preparer  # reserved for status-3 sync only
        picker_id, picker_name = 0, ""

        barcodes = [
            str(product_of(it).get("barcode") or "").strip() for it in items
        ]
        discounts = fetch_active_discounts(cursor, barcodes)

        # Pre-calc merchandise (same formulas as insert) before allocating OrderId.
        merchandise = 0.0
        line_payloads: list[tuple[dict[str, Any], Optional[dict[str, Any]]]] = []
        for item in items:
            product = product_of(item)
            bc = str(product.get("barcode") or "").strip()
            disc = discounts.get(bc)
            fj = lookup_item(cursor, bc) if bc else None
            qty, charged = line_qty_and_unit_price(item)
            list_price = float(product.get("price") or charged)
            retail = float((fj or {}).get("retail_price") or list_price or charged)
            if disc:
                unit_disc = unit_discount_value(
                    retail,
                    float(disc.get("discount_value") or 0),
                    int(disc.get("discount_type") or 0),
                )
            else:
                unit_disc = max(0.0, retail - charged) if charged > 0 else 0.0
            line_total = qty * retail - qty * unit_disc
            if retail <= 0 and charged > 0:
                line_total = charged * qty
            merchandise += line_total
            line_payloads.append((item, disc))

        expected_net = (
            float(merchandise) - 0.0 + float(delivery_fee) + 0.0
        )

        # Hard dedup: if write-back failed after a prior insert, link don't re-insert.
        existing = find_existing_fujitsu_order(
            cursor,
            supabase_order_id=order_id,
        )
        if existing is not None and pos_receipt_claimed_by_other(
            str(existing[0]), order_id
        ):
            log(
                f"⚠️ receipt {existing[0]} already belongs to another order — "
                f"inserting a new POS order for {order_id[:8]}…"
            )
            existing = None
        if existing is not None:
            fujitsu_order_id, seq, order_date_raw = existing
            fujitsu_order_id_str = str(fujitsu_order_id)
            if isinstance(order_date_raw, datetime):
                order_date = order_date_raw
            else:
                order_date = datetime.now()
            net_total = expected_net
            # Persist any customer/address touch from above; no new hd_orders row.
            conn.commit()
            log(
                f"↩️ relink order {order_id[:8]}… → existing Fujitsu "
                f"{fujitsu_order_id_str} (skip insert)"
            )
        else:
            fujitsu_order_id, seq, working_date = allocate_daily_order_identity(
                cursor
            )
            fujitsu_order_id_str = str(fujitsu_order_id)
            # OrderDate must match Trusty ServerWorkingDate used in OrderId /
            # GetPrepOrders (shift-hours business day — not calendar midnight).
            order_date = datetime(
                working_date.year, working_date.month, working_date.day
            )

            # Hard guard: never overwrite an existing Fujitsu order header.
            cursor.execute(
                "SELECT 1 FROM hd_orders WHERE OrderId = ?",
                (fujitsu_order_id,),
            )
            if cursor.fetchone():
                raise RuntimeError(
                    f"OrderId {fujitsu_order_id_str} already exists — "
                    "refusing overwrite"
                )

            net_total = insert_hd_order(
                cursor,
                order_id=fujitsu_order_id,
                order_date=order_date,
                order_no=seq,
                picker_id=picker_id,
                picker_name=picker_name,
                taker_name=taker,
                customer_no=customer_no,
                customer_name=name,
                customer_phone=phone or "0",
                shipping_address=address or "بدون عنوان",
                address_id=address_id,
                payment_method=pay,
                delivery_fees=delivery_fee,
                merchandise_total=merchandise,
                order_discount=0.0,
                additional_fees=0.0,
                line_count=len(line_payloads),
                order_source=order_source,
                commit_prices=0,
                reserved1=order_id,
            )

            for line_no, (item, disc) in enumerate(line_payloads):
                insert_hd_order_item(
                    cursor,
                    order_id=fujitsu_order_id,
                    order_no=seq,
                    order_date=order_date,
                    line_no=line_no,
                    customer_no=customer_no,
                    picker_id=picker_id,
                    picker_name=picker_name,
                    item=item,
                    discount_info=disc,
                )

            cursor.execute(
                """
                SELECT COUNT(*) FROM hd_order_items
                WHERE OrderId = ? AND OrderVersion = ?
                """,
                (fujitsu_order_id, ORDER_VERSION),
            )
            inserted = int((cursor.fetchone() or [0])[0] or 0)
            if inserted != len(line_payloads):
                raise RuntimeError(
                    f"hd_order_items count mismatch for {fujitsu_order_id_str}: "
                    f"expected {len(line_payloads)}, got {inserted}"
                )

            # EndOrder → WaitingPicking (2). Log Taking(1) → WaitingPicking(2).
            insert_hd_order_log(
                cursor,
                order_id=fujitsu_order_id,
                order_date=order_date,
                order_no=seq,
                old_status=1,
                new_status=STATUS_WAITING_PREP,
                notes="safeer_market sync",
            )

            conn.commit()

        qr = build_qr(
            order_id=fujitsu_order_id_str,
            order_source=order_source,
            commit_prices=0,
            customer_no=customer_no,
            address_id=address_id,
            pilot_no=0,
            delivery_fees=delivery_fee,
        )

        write_back = {
            "fujitsu_order_id": fujitsu_order_id_str,
            "fujitsu_customer_no": customer_no,
            "fujitsu_address_id": address_id,
            "fujitsu_synced_at": utc_now_iso(),
            "fujitsu_sync_error": None,
            "pos_receipt_number": fujitsu_order_id_str,
            "fujitsu_status_code": STATUS_WAITING_PREP,
            "fujitsu_status_synced_at": utc_now_iso(),
        }
        try:
            _orders_bridge_update(order_id, write_back)
        except Exception:
            slim = dict(write_back)
            slim.pop("fujitsu_status_code", None)
            slim.pop("fujitsu_status_synced_at", None)
            _orders_bridge_update(order_id, slim)

        write_back_customer_link(
            pos_customer_id=pos_customer_id,
            customer_no=customer_no,
            address_id=address_id,
            address=address,
        )
        _remember_bridged_state(
            fujitsu_order_id_str, STATUS_WAITING_PREP, picker_id or 0, 0
        )

        log(
            f"✅ synced order {order_id[:8]}… → Fujitsu {fujitsu_order_id_str} "
            f"(customer {customer_no}, address {address_id}, "
            f"net={net_total:.2f}, qr={qr})"
        )
    except Exception as exc:
        conn.rollback()
        err = str(exc)[:500]
        log(f"❌ sync failed for {order_id}: {err}")
        try:
            _orders_bridge_update(order_id, {"fujitsu_sync_error": err})
        except Exception:
            pass
        raise
    finally:
        cursor.close()
        conn.close()


def _rebuild_fujitsu_items(
    *,
    order_id: str,
    fujitsu_order_id_str: str,
    customer_no: Any,
    preparer_name: str,
    created_at: Any,
    delivery_fee: float = 0.0,
    order_discount: float = 0.0,
    additional_fees: float = 0.0,
) -> None:
    """Replace hd_order_items and recalc header TotalValue = NetTotalValue."""
    if not fujitsu_order_id_str or fujitsu_order_id_str.upper() == "SKIPPED":
        return
    raw_items = fetch_order_items(order_id)
    items = merge_items_by_barcode(raw_items)
    conn = connect_sql()
    cursor = conn.cursor()
    try:
        fujitsu_order_id = int(fujitsu_order_id_str)
        order_no = int(fujitsu_order_id_str[-6:])
        try:
            order_date = (
                datetime.fromisoformat(str(created_at).replace("Z", "+00:00"))
                .replace(tzinfo=None)
                if created_at
                else datetime.now()
            )
        except Exception:
            order_date = datetime.now()
        picker_id, picker_name = resolve_picker(cursor, preparer_name)

        cursor.execute(
            "DELETE FROM hd_order_items WHERE OrderId = ?",
            (fujitsu_order_id,),
        )

        barcodes = [
            str(product_of(it).get("barcode") or "").strip() for it in items
        ]
        discounts = fetch_active_discounts(cursor, barcodes)

        merchandise = 0.0
        for line_no, item in enumerate(items):
            bc = str(product_of(item).get("barcode") or "").strip()
            merchandise += insert_hd_order_item(
                cursor,
                order_id=fujitsu_order_id,
                order_no=order_no,
                order_date=order_date,
                line_no=line_no,
                customer_no=int(customer_no or 0),
                picker_id=picker_id,
                picker_name=picker_name,
                item=item,
                discount_info=discounts.get(bc),
            )

        cursor.execute(
            """
            SELECT COUNT(*) FROM hd_order_items
            WHERE OrderId = ? AND OrderVersion = ?
            """,
            (fujitsu_order_id, ORDER_VERSION),
        )
        inserted = int((cursor.fetchone() or [0])[0] or 0)
        if inserted != len(items):
            raise RuntimeError(
                f"rebuild item count mismatch for {fujitsu_order_id_str}: "
                f"expected {len(items)}, got {inserted}"
            )

        net_total = (
            merchandise
            - float(order_discount)
            + float(delivery_fee)
            + float(additional_fees)
        )
        cursor.execute(
            """
            UPDATE hd_orders
            SET OrderLineCount = ?,
                DeliveryFees = ?,
                DiscountValue = ?,
                AdditionalFees = ?,
                TotalValue = ?,
                ModifiedTime = GETDATE(),
                DateModified = GETDATE()
            WHERE OrderId = ?
            """,
            (
                len(items),
                float(delivery_fee),
                float(order_discount),
                float(additional_fees),
                net_total,
                fujitsu_order_id,
            ),
        )
        conn.commit()
        now_iso = utc_now_iso()
        _orders_bridge_update(
            order_id,
            {
                "fujitsu_synced_at": now_iso,
                "fujitsu_items_synced_at": now_iso,
                "fujitsu_sync_error": None,
            },
        )
        log(f"🔁 Fujitsu items rebuilt for {fujitsu_order_id_str} net={net_total:.2f}")
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


def sync_edited_fujitsu_items() -> None:
    res = (
        supabase.table("orders")
        .select(
            "id, created_at, preparer_name, total_amount, delivery_fee, "
            "fujitsu_order_id, fujitsu_customer_no, "
            "items_updated_at, fujitsu_items_synced_at, is_being_edited"
        )
        .not_.is_("fujitsu_order_id", "null")
        .neq("fujitsu_order_id", "SKIPPED")
        .eq("is_being_edited", False)
        .not_.is_("items_updated_at", "null")
        # Newest edits first — ascending + LIMIT 20 permanently hid fresh edits
        # once 20 older rows already had items_updated_at stamped.
        .order("items_updated_at", desc=True)
        .limit(20)
        .execute()
    )
    for order in res.data or []:
        fujitsu_order_id = str(order.get("fujitsu_order_id") or "").strip()
        items_updated = order.get("items_updated_at")
        items_synced = order.get("fujitsu_items_synced_at")
        if not fujitsu_order_id or not items_updated:
            continue
        if items_synced and str(items_updated) <= str(items_synced):
            continue
        try:
            _rebuild_fujitsu_items(
                order_id=str(order["id"]),
                fujitsu_order_id_str=fujitsu_order_id,
                customer_no=order.get("fujitsu_customer_no"),
                preparer_name=str(order.get("preparer_name") or ""),
                created_at=order.get("created_at"),
                delivery_fee=float(order.get("delivery_fee") or 0),
            )
        except Exception as exc:
            log(f"⚠️ edited-items sync failed for {fujitsu_order_id}: {exc}")


def sync_substitutions() -> None:
    alts = (
        supabase.table("order_item_alternatives")
        .select(
            "id, order_id, status, created_at, "
            "orders!inner(fujitsu_order_id, fujitsu_customer_no, fujitsu_synced_at, "
            "fujitsu_items_synced_at, preparer_name, created_at, total_amount, "
            "delivery_fee, is_being_edited)"
        )
        .in_("status", ["selected", "removed"])
        .not_.is_("orders.fujitsu_order_id", "null")
        .order("created_at", desc=True)
        .limit(50)
        .execute()
    )
    rows = alts.data or []
    if not rows:
        return

    seen_orders: set[str] = set()
    for alt in rows:
        order_id = str(alt.get("order_id") or "")
        if not order_id or order_id in seen_orders:
            continue
        order_wrap = alt.get("orders") or {}
        if isinstance(order_wrap, list):
            order_wrap = order_wrap[0] if order_wrap else {}
        if order_wrap.get("is_being_edited") is True:
            continue
        fujitsu_order_id_str = str(order_wrap.get("fujitsu_order_id") or "").strip()
        synced_at = (
            order_wrap.get("fujitsu_items_synced_at")
            or order_wrap.get("fujitsu_synced_at")
        )
        alt_created = alt.get("created_at")
        if not fujitsu_order_id_str or fujitsu_order_id_str.upper() == "SKIPPED":
            continue
        if synced_at and alt_created and str(alt_created) <= str(synced_at):
            continue
        seen_orders.add(order_id)
        try:
            _rebuild_fujitsu_items(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_order_id_str,
                customer_no=order_wrap.get("fujitsu_customer_no"),
                preparer_name=str(order_wrap.get("preparer_name") or ""),
                created_at=order_wrap.get("created_at"),
                delivery_fee=float(order_wrap.get("delivery_fee") or 0),
            )
        except Exception as exc:
            log(f"⚠️ substitution sync failed for {fujitsu_order_id_str}: {exc}")


def _apply_fujitsu_status(
    *,
    order_id: str,
    fujitsu_order_id_str: str,
    new_status: int,
    old_status: Optional[int],
    created_at: Any,
    cancel_reason: Optional[str] = None,
    preparer_name: str = "",
    driver_name: str = "",
) -> None:
    if not fujitsu_order_id_str or fujitsu_order_id_str.upper() == "SKIPPED":
        return
    if old_status is not None and int(old_status) == int(new_status):
        return

    fujitsu_order_id = int(fujitsu_order_id_str)
    order_no = int(fujitsu_order_id_str[-6:])

    prev = int(old_status) if old_status is not None else STATUS_WAITING_PREP
    prev_name = STATUS.get(prev, "")
    new_name = STATUS.get(new_status, "")
    now = datetime.now()
    bridged_picker = 0
    bridged_pilot = 0

    conn = connect_sql()
    cursor = conn.cursor()
    try:
        # Prefer the OrderDate already stored on the Fujitsu header (Cairo day).
        cursor.execute(
            "SELECT TOP 1 OrderDate FROM hd_orders WHERE OrderId = ?",
            (fujitsu_order_id,),
        )
        row = cursor.fetchone()
        if row and row[0] is not None:
            raw = row[0]
            order_date = raw if isinstance(raw, datetime) else datetime(
                raw.year, raw.month, raw.day
            )
        else:
            try:
                order_date = (
                    datetime.fromisoformat(str(created_at).replace("Z", "+00:00"))
                    .replace(tzinfo=None)
                    if created_at
                    else datetime.now()
                )
            except Exception:
                order_date = datetime.now()

        if new_status == STATUS_CANCELLED:
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?,
                    StatusName = ?,
                    CancelledBy = ?,
                    CancelledByName = ?,
                    CancelledAtStatusCode = StatusCode,
                    CancelReasonName = ?,
                    CancelTime = ?,
                    ModifiedTime = GETDATE(),
                    DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (
                    STATUS_CANCELLED,
                    STATUS[STATUS_CANCELLED],
                    STAFF_USER_ID,
                    STAFF_USER_NAME,
                    truncate(cancel_reason or "إلغاء من سفير ماركت", 200),
                    now,
                    fujitsu_order_id,
                ),
            )
        elif new_status == 3:
            picker_id, picker_name = resolve_picker(
                cursor, preparer_name, allow_default=False
            )
            bridged_picker = int(picker_id or 0)
            started_by_name = truncate(
                picker_name or preparer_name, 150, preparer_name or STAFF_USER_NAME
            )
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?, StatusName = ?,
                    PickerNo = ?,
                    PickerName = ?,
                    PickingStartedBy = ?,
                    PickingStartedByName = ?,
                    PickingStartTime = COALESCE(PickingStartTime, ?),
                    ModifiedTime = GETDATE(), DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (
                    new_status,
                    new_name,
                    bridged_picker,
                    truncate(picker_name or preparer_name, 150, ""),
                    STAFF_USER_ID,
                    started_by_name,
                    now,
                    fujitsu_order_id,
                ),
            )
        elif new_status == 4:
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?, StatusName = ?,
                    PickingEndTime = ?,
                    ModifiedTime = GETDATE(), DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (new_status, new_name, now, fujitsu_order_id),
            )
        elif new_status == 5:
            pilot_no, pilot_name = resolve_pilot(cursor, driver_name)
            bridged_pilot = int(pilot_no or 0)
            started_by_name = truncate(
                pilot_name or driver_name, 150, driver_name or STAFF_USER_NAME
            )
            # Never write the generic «طيار» placeholder.
            if _is_junk_person_name(started_by_name):
                started_by_name = truncate(driver_name, 150, STAFF_USER_NAME)
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?, StatusName = ?,
                    PilotNo = ?,
                    PilotName = ?,
                    DeliveryStartedBy = ?, DeliveryStartedByName = ?,
                    DeliveryStartTime = COALESCE(DeliveryStartTime, ?),
                    ModifiedTime = GETDATE(), DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (
                    new_status,
                    new_name,
                    bridged_pilot,
                    truncate(pilot_name or driver_name, 150, ""),
                    STAFF_USER_ID,
                    started_by_name,
                    now,
                    fujitsu_order_id,
                ),
            )
        elif new_status == 6:
            pilot_no, pilot_name = resolve_pilot(cursor, driver_name)
            bridged_pilot = int(pilot_no or 0)
            closed_by_name = truncate(
                pilot_name or driver_name, 150, driver_name or STAFF_USER_NAME
            )
            if _is_junk_person_name(closed_by_name):
                closed_by_name = truncate(driver_name, 150, STAFF_USER_NAME)
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?, StatusName = ?,
                    PilotNo = CASE
                        WHEN ? > 0 THEN ?
                        ELSE PilotNo
                    END,
                    PilotName = CASE
                        WHEN LTRIM(RTRIM(?)) <> N'' THEN ?
                        ELSE PilotName
                    END,
                    DeliveryStartedByName = CASE
                        WHEN LTRIM(RTRIM(?)) <> N''
                             AND (DeliveryStartedByName IS NULL
                                  OR LTRIM(RTRIM(DeliveryStartedByName)) IN (N'', N'طيار', N'طيار '))
                        THEN ?
                        ELSE DeliveryStartedByName
                    END,
                    DeliveryEndTime = ?, EndTime = ?,
                    ClosedBy = ?, ClosedByName = ?,
                    ModifiedTime = GETDATE(), DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (
                    new_status,
                    new_name,
                    bridged_pilot,
                    bridged_pilot,
                    truncate(pilot_name or driver_name, 150, ""),
                    truncate(pilot_name or driver_name, 150, ""),
                    closed_by_name,
                    closed_by_name,
                    now,
                    now,
                    STAFF_USER_ID,
                    closed_by_name,
                    fujitsu_order_id,
                ),
            )
        else:
            cursor.execute(
                """
                UPDATE hd_orders
                SET PreviousStatusCode = StatusCode,
                    PreviousStatusName = StatusName,
                    StatusCode = ?, StatusName = ?,
                    ModifiedTime = GETDATE(), DateModified = GETDATE()
                WHERE OrderId = ?
                """,
                (new_status, new_name, fujitsu_order_id),
            )

        log_notes = cancel_reason or "safeer_market status sync"
        if new_status in (5, 6) and (driver_name or "").strip():
            log_notes = f"{log_notes} · pilot {(driver_name or '').strip()}"
        insert_hd_order_log(
            cursor,
            order_id=fujitsu_order_id,
            order_date=order_date,
            order_no=order_no,
            old_status=prev,
            new_status=new_status,
            notes=log_notes,
        )
        conn.commit()

        _orders_bridge_update(
            order_id,
            {
                "fujitsu_status_code": new_status,
                "fujitsu_status_synced_at": utc_now_iso(),
                "fujitsu_sync_error": None,
            },
        )
        # Read back Picker/Pilot if we didn't set them in this transition.
        if bridged_picker == 0 and bridged_pilot == 0:
            try:
                cursor.execute(
                    """
                    SELECT ISNULL(PickerNo, 0), ISNULL(PilotNo, 0)
                    FROM hd_orders WHERE OrderId = ?
                    """,
                    (fujitsu_order_id,),
                )
                snap = cursor.fetchone()
                if snap:
                    bridged_picker = int(snap[0] or 0)
                    bridged_pilot = int(snap[1] or 0)
            except Exception:
                pass
        _remember_bridged_state(
            fujitsu_order_id_str, new_status, bridged_picker, bridged_pilot
        )
        log(
            f"📦 status {fujitsu_order_id_str}: {prev}({prev_name}) → "
            f"{new_status}({new_name})"
        )
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


_STATUS_SYNC_DISABLED = False
_REVERSE_STATUS_SYNC_DISABLED = False


def _staff_name_by_fujitsu_id(
    *, role: str, fujitsu_id: int, id_column: str
) -> Optional[str]:
    """Resolve a dashboard staff display name from fujitsu_picker_no / pilot_no."""
    if fujitsu_id <= 0:
        return None
    try:
        res = (
            supabase.table("staff")
            .select("name")
            .eq("role", role)
            .eq(id_column, fujitsu_id)
            .limit(1)
            .execute()
        )
        rows = res.data or []
        if not rows:
            return None
        name = str(rows[0].get("name") or "").strip()
        return name or None
    except Exception as exc:
        log(f"⚠️ staff lookup by {id_column}={fujitsu_id} failed: {exc}")
        return None


def _resolve_preparer_from_fujitsu(
    picker_no: int, picker_name: str
) -> Optional[str]:
    by_id = _staff_name_by_fujitsu_id(
        role="preparer", fujitsu_id=picker_no, id_column="fujitsu_picker_no"
    )
    if by_id:
        return by_id
    name = (picker_name or "").strip()
    if name and not _is_junk_person_name(name):
        return truncate(name, 150)
    return None


def _resolve_driver_from_fujitsu(pilot_no: int, pilot_name: str) -> Optional[str]:
    by_id = _staff_name_by_fujitsu_id(
        role="driver", fujitsu_id=pilot_no, id_column="fujitsu_pilot_no"
    )
    if by_id:
        return by_id
    name = (pilot_name or "").strip()
    if name and not _is_junk_person_name(name):
        return truncate(name, 150)
    return None


def _fetch_fujitsu_order_snapshots(
    cursor, order_ids: list[int]
) -> dict[int, dict[str, Any]]:
    """Read StatusCode / Picker / Pilot / customer / totals for OrderIds."""
    if not order_ids:
        return {}
    out: dict[int, dict[str, Any]] = {}
    # Chunk to stay under SQL Server parameter limits.
    chunk_size = 80
    for i in range(0, len(order_ids), chunk_size):
        chunk = order_ids[i : i + chunk_size]
        placeholders = ",".join("?" for _ in chunk)
        cursor.execute(
            f"""
            SELECT
                OrderId,
                StatusCode,
                StatusName,
                ISNULL(PickerNo, 0) AS PickerNo,
                LTRIM(RTRIM(ISNULL(PickerName, N''))) AS PickerName,
                ISNULL(PilotNo, 0) AS PilotNo,
                LTRIM(RTRIM(ISNULL(PilotName, N''))) AS PilotName,
                DateModified,
                ModifiedTime,
                PickingEndTime,
                PickingStartTime,
                InvoiceNo,
                InvoiceDate,
                ISNULL(CashierNo, 0) AS CashierNo,
                ISNULL(OrderLineCount, 0) AS OrderLineCount,
                ISNULL(CustomerNo, 0) AS CustomerNo,
                ISNULL(TotalValue, 0) AS TotalValue,
                ISNULL(DeliveryFees, 0) AS DeliveryFees,
                CreatedTime,
                DateCreated
            FROM hd_orders
            WHERE OrderId IN ({placeholders})
            """,
            tuple(chunk),
        )
        for row in cursor.fetchall():
            out[int(row[0])] = {
                "order_id": int(row[0]),
                "status_code": int(row[1] or 0),
                "status_name": str(row[2] or "").strip(),
                "picker_no": int(row[3] or 0),
                "picker_name": str(row[4] or "").strip(),
                "pilot_no": int(row[5] or 0),
                "pilot_name": str(row[6] or "").strip(),
                "date_modified": row[7],
                "modified_time": row[8],
                "picking_end_time": row[9],
                "picking_start_time": row[10],
                "invoice_no": row[11],
                "invoice_date": row[12],
                "cashier_no": int(row[13] or 0),
                "order_line_count": int(row[14] or 0),
                "customer_no": int(row[15] or 0),
                "total_value": float(row[16] or 0),
                "delivery_fees": float(row[17] or 0),
                "created_time": row[18],
                "date_created": row[19],
            }
    return out


# hd_orders StatusCodes that mean prep/cashier finished (forward path only).
# Do NOT treat 7/101/102 (re-receive / re-prep) as cashier completion.
_HD_CASHIER_DONE_STATUS_CODES = frozenset(
    {
        STATUS_PREP_DONE,  # 4 تم تجهيز الطلب
        5,  # جارى توصيل الطلب
        6,  # تم توصيل الطلب
    }
)


def _fujitsu_hd_cashier_completed(snap: dict[str, Any]) -> bool:
    """True when hd_orders itself shows cashier / prep-done fields.

    On this store StatusCode often stays 3 after ringing — prefer
    sal_invoices matching. Only StatusCode 4/5/6 or InvoiceNo count;
    StatusCode 7/101/102 are re-open states, NOT completion.
    """
    status_code = int(snap.get("status_code") or 0)
    if status_code in _HD_CASHIER_DONE_STATUS_CODES:
        return True
    try:
        inv = int(snap.get("invoice_no") or 0)
    except (TypeError, ValueError):
        inv = 0
    if inv > 0:
        return True
    if snap.get("invoice_date") is not None:
        return True
    try:
        if int(snap.get("cashier_no") or 0) > 0:
            return True
    except (TypeError, ValueError):
        pass
    return False


# Back-compat alias used by reverse-sync paths.
def _fujitsu_cashier_completed(snap: dict[str, Any]) -> bool:
    return _fujitsu_hd_cashier_completed(snap)


# retail.dbo.sal_invoices holds several document kinds side by side:
#   2080  فاتورة بيع — the closed, paid sales invoice (the only one that
#         moves stock and carries sal_invoice_payments rows)
#    354  open / voided cashier basket (payedvalue 0)
#    355  suspended / parked receipt
#    357  voided lines (sal_invoices_items only)
#   2030  returns (sal_invoices_items)
# 354/355 carry the customer's customerno and the order's salesdoc while the
# cashier is still scanning, so every invoice read goes through this filter.
# status / end_time / pay_date are unused (NULL) on this POS; transdate is
# the close timestamp.
POS_SALES_TRANSTYPE = 201
POS_CLOSED_INVOICE_DOCTYPE = 2080
POS_PAYMENT_TOLERANCE = 1.0


def _closed_invoice_where(alias: str = "h") -> str:
    """SQL predicate true only for finalized, paid sal_invoices rows."""
    a = alias
    return (
        f"{a}.transtype = {POS_SALES_TRANSTYPE} "
        f"AND {a}.doctype = {POS_CLOSED_INVOICE_DOCTYPE} "
        f"AND ISNULL({a}.invoiceno, 0) > 0 "
        f"AND {a}.invoicedate IS NOT NULL "
        f"AND {a}.transdate IS NOT NULL "
        f"AND ISNULL({a}.totalvalue, 0) > 0 "
        f"AND ISNULL({a}.payedvalue, 0) > 0 "
        f"AND ABS(ISNULL({a}.totalvalue, 0) - ISNULL({a}.payedvalue, 0)) "
        f"<= {POS_PAYMENT_TOLERANCE} "
        "AND EXISTS (SELECT 1 FROM sal_invoice_payments cp WITH (NOLOCK) "
        f"WHERE cp.branch = {a}.branch AND cp.transtype = {a}.transtype "
        f"AND cp.doctype = {a}.doctype AND cp.invoiceno = {a}.invoiceno "
        f"AND cp.invoicedate = {a}.invoicedate AND cp.pos_id = {a}.pos_id "
        "AND ISNULL(cp.tender_type, 0) <> 0)"
    )


def _is_closed_retail_invoice(inv: Optional[dict[str, Any]]) -> bool:
    """Python-side guard mirroring [_closed_invoice_where]."""
    if not inv:
        return False
    try:
        if int(inv.get("doctype") or 0) != POS_CLOSED_INVOICE_DOCTYPE:
            return False
        if int(inv.get("invoiceno") or 0) <= 0:
            return False
        if inv.get("transdate") is None:
            return False
        total = float(inv.get("totalvalue") or 0)
        paid = float(inv.get("payedvalue") or 0)
    except (TypeError, ValueError):
        return False
    return total > 0 and paid > 0 and abs(total - paid) <= POS_PAYMENT_TOLERANCE


def normalize_customer_code(value: Any) -> int:
    """' 002001465 ' / '2001465.0' / 2001465 → 2001465 (0 when absent)."""
    if value is None:
        return 0
    text = str(value).strip()
    if text.endswith(".0"):
        text = text[:-2]
    digits = "".join(ch for ch in text if ch.isdigit()).lstrip("0")
    if not digits:
        return 0
    try:
        return int(digits)
    except ValueError:
        return 0


def _normalize_salesdoc(value: Any) -> str:
    text = str(value or "").strip()
    if text.isdigit():
        return text.lstrip("0")
    return text


def _salesdoc_is_order_ref(value: Any) -> bool:
    """True when salesdoc is a Fujitsu hd_orders OrderId (yyMMdd + 6 digits)."""
    text = _normalize_salesdoc(value)
    return len(text) == 12 and text.isdigit()


def _format_retail_invoice_code(inv: dict[str, Any]) -> str:
    """Build `1/7/101/291126` from the invoice's own key.

    issue_org is deliberately ignored: on a closed invoice it names the
    suspended (355) receipt that was recalled, i.e. a different document.
    """
    dt = inv.get("invoicedate") or inv.get("transdate")
    if isinstance(dt, datetime):
        ddmmyy = dt.strftime("%d%m%y")
    else:
        ddmmyy = "000000"
    try:
        invoiceno = int(inv.get("invoiceno") or 0)
        pos_id = int(inv.get("pos_id") or 0)
        branch = int(inv.get("branch") or BRANCH_ID)
    except (TypeError, ValueError):
        return "?"
    return f"{invoiceno}/{pos_id}/{branch}/{ddmmyy}"


def _retail_invoice_key(inv: dict[str, Any]) -> tuple[Any, ...]:
    dt = inv.get("invoicedate")
    day = dt.date() if isinstance(dt, datetime) else dt
    return (
        int(inv.get("branch") or 0),
        int(inv.get("pos_id") or 0),
        int(inv.get("invoiceno") or 0),
        str(day),
    )


_RETAIL_INVOICE_SELECT = """
    SELECT
        h.branch, h.pos_id, h.invoiceno, h.invoice_id, h.cashierno,
        h.customerno, h.totalvalue, h.transdate, h.invoicedate,
        h.is_delivery, h.delivery,
        LTRIM(RTRIM(ISNULL(h.a_customername, N''))) AS a_customername,
        LTRIM(RTRIM(ISNULL(h.issue_org, N''))) AS issue_org,
        LTRIM(RTRIM(ISNULL(h.salesdoc, N''))) AS salesdoc,
        h.doctype, h.payedvalue
    FROM sal_invoices h WITH (NOLOCK)
"""


def _retail_invoice_from_row(row: Any) -> dict[str, Any]:
    return {
        "branch": int(row[0] or 0),
        "pos_id": int(row[1] or 0),
        "invoiceno": int(row[2] or 0),
        "invoice_id": int(row[3] or 0),
        "cashierno": int(row[4] or 0),
        "customerno": normalize_customer_code(row[5]),
        "totalvalue": float(row[6] or 0),
        "transdate": row[7],
        "invoicedate": row[8],
        "is_delivery": int(row[9] or 0),
        "delivery": int(row[10] or 0),
        "a_customername": str(row[11] or "").strip(),
        "issue_org": str(row[12] or "").strip(),
        "salesdoc": _normalize_salesdoc(row[13]),
        "doctype": int(row[14] or 0),
        "payedvalue": float(row[15] or 0),
    }


def _fetch_retail_delivery_invoices(
    cursor,
    customer_nos: list[int],
    *,
    day_from: datetime,
    day_to: datetime,
) -> dict[int, list[dict[str, Any]]]:
    """Closed delivery sal_invoices keyed by Fujitsu CustomerNo."""
    out: dict[int, list[dict[str, Any]]] = {}
    nos = sorted(
        {n for n in (normalize_customer_code(v) for v in customer_nos) if n > 0}
    )
    if not nos:
        return out
    chunk_size = 80
    for i in range(0, len(nos), chunk_size):
        chunk = nos[i : i + chunk_size]
        placeholders = ",".join("?" for _ in chunk)
        cursor.execute(
            f"""
            {_RETAIL_INVOICE_SELECT}
            WHERE h.customerno IN ({placeholders})
              AND h.invoicedate >= ?
              AND h.invoicedate < ?
              AND {_closed_invoice_where("h")}
              AND (
                ISNULL(h.is_delivery, 0) = 1
                OR ISNULL(h.delivery, 0) <> 0
              )
            ORDER BY h.transdate DESC
            """,
            tuple(chunk) + (day_from, day_to),
        )
        for row in cursor.fetchall():
            inv = _retail_invoice_from_row(row)
            if _is_closed_retail_invoice(inv):
                out.setdefault(inv["customerno"], []).append(inv)
    return out


def _fetch_retail_invoices_by_salesdoc(
    cursor,
    salesdocs: list[str],
    *,
    day_from: datetime,
    day_to: datetime,
) -> dict[str, list[dict[str, Any]]]:
    """Closed invoices carrying one of [salesdocs], newest first."""
    out: dict[str, list[dict[str, Any]]] = {}
    docs = sorted({d for d in (_normalize_salesdoc(v) for v in salesdocs) if d})
    for i in range(0, len(docs), 80):
        chunk = docs[i : i + 80]
        placeholders = ",".join("?" for _ in chunk)
        cursor.execute(
            f"""
            {_RETAIL_INVOICE_SELECT}
            WHERE h.invoicedate >= ?
              AND h.invoicedate < ?
              AND h.salesdoc IN ({placeholders})
              AND {_closed_invoice_where("h")}
            ORDER BY h.transdate DESC
            """,
            (day_from, day_to) + tuple(chunk),
        )
        for row in cursor.fetchall():
            inv = _retail_invoice_from_row(row)
            if _is_closed_retail_invoice(inv):
                out.setdefault(inv["salesdoc"], []).append(inv)
    return out


def _fetch_closed_invoice_by_code(cursor, code: str) -> Optional[dict[str, Any]]:
    """The closed invoice named by [code], or None (open/void/missing)."""
    parsed = _parse_invoice_code_parts(code)
    if not parsed:
        return None
    invoiceno, pos_id, branch, idate = parsed
    cursor.execute(
        f"""
        {_RETAIL_INVOICE_SELECT}
        WHERE h.branch = ? AND h.pos_id = ? AND h.invoiceno = ?
          AND h.invoicedate >= ? AND h.invoicedate < ?
          AND {_closed_invoice_where("h")}
        ORDER BY h.transdate DESC
        """,
        (branch, pos_id, invoiceno, idate, idate + timedelta(days=1)),
    )
    row = cursor.fetchone()
    if not row:
        return None
    inv = _retail_invoice_from_row(row)
    return inv if _is_closed_retail_invoice(inv) else None


def _normalize_invoice_code(code: Any) -> str:
    return str(code or "").strip()


def _invoice_trans_utc(inv: dict[str, Any]) -> Optional[datetime]:
    inv_ts = _sql_egypt_to_utc(inv.get("transdate"))
    if inv_ts is None:
        inv_ts = _sql_egypt_to_utc(inv.get("invoicedate"))
    return inv_ts


def _order_is_within_invoice_match_window(order: dict[str, Any]) -> bool:
    """True when the order is from the current shift (last 12 hours)."""
    created = _parse_iso_dt(order.get("created_at")) or _parse_iso_dt(
        order.get("prep_started_at")
    )
    if created is None:
        return False
    age = datetime.now(timezone.utc) - created
    return age <= timedelta(hours=INVOICE_MATCH_MAX_AGE_HOURS)


def _order_total_for_match(
    order: dict[str, Any], snap: Optional[dict[str, Any]]
) -> float:
    try:
        if order.get("total_amount") is not None:
            return float(order.get("total_amount") or 0)
    except (TypeError, ValueError):
        pass
    if snap:
        try:
            return float(snap.get("total_value") or 0)
        except (TypeError, ValueError):
            return 0.0
    return 0.0


def _invoice_eligible_for_order(
    order: dict[str, Any],
    inv: dict[str, Any],
    *,
    used_keys: set[tuple[Any, ...]],
    claimed_codes: set[str],
    require_fresh: bool = True,
    ignore_claimed: bool = False,
) -> Optional[datetime]:
    """Return invoice UTC time when eligible; else None.

    Hard rules:
      - invoice code not already claimed (unless ignore_claimed / salesdoc)
      - order within last 12h AND same Egypt calendar day as invoice
        (when require_fresh) — blocks yesterday overnight steals
      - invoice timestamp strictly AFTER order.created_at
      - invoice timestamp >= prep_started_at - 30s (never minutes early)
    """
    if not _is_closed_retail_invoice(inv):
        return None
    key = _retail_invoice_key(inv)
    if key in used_keys:
        return None
    code = _normalize_invoice_code(_format_retail_invoice_code(inv))
    if code and (not ignore_claimed) and code in claimed_codes:
        return None
    salesdoc = _normalize_salesdoc(inv.get("salesdoc"))
    own_doc = _normalize_salesdoc(order.get("fujitsu_order_id"))
    if _salesdoc_is_order_ref(salesdoc) and salesdoc != own_doc:
        # Rung up for a different order of the same customer.
        return None
    if require_fresh and not _order_is_within_invoice_match_window(order):
        return None

    inv_ts = _invoice_trans_utc(inv)
    if inv_ts is None:
        return None

    created = _parse_iso_dt(order.get("created_at"))
    if created is not None and inv_ts.timestamp() <= created.timestamp():
        # Older invoice (e.g. previous order for same customer) — never match.
        return None

    if require_fresh and created is not None:
        # Never let a previous Egypt calendar day steal today's invoice.
        inv_day = inv_ts.astimezone(EGYPT_TZ).date()
        created_day = created.astimezone(EGYPT_TZ).date()
        if created_day < inv_day:
            return None

    prep_started = _parse_iso_dt(order.get("prep_started_at"))
    if prep_started is not None and not (salesdoc and salesdoc == own_doc):
        earliest = prep_started.timestamp() - INVOICE_PREP_START_SKEW_SECONDS
        if inv_ts.timestamp() < earliest:
            return None

    return inv_ts


def _score_order_for_invoice(
    order: dict[str, Any],
    snap: Optional[dict[str, Any]],
    inv: dict[str, Any],
    inv_ts: datetime,
) -> tuple[int, float, float]:
    """Lower tuple wins: (exact_total_rank, time_gap_sec, -created_ts).

    Prefer exact total (<=0.50), then closest prep/created before invoice,
    then newest order.
    """
    expected = _order_total_for_match(order, snap)
    inv_total = float(inv.get("totalvalue") or 0)
    total_delta = abs(inv_total - expected) if expected > 0 else 999.0
    exact_rank = 0 if total_delta <= INVOICE_TOTAL_EXACT_TOLERANCE else 1

    anchor = (
        _parse_iso_dt(order.get("prep_started_at"))
        or _parse_iso_dt(order.get("created_at"))
    )
    if anchor is not None:
        gap = max(0.0, inv_ts.timestamp() - anchor.timestamp())
        created_ts = anchor.timestamp()
    else:
        gap = 1e12
        created_ts = 0.0
    # Newest eligible order first → larger created_ts sorts earlier via negation.
    return (exact_rank, gap, -created_ts)


def _match_order_for_retail_invoice(
    inv: dict[str, Any],
    *,
    orders_by_fj: dict[str, dict[str, Any]],
    snapshots: dict[int, dict[str, Any]],
    fj_by_customer: dict[int, list[str]],
    used_order_ids: set[str],
    used_keys: set[tuple[Any, ...]],
    claimed_codes: set[str],
) -> Optional[tuple[str, dict[str, Any]]]:
    """Pick the best preparing order for one sal_invoices row.

    Priority:
      1. Exact salesdoc / QR == fujitsu_order_id
      2. Same customer, last 12h, exact total, newest-before-invoice
    """
    key = _retail_invoice_key(inv)
    if key in used_keys:
        return None

    inv_ts = _invoice_trans_utc(inv)
    if inv_ts is None:
        return None

    salesdoc = _normalize_salesdoc(inv.get("salesdoc"))
    if _salesdoc_is_order_ref(salesdoc) and (
        salesdoc not in orders_by_fj or salesdoc in used_order_ids
    ):
        return None
    if salesdoc and salesdoc in orders_by_fj and salesdoc not in used_order_ids:
        order = orders_by_fj[salesdoc]
        # Direct OrderId/QR hit (salesdoc) — authoritative even if a stale
        # order wrongly claimed the same invoice code earlier.
        if _invoice_eligible_for_order(
            order,
            inv,
            used_keys=used_keys,
            claimed_codes=claimed_codes,
            require_fresh=False,
            ignore_claimed=True,
        ) is not None:
            return salesdoc, inv

    code = _normalize_invoice_code(_format_retail_invoice_code(inv))
    if code and code in claimed_codes:
        return None

    cust = normalize_customer_code(inv.get("customerno"))
    candidates: list[tuple[tuple[int, float, float], str]] = []
    for fj_str in fj_by_customer.get(cust, []):
        if fj_str in used_order_ids:
            continue
        order = orders_by_fj.get(fj_str)
        if not order:
            continue
        if (
            _invoice_eligible_for_order(
                order,
                inv,
                used_keys=used_keys,
                claimed_codes=claimed_codes,
                require_fresh=True,
            )
            is None
        ):
            continue
        try:
            fj_id = int(fj_str)
        except (TypeError, ValueError):
            continue
        snap = snapshots.get(fj_id)
        expected = _order_total_for_match(order, snap)
        inv_total = float(inv.get("totalvalue") or 0)
        total_delta = abs(inv_total - expected) if expected > 0 else 999.0
        # Soft reject large total mismatches unless nothing else matches later.
        if expected > 0 and total_delta > 1.0:
            continue
        score = _score_order_for_invoice(order, snap, inv, inv_ts)
        candidates.append((score, fj_str))

    if not candidates:
        # Fallback: same customer / fresh / time-eligible, ignore total drift.
        for fj_str in fj_by_customer.get(cust, []):
            if fj_str in used_order_ids:
                continue
            order = orders_by_fj.get(fj_str)
            if not order:
                continue
            if (
                _invoice_eligible_for_order(
                    order,
                    inv,
                    used_keys=used_keys,
                    claimed_codes=claimed_codes,
                    require_fresh=True,
                )
                is None
            ):
                continue
            try:
                fj_id = int(fj_str)
            except (TypeError, ValueError):
                continue
            score = _score_order_for_invoice(
                order, snapshots.get(fj_id), inv, inv_ts
            )
            # Force non-exact total rank.
            candidates.append(((1, score[1], score[2]), fj_str))

    if not candidates:
        return None
    candidates.sort(key=lambda x: x[0])
    return candidates[0][1], inv


def _match_retail_invoice_for_order(
    order: dict[str, Any],
    snap: dict[str, Any],
    invoices: list[dict[str, Any]],
    used_keys: set[tuple[Any, ...]],
    claimed_codes: Optional[set[str]] = None,
) -> Optional[dict[str, Any]]:
    """Legacy single-order matcher (prefer invoice→order assignment instead)."""
    if not invoices:
        return None
    claimed = claimed_codes if claimed_codes is not None else _claimed_invoice_codes
    fj = str(order.get("fujitsu_order_id") or "").strip()

    # Prefer direct salesdoc hit for this order.
    for inv in invoices:
        salesdoc = str(inv.get("salesdoc") or "").strip()
        if salesdoc and fj and salesdoc == fj:
            if (
                _invoice_eligible_for_order(
                    order,
                    inv,
                    used_keys=used_keys,
                    claimed_codes=claimed,
                    require_fresh=False,
                )
                is not None
            ):
                return inv

    expected = _order_total_for_match(order, snap)
    scored: list[tuple[tuple[int, float, float], dict[str, Any]]] = []
    for inv in invoices:
        inv_ts = _invoice_eligible_for_order(
            order,
            inv,
            used_keys=used_keys,
            claimed_codes=claimed,
            require_fresh=True,
        )
        if inv_ts is None:
            continue
        total = float(inv.get("totalvalue") or 0)
        total_delta = abs(total - expected) if expected > 0 else 999.0
        if expected > 0 and total_delta > 1.0:
            continue
        scored.append((_score_order_for_invoice(order, snap, inv, inv_ts), inv))

    if not scored:
        return None
    # For order→invoice, prefer exact total then *newest* invoice (smallest gap).
    scored.sort(key=lambda x: x[0])
    return scored[0][1]


def _ensure_claimed_invoice_codes_loaded() -> None:
    """Seed claimed invoice codes from today's Supabase orders once."""
    global _claimed_invoice_codes_loaded, _FUJITSU_INVOICE_CODE_DISABLED
    if _claimed_invoice_codes_loaded:
        return
    _claimed_invoice_codes_loaded = True
    if _FUJITSU_INVOICE_CODE_DISABLED:
        return
    try:
        now_utc = datetime.now(timezone.utc)
        day_from = (
            datetime(now_utc.year, now_utc.month, now_utc.day, tzinfo=timezone.utc)
            - timedelta(days=1)
        ).isoformat()
        res = (
            supabase.table("orders")
            .select("fujitsu_invoice_code")
            .not_.is_("fujitsu_invoice_code", "null")
            .gte("created_at", day_from)
            .limit(500)
            .execute()
        )
        for row in res.data or []:
            code = _normalize_invoice_code(row.get("fujitsu_invoice_code"))
            if code:
                _claimed_invoice_codes.add(code)
        if _claimed_invoice_codes:
            log(
                f"🧾 loaded {len(_claimed_invoice_codes)} claimed invoice "
                f"code(s) from Supabase"
            )
    except Exception as exc:
        msg = str(exc).lower()
        if "fujitsu_invoice_code" in msg:
            _FUJITSU_INVOICE_CODE_DISABLED = True
            log(
                "⚠️ orders.fujitsu_invoice_code missing — apply migration "
                "20261129090000_orders_fujitsu_invoice_code.sql "
                "(in-memory claim set still active this process)"
            )
        else:
            log(f"⚠️ failed loading claimed invoice codes: {exc}")


def _claim_invoice_code(code: str) -> None:
    code = _normalize_invoice_code(code)
    if code:
        _claimed_invoice_codes.add(code)


def _status_is_forward_or_same(current: str, mapped: str) -> bool:
    """True when mapped is same rank or later in the delivery lifecycle."""
    cur = (current or "").strip().lower()
    nxt = (mapped or "").strip().lower()
    if cur in ("canceled",):
        cur = "cancelled"
    if nxt in ("canceled",):
        nxt = "cancelled"
    if nxt == "cancelled":
        return True
    if cur == "cancelled":
        # Don't un-cancel from Fujitsu StatusCode echoes.
        return nxt == "cancelled"
    cur_rank = _STATUS_FORWARD_RANK.get(cur)
    nxt_rank = _STATUS_FORWARD_RANK.get(nxt)
    if cur_rank is None or nxt_rank is None:
        return cur == nxt
    return nxt_rank >= cur_rank


def compute_prep_score_pct(
    duration_seconds: int, item_count: int
) -> float:
    """Fair target-time KPI: 100% if within target, else ratio * 100."""
    items = max(int(item_count or 0), 0)
    target = PREP_SCORE_BASE_SECONDS + (items * PREP_SCORE_SECONDS_PER_ITEM)
    duration = max(int(duration_seconds or 0), 0)
    if duration <= target:
        return 100.0
    if duration <= 0:
        return 100.0
    return max(0.0, round((target / duration) * 100, 1))


def _count_supabase_order_items(order_id: str) -> int:
    try:
        res = (
            supabase.table("order_items")
            .select("id", count="exact")
            .eq("order_id", order_id)
            .execute()
        )
        if res.count is not None:
            return int(res.count)
        return len(res.data or [])
    except Exception as exc:
        log(f"⚠️ item count failed for {order_id}: {exc}")
        return 0


def _parse_iso_dt(raw: Any) -> Optional[datetime]:
    if raw is None:
        return None
    if isinstance(raw, datetime):
        dt = raw
    else:
        text = str(raw).strip()
        if not text:
            return None
        try:
            dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
        except ValueError:
            return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _sql_egypt_to_utc(raw: Any) -> Optional[datetime]:
    """Interpret naive SQL Server datetimes as Egypt local → UTC."""
    if raw is None:
        return None
    if isinstance(raw, datetime):
        dt = raw
    else:
        text = str(raw).strip()
        if not text:
            return None
        try:
            dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
        except ValueError:
            return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=EGYPT_TZ).astimezone(timezone.utc)
    return dt.astimezone(timezone.utc)


def _build_prep_kpi_patch(
    order: dict[str, Any],
    *,
    completed_at: Optional[datetime] = None,
    item_count_hint: int = 0,
) -> dict[str, Any]:
    """prep_completed_at + duration + score fields for a finishing order."""
    done = completed_at or datetime.now(timezone.utc)
    if done.tzinfo is None:
        done = done.replace(tzinfo=timezone.utc)
    started = _parse_iso_dt(order.get("prep_started_at")) or _parse_iso_dt(
        order.get("created_at")
    )
    if started is None:
        started = done
    raw_duration = max(0, int((done - started).total_seconds()))
    # Official Admin/Reception hold time never penalizes punctuality.
    hold_secs = 0
    try:
        hold_secs = max(0, int(order.get("total_hold_seconds") or 0))
    except (TypeError, ValueError):
        hold_secs = 0
    if order.get("is_on_hold") and order.get("hold_started_at"):
        hold_started = _parse_iso_dt(order.get("hold_started_at"))
        if hold_started is not None:
            hold_secs += max(0, int((done - hold_started).total_seconds()))
    duration = max(0, raw_duration - hold_secs)
    order_id = str(order.get("id") or "")
    items = int(item_count_hint or 0)
    if items <= 0 and order_id:
        items = _count_supabase_order_items(order_id)
    score = compute_prep_score_pct(duration, items)
    patch: dict[str, Any] = {
        "prep_completed_at": done.isoformat(),
        "prep_duration_seconds": duration,
        "prep_score_pct": score,
        "prep_item_count": items,
        "is_switched": False,
        "is_on_hold": False,
        "hold_started_at": None,
        "total_hold_seconds": hold_secs,
    }
    if not order.get("prep_started_at"):
        patch["prep_started_at"] = started.isoformat()
    return patch


def _format_prep_minutes(duration_seconds: int) -> str:
    minutes = duration_seconds / 60.0
    if minutes < 10:
        return f"{minutes:.1f} د"
    return f"{int(round(minutes))} د"


# ---------------------------------------------------------------------------
# Fujitsu cashier invoice snapshot («مقارنة الطلب بالسيستم»)
# ---------------------------------------------------------------------------

_WEIGHT_UNIT_CODES = {2001}  # sys_unit: كيلوجرام
_WEIGHT_UNIT_NAMES = {
    "وزن", "بالوزن", "الوزن", "كيلو", "كجم", "كيلوجرام", "كيلوغرام",
    "kg", "kgs", "kilo", "kilogram",
}
# ±50g on weight lines (scale pack variance). Piece/box stay exact.
_WEIGHT_QTY_TOLERANCE_KG = 0.050
_FUJITSU_INVOICE_ITEMS_DISABLED = False


def _fetch_sal_invoice_items(
    cursor, inv: dict[str, Any]
) -> list[dict[str, Any]]:
    """Finalized line items from retail.dbo.sal_invoices_items (+ Arabic name).

    Voided / re-scanned lines stay in sal_invoices_items but the POS leaves
    `is_gift` and `discount_no` NULL on them; finalized lines always carry
    both (verified read-only: header totalvalue == SUM(finalized lines) on
    98.7% of delivery invoices vs 81.7% when summing every line). Invoices
    where no line carries the flags (old / offline receipts) keep all lines.

    `unit_price` is the NET charged unit price (totalvalue / qty, after any
    POS promotion); `base_unit_price` is the pre-discount shelf price.
    """
    branch = int(inv.get("branch") or 0)
    pos_id = int(inv.get("pos_id") or 0)
    invoiceno = int(inv.get("invoiceno") or 0)
    idate = inv.get("invoicedate")
    if not branch or not invoiceno or idate is None:
        return []
    cursor.execute(
        """
        SELECT
            LTRIM(RTRIM(CAST(i.barcode AS NVARCHAR(50)))) AS barcode,
            LTRIM(RTRIM(CAST(i.itemean AS NVARCHAR(50)))) AS itemean,
            i.unit,
            ISNULL(i.peices, 1) AS peices,
            i.qty,
            i.unitprice,
            i.totalvalue,
            ISNULL(i.itemtype, 0) AS itemtype,
            LTRIM(RTRIM(ISNULL(v.AName, N''))) AS a_name,
            LTRIM(RTRIM(ISNULL(u.a_name, N''))) AS unit_name,
            CASE WHEN i.is_gift IS NOT NULL OR i.discount_no IS NOT NULL
                 THEN 1 ELSE 0 END AS finalized,
            ISNULL(i.discountvalue, 0) AS discountvalue,
            i.transno,
            ISNULL(i.tax_value, 0) AS tax_value
        FROM sal_invoices_items i WITH (NOLOCK)
        LEFT JOIN v_hd_items v WITH (NOLOCK)
          ON LTRIM(RTRIM(CAST(v.Barcode AS NVARCHAR(50))))
           = LTRIM(RTRIM(CAST(i.barcode AS NVARCHAR(50))))
        LEFT JOIN sys_unit u WITH (NOLOCK)
          ON u.unit = i.unit
        WHERE i.branch = ?
          AND i.pos_id = ?
          AND i.invoiceno = ?
          AND i.transtype = ?
          AND i.doctype = ?
          AND CONVERT(date, i.invoicedate) = CONVERT(date, ?)
        ORDER BY i.transno
        """,
        (
            branch,
            pos_id,
            invoiceno,
            POS_SALES_TRANSTYPE,
            POS_CLOSED_INVOICE_DOCTYPE,
            idate,
        ),
    )
    rows = cursor.fetchall() or []
    any_finalized = any(int(r[10] or 0) == 1 for r in rows)
    out: list[dict[str, Any]] = []
    for row in rows:
        if any_finalized and int(row[10] or 0) != 1:
            continue  # voided / cancelled on the register before payment
        barcode = str(row[0] or "").strip()
        itemean = str(row[1] or "").strip()
        unit_code = int(row[2] or 0)
        try:
            pieces = int(float(row[3] or 1))
        except (TypeError, ValueError):
            pieces = 1
        if pieces < 1:
            pieces = 1
        try:
            qty = float(row[4] or 0)
        except (TypeError, ValueError):
            qty = 0.0
        try:
            unit_price = float(row[5] or 0)
        except (TypeError, ValueError):
            unit_price = 0.0
        try:
            line_total = float(row[6] or 0)
        except (TypeError, ValueError):
            line_total = 0.0
        itemtype = int(row[7] or 0)
        name = str(row[8] or "").strip() or f"صنف {barcode or itemean}"
        unit_name = str(row[9] or "").strip()
        try:
            line_discount = float(row[11] or 0)
        except (TypeError, ValueError):
            line_discount = 0.0
        base_unit_price = unit_price
        net_unit_price = (
            line_total / qty if abs(qty) > 1e-9 else unit_price
        )
        is_promo = line_discount > 0.005 or (
            abs(qty) > 1e-9 and base_unit_price * qty - line_total > 0.05
        )
        unit_l = unit_name.strip().lower()
        is_weight = (
            unit_code in _WEIGHT_UNIT_CODES
            or unit_l in _WEIGHT_UNIT_NAMES
            or (pieces <= 1 and abs(qty - round(qty)) > 1e-6 and qty > 0)
        )
        # Delivery / service lines are not compared to customer order items.
        is_service = (
            itemtype == 1
            or "خدمة توصيل" in name
            or "توصيل" == name
            or barcode.startswith("201171")
        )
        out.append(
            {
                "barcode": barcode,
                "item_code": itemean,
                "name": name,
                "qty": round(qty, 4),
                "unit": unit_name or ("وزن" if is_weight else "قطعة"),
                "pieces": pieces,
                "is_weight": bool(is_weight),
                "unit_price": round(net_unit_price, 4),
                "base_unit_price": round(base_unit_price, 4),
                "line_discount": round(line_discount, 4),
                "is_promo": bool(is_promo),
                "line_total": round(line_total, 4),
                "is_service": bool(is_service),
                "seq": int(row[12] or 0),
                "tax_value": round(float(row[13] or 0), 4),
            }
        )
    return out


def _enrich_retail_invoice_items(cursor, invoices: list[dict[str, Any]]) -> None:
    for inv in invoices:
        if "items" in inv:
            continue
        try:
            inv["items"] = _fetch_sal_invoice_items(cursor, inv)
        except Exception as exc:
            log(f"⚠️ sal_invoices_items fetch failed: {exc}")
            inv["items"] = []


def _load_order_items_for_compare(order_id: str) -> list[dict[str, Any]]:
    """Supabase order_items shaped like the Fujitsu invoice snapshot."""
    try:
        res = (
            supabase.table("order_items")
            .select(
                "quantity, weight_in_grams, price_at_time, "
                "products(barcode, name, unit, pieces, is_weight_based, "
                "pos_item_ean)"
            )
            .eq("order_id", order_id)
            .execute()
        )
    except Exception as exc:
        log(f"⚠️ order_items load for compare failed: {exc}")
        return []
    out: list[dict[str, Any]] = []
    for row in res.data or []:
        product = row.get("products") or {}
        if isinstance(product, list):
            product = product[0] if product else {}
        barcode = str(product.get("barcode") or "").strip()
        item_code = str(product.get("pos_item_ean") or "").strip()
        name = str(product.get("name") or "").strip() or "صنف"
        try:
            pieces = int(product.get("pieces") or 1)
        except (TypeError, ValueError):
            pieces = 1
        if pieces < 1:
            pieces = 1
        weight = row.get("weight_in_grams")
        try:
            grams = int(weight) if weight is not None else 0
        except (TypeError, ValueError):
            grams = 0
        flagged = product.get("is_weight_based") is True
        is_weight = grams > 0 or (flagged and pieces <= 1)
        try:
            qty_pieces = int(row.get("quantity") or 0)
        except (TypeError, ValueError):
            qty_pieces = 0
        try:
            unit_price = float(row.get("price_at_time") or 0)
        except (TypeError, ValueError):
            unit_price = 0.0
        if is_weight and grams > 0:
            qty = round(grams / 1000.0, 4)  # kg — same unit as Fujitsu weight lines
            line_total = round(unit_price, 4)  # price_at_time already line total for weight
        else:
            qty = float(qty_pieces)
            line_total = round(unit_price * qty_pieces, 4)
        unit = str(product.get("unit") or "").strip() or (
            "وزن" if is_weight else "قطعة"
        )
        out.append(
            {
                "barcode": barcode,
                "item_code": item_code,
                "name": name,
                "qty": qty,
                "unit": unit,
                "pieces": pieces,
                "is_weight": is_weight,
                "unit_price": round(unit_price, 4),
                "line_total": line_total,
                "weight_in_grams": grams if is_weight else None,
            }
        )
    return out


def _norm_code(value: Any) -> str:
    return str(value or "").strip().lstrip("0") or str(value or "").strip()


def _norm_name(value: Any) -> str:
    text = " ".join(str(value or "").strip().split())
    return text.casefold()


def _base_barcode(value: Any) -> str:
    """Strip scale/weight suffix from PLU barcodes (2… + weight digits)."""
    raw = str(value or "").strip()
    if not raw:
        return ""
    digits = "".join(ch for ch in raw if ch.isdigit())
    # EAN-13 scale: 2 + PLU(5) + weight(5) + check → keep PLU prefix.
    if len(digits) >= 12 and digits.startswith("2"):
        return _norm_code(digits[:7])
    return _norm_code(digits or raw)


def _aggregate_key(line: dict[str, Any]) -> str:
    """Grouping key: item_code → base barcode → normalized name."""
    code = _norm_code(line.get("item_code"))
    if code:
        return f"c:{code}"
    bar = _base_barcode(line.get("barcode"))
    if bar:
        return f"b:{bar}"
    name = _norm_name(line.get("name"))
    if name:
        return f"n:{name}"
    return f"x:{id(line)}"


def _as_float(value: Any, default: float = 0.0) -> float:
    try:
        return float(value if value is not None else default)
    except (TypeError, ValueError):
        return default


def _aggregate_compare_lines(
    lines: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Merge split packs of the same product (sum qty / line_total)."""
    buckets: dict[str, dict[str, Any]] = {}
    order_keys: list[str] = []
    for ln in lines:
        if ln.get("is_service"):
            continue
        key = _aggregate_key(ln)
        qty = _as_float(ln.get("qty"))
        total = _as_float(ln.get("line_total"))
        is_weight = ln.get("is_weight") is True
        if key not in buckets:
            order_keys.append(key)
            buckets[key] = {
                "barcode": ln.get("barcode"),
                "item_code": ln.get("item_code"),
                "name": ln.get("name"),
                "qty": qty,
                "unit": ln.get("unit"),
                "pieces": ln.get("pieces") or 1,
                "is_weight": is_weight,
                "unit_price": ln.get("unit_price"),
                "line_total": total,
                "pack_count": 1,
                "_key": key,
            }
            continue
        bucket = buckets[key]
        bucket["qty"] = _as_float(bucket.get("qty")) + qty
        bucket["line_total"] = _as_float(bucket.get("line_total")) + total
        bucket["pack_count"] = int(bucket.get("pack_count") or 1) + 1
        bucket["is_weight"] = bool(bucket.get("is_weight") or is_weight)
        if not bucket.get("name") and ln.get("name"):
            bucket["name"] = ln.get("name")
        if not bucket.get("item_code") and ln.get("item_code"):
            bucket["item_code"] = ln.get("item_code")
        if not bucket.get("barcode") and ln.get("barcode"):
            bucket["barcode"] = ln.get("barcode")
    out: list[dict[str, Any]] = []
    for key in order_keys:
        bucket = buckets[key]
        bucket["qty"] = round(_as_float(bucket.get("qty")), 4)
        bucket["line_total"] = round(_as_float(bucket.get("line_total")), 4)
        # A cancellation stored as a negative reversal line nets its item
        # out; nothing left means it was never sold.
        if bucket["qty"] <= 1e-6:
            continue
        out.append(bucket)
    return out


def _net_unit_price(line: dict[str, Any]) -> float:
    """Charged price per piece / per kg after promotions (line_total / qty)."""
    qty = _as_float(line.get("qty"))
    if abs(qty) <= 1e-9:
        return _as_float(line.get("unit_price"))
    return _as_float(line.get("line_total")) / qty


def _price_matches(ordered: dict[str, Any], billed: dict[str, Any]) -> bool:
    """Net-to-net: app sold (offer) price vs POS net charged price."""
    o = _net_unit_price(ordered)
    b = _net_unit_price(billed)
    weight = ordered.get("is_weight") is True or billed.get("is_weight") is True
    tolerance = max(0.05, abs(b) * 0.005) if weight else 0.05
    return abs(o - b) <= tolerance


def _qty_matches(ordered: dict[str, Any], billed: dict[str, Any]) -> bool:
    o_w = ordered.get("is_weight") is True
    b_w = billed.get("is_weight") is True
    if o_w or b_w:
        o_kg = _as_float(ordered.get("qty"))
        b_kg = _as_float(billed.get("qty"))
        return abs(o_kg - b_kg) <= _WEIGHT_QTY_TOLERANCE_KG
    return abs(_as_float(ordered.get("qty")) - _as_float(billed.get("qty"))) < 1e-6


def _compare_order_to_invoice(
    order_lines: list[dict[str, Any]],
    invoice_lines: list[dict[str, Any]],
) -> tuple[bool, int]:
    """Return (has_mismatch, mismatch_count) after aggregating split packs."""
    summary = _compare_order_to_invoice_summary(order_lines, invoice_lines)
    return summary["status"] == "has_diff", int(summary["mismatch_count"])


def _compare_line_brief(line: dict[str, Any]) -> dict[str, Any]:
    return {
        "name": line.get("name"),
        "barcode": line.get("barcode"),
        "qty": line.get("qty"),
        "unit_price": round(_net_unit_price(line), 3),
        "line_total": line.get("line_total"),
    }


def _compare_order_to_invoice_summary(
    order_lines: list[dict[str, Any]],
    invoice_lines: list[dict[str, Any]],
) -> dict[str, Any]:
    """Structured comparison persisted with the linked invoice."""
    ordered = _aggregate_compare_lines(order_lines)
    billable = _aggregate_compare_lines(invoice_lines)
    used_invoice: set[int] = set()
    mismatches = 0
    missing: list[dict[str, Any]] = []
    extra: list[dict[str, Any]] = []
    qty_diffs: list[dict[str, Any]] = []
    price_diffs: list[dict[str, Any]] = []
    matched = 0

    def find_invoice_match(ol: dict[str, Any]) -> Optional[int]:
        o_key = ol.get("_key") or _aggregate_key(ol)
        for i, il in enumerate(billable):
            if i in used_invoice:
                continue
            if (il.get("_key") or _aggregate_key(il)) == o_key:
                return i
        # Cross-fallback: item_code / barcode / name when keys differ slightly.
        oc = _norm_code(ol.get("item_code"))
        if oc:
            for i, il in enumerate(billable):
                if i in used_invoice:
                    continue
                if _norm_code(il.get("item_code")) == oc:
                    return i
        ob = _base_barcode(ol.get("barcode"))
        if ob:
            for i, il in enumerate(billable):
                if i in used_invoice:
                    continue
                if _base_barcode(il.get("barcode")) == ob:
                    return i
        on = _norm_name(ol.get("name"))
        if on:
            for i, il in enumerate(billable):
                if i in used_invoice:
                    continue
                if _norm_name(il.get("name")) == on:
                    return i
        return None

    for ol in ordered:
        idx = find_invoice_match(ol)
        if idx is None:
            mismatches += 1
            missing.append(_compare_line_brief(ol))
            continue
        used_invoice.add(idx)
        il = billable[idx]
        qty_ok = _qty_matches(ol, il)
        price_ok = _price_matches(ol, il)
        if not qty_ok:
            qty_diffs.append(
                {
                    "name": ol.get("name"),
                    "barcode": ol.get("barcode"),
                    "ordered": ol.get("qty"),
                    "billed": il.get("qty"),
                }
            )
        if not price_ok:
            price_diffs.append(
                {
                    "name": ol.get("name"),
                    "barcode": ol.get("barcode"),
                    "ordered": round(_net_unit_price(ol), 3),
                    "billed": round(_net_unit_price(il), 3),
                }
            )
        if qty_ok and price_ok:
            matched += 1
        else:
            mismatches += 1

    for i, il in enumerate(billable):
        if i not in used_invoice:
            mismatches += 1
            extra.append(_compare_line_brief(il))

    return {
        "status": "has_diff" if mismatches > 0 else "matched",
        "mismatch_count": mismatches,
        "matched_count": matched,
        "missing_items": missing,
        "extra_items": extra,
        "qty_diffs": qty_diffs,
        "price_diffs": price_diffs,
        "order_total": round(sum(_as_float(o.get("line_total")) for o in ordered), 3),
        "invoice_goods_total": round(
            sum(_as_float(b.get("line_total")) for b in billable), 3
        ),
    }


def _invoice_compare_patch(
    order: dict[str, Any],
    retail_invoice: dict[str, Any],
) -> dict[str, Any]:
    """Build orders.* patch for invoice snapshot + mismatch flags."""
    if _FUJITSU_INVOICE_ITEMS_DISABLED:
        return {}
    items = retail_invoice.get("items")
    if items is None:
        items = []
    # Persist without internal flags.
    snapshot = [
        {
            "barcode": ln.get("barcode"),
            "item_code": ln.get("item_code"),
            "name": ln.get("name"),
            "qty": ln.get("qty"),
            "unit": ln.get("unit"),
            "pieces": ln.get("pieces"),
            "is_weight": ln.get("is_weight"),
            "unit_price": ln.get("unit_price"),
            "base_unit_price": ln.get("base_unit_price"),
            "line_discount": ln.get("line_discount"),
            "is_promo": ln.get("is_promo"),
            "line_total": ln.get("line_total"),
        }
        for ln in items
        if not ln.get("is_service")
    ]
    try:
        total = float(retail_invoice.get("totalvalue") or 0)
    except (TypeError, ValueError):
        total = 0.0
    order_lines = _load_order_items_for_compare(str(order["id"]))
    summary = _compare_order_to_invoice_summary(order_lines, items)
    retail_invoice["comparison"] = summary
    has_mm = summary["status"] == "has_diff"
    mm_count = summary["mismatch_count"]
    return {
        "fujitsu_invoice_items": snapshot,
        "fujitsu_invoice_total": round(total, 3),
        "invoice_has_mismatch": has_mm,
        "invoice_mismatch_count": int(mm_count),
    }


def _parse_invoice_code_parts(
    code: str,
) -> Optional[tuple[int, int, int, datetime]]:
    """Parse `89/2/101/051226` → invoiceno, pos_id, branch, invoicedate."""
    parts = _normalize_invoice_code(code).split("/")
    if len(parts) != 4:
        return None
    try:
        invoiceno = int(parts[0])
        pos_id = int(parts[1])
        branch = int(parts[2])
        ddmmyy = parts[3].strip()
        if len(ddmmyy) != 6:
            return None
        day = int(ddmmyy[0:2])
        month = int(ddmmyy[2:4])
        year = 2000 + int(ddmmyy[4:6])
        return invoiceno, pos_id, branch, datetime(year, month, day)
    except (TypeError, ValueError):
        return None


# ==========================================
# «استخراج فاتورة السيستم» — exact finalized cashier receipt (read-only)
# ==========================================
_POS_RECEIPT_SNAPSHOT_DISABLED = False
_RECEIPT_TEXT_CACHE: dict[str, Any] = {"at": 0.0, "header": [], "footer": []}
# order_id -> monotonic time of the last attempt that found no invoice yet.
_RECEIPT_SNAPSHOT_MISSES: dict[str, float] = {}
_RECEIPT_SNAPSHOT_RETRY_SECONDS = 600
RECEIPT_SNAPSHOT_POLL_SECONDS = 20
STORE_NAME_FALLBACK = "سفير ماركت"


def _receipt_header_footer(cursor) -> tuple[list[str], list[str]]:
    """POS header / footer lines (pos_header_footer, Arabic), cached 10 min."""
    if time.monotonic() - float(_RECEIPT_TEXT_CACHE["at"]) < 600:
        return _RECEIPT_TEXT_CACHE["header"], _RECEIPT_TEXT_CACHE["footer"]
    header: list[str] = []
    footer: list[str] = []
    try:
        cursor.execute(
            """
            SELECT line_type, LTRIM(RTRIM(ISNULL(line_text, '')))
            FROM pos_header_footer WITH (NOLOCK)
            WHERE language = 1
            ORDER BY line_type, line_number
            """
        )
        for line_type, text in cursor.fetchall() or []:
            text = str(text or "").strip()
            if not text:
                continue
            (header if int(line_type or 0) == 0 else footer).append(text)
    except Exception as exc:
        log(f"⚠️ pos_header_footer read failed: {exc}")
    _RECEIPT_TEXT_CACHE.update(at=time.monotonic(), header=header, footer=footer)
    return header, footer


def _net_receipt_reversals(lines: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Fold finalized negative (reversal) lines into the earlier sale line.

    A reversal with no matching earlier line stays as-is (a real return).
    """
    out: list[dict[str, Any]] = []
    for ln in lines:
        qty = float(ln.get("qty") or 0)
        if qty < 0:
            target = next(
                (
                    o
                    for o in reversed(out)
                    if o.get("barcode") == ln.get("barcode")
                    and float(o.get("qty") or 0) > 0
                ),
                None,
            )
            if target is not None:
                target["qty"] = round(float(target["qty"]) + qty, 4)
                target["line_total"] = round(
                    float(target.get("line_total") or 0)
                    + float(ln.get("line_total") or 0),
                    4,
                )
                target["line_discount"] = round(
                    float(target.get("line_discount") or 0)
                    + float(ln.get("line_discount") or 0),
                    4,
                )
                target["tax_value"] = round(
                    float(target.get("tax_value") or 0)
                    + float(ln.get("tax_value") or 0),
                    4,
                )
                continue
        out.append(dict(ln))
    return [o for o in out if abs(float(o.get("qty") or 0)) > 1e-6]


def _iso_local(raw: Any) -> Optional[str]:
    if isinstance(raw, datetime):
        return raw.replace(microsecond=0).isoformat()
    return None


def fetch_system_receipt(cursor, invoice_code: str) -> Optional[dict[str, Any]]:
    """Exact finalized cashier receipt for [invoice_code] (SELECT only).

    Returns None when the invoice is not on the POS (yet). Times are Egypt
    local (as printed on the receipt), ISO without offset.
    """
    code = _normalize_invoice_code(invoice_code)
    parsed = _parse_invoice_code_parts(code)
    if not parsed:
        return None
    invoiceno, pos_id, branch, idate = parsed
    cursor.execute(
        f"""
        SELECT TOP 1
            h.branch, h.pos_id, h.invoiceno, h.invoicedate, h.transdate,
            LTRIM(RTRIM(ISNULL(h.transtime, ''))) AS transtime,
            h.end_time, h.cashierno, h.customerno,
            LTRIM(RTRIM(ISNULL(h.a_customername, ''))) AS a_customername,
            ISNULL(h.totalvalue, 0), ISNULL(h.payedvalue, 0),
            ISNULL(h.remainder, 0), ISNULL(h.discounts, 0),
            ISNULL(h.rounding_value, 0),
            LTRIM(RTRIM(ISNULL(h.salesdoc, ''))) AS salesdoc,
            LTRIM(RTRIM(ISNULL(c.a_name, ''))) AS cashier_name,
            LTRIM(RTRIM(ISNULL(b.a_name, ''))) AS branch_name
        FROM sal_invoices h WITH (NOLOCK)
        LEFT JOIN sal_cashier c WITH (NOLOCK) ON c.cashier = h.cashierno
        LEFT JOIN sys_branch b WITH (NOLOCK) ON b.branch = h.branch
        WHERE h.branch = ? AND h.pos_id = ? AND h.invoiceno = ?
          AND CONVERT(date, h.invoicedate) = CONVERT(date, ?)
          AND {_closed_invoice_where("h")}
        ORDER BY h.transdate DESC
        """,
        (branch, pos_id, invoiceno, idate),
    )
    head = cursor.fetchone()
    if not head:
        return None
    inv = {
        "branch": int(head[0] or branch),
        "pos_id": int(head[1] or pos_id),
        "invoiceno": int(head[2] or invoiceno),
        "invoicedate": head[3] or idate,
    }
    raw_lines = _fetch_sal_invoice_items(cursor, inv)
    lines = _net_receipt_reversals(raw_lines)

    cursor.execute(
        """
        SELECT p.tender_type, ISNULL(p.tender_amount, 0), ISNULL(p.paid, 0),
               ISNULL(p.change, 0),
               LTRIM(RTRIM(ISNULL(s.a_name, ''))) AS method_name
        FROM sal_invoice_payments p WITH (NOLOCK)
        LEFT JOIN sys_payment s WITH (NOLOCK) ON s.payment = p.tender_type
        WHERE p.branch = ? AND p.pos_id = ? AND p.invoiceno = ?
          AND p.transtype = ? AND p.doctype = ?
          AND CONVERT(date, p.invoicedate) = CONVERT(date, ?)
        """,
        (
            inv["branch"],
            inv["pos_id"],
            inv["invoiceno"],
            POS_SALES_TRANSTYPE,
            POS_CLOSED_INVOICE_DOCTYPE,
            inv["invoicedate"],
        ),
    )
    payments: list[dict[str, Any]] = []
    tendered = 0.0
    change = 0.0
    for tender_type, amount, paid, chg, method_name in cursor.fetchall() or []:
        ttype = int(tender_type or 0)
        change += float(chg or 0)
        if ttype == 0:
            # «الباقى» row: the change handed back.
            change = max(change, abs(float(amount or 0)))
            continue
        paid_f = float(paid or 0) or float(amount or 0)
        tendered += paid_f
        payments.append(
            {
                "method_code": ttype,
                "method": str(method_name or "").strip() or f"دفع {ttype}",
                "amount": round(float(amount or 0), 3),
                "paid": round(paid_f, 3),
            }
        )

    header_lines, footer_lines = _receipt_header_footer(cursor)

    receipt_lines: list[dict[str, Any]] = []
    subtotal = 0.0
    lines_total = 0.0
    qty_total = 0.0
    vat_total = 0.0
    for idx, ln in enumerate(lines, start=1):
        qty = float(ln.get("qty") or 0)
        base = float(ln.get("base_unit_price") or 0)
        total = float(ln.get("line_total") or 0)
        gross = base * qty
        discount = max(0.0, round(gross - total, 4))
        subtotal += gross
        lines_total += total
        qty_total += qty
        vat_total += float(ln.get("tax_value") or 0)
        receipt_lines.append(
            {
                "seq": idx,
                "barcode": ln.get("barcode"),
                "item_code": ln.get("item_code"),
                "name": ln.get("name"),
                "qty": round(qty, 3),
                "unit": ln.get("unit"),
                "is_weight": bool(ln.get("is_weight")),
                "unit_price": round(base, 3),
                "discount": round(discount, 3),
                "is_promo": bool(ln.get("is_promo")),
                "line_total": round(total, 3),
                "is_service": bool(ln.get("is_service")),
            }
        )

    when = head[6] if isinstance(head[6], datetime) else None
    if when is None and isinstance(head[4], datetime):
        when = head[4]
    invoice_day = head[3] if isinstance(head[3], datetime) else None
    if when is None and invoice_day is not None:
        when = invoice_day
        tt = str(head[5] or "").strip()
        m = re.match(r"^(\d{1,2}):(\d{2})", tt)
        if m:
            when = invoice_day.replace(hour=int(m.group(1)), minute=int(m.group(2)))

    net_total = float(head[10] or 0)
    header_discount = float(head[13] or 0)
    return {
        "ready": True,
        "finalized": True,
        "doctype": POS_CLOSED_INVOICE_DOCTYPE,
        "invoice_code": code,
        "store_name": STORE_NAME_FALLBACK,
        "branch_name": str(head[17] or "").strip() or None,
        "branch": inv["branch"],
        "terminal": inv["pos_id"],
        "receipt_no": inv["invoiceno"],
        "issued_at": _iso_local(when),
        "transtime": str(head[5] or "").strip() or None,
        "cashier_no": int(head[7] or 0) or None,
        "cashier_name": str(head[16] or "").strip() or None,
        "customer_no": int(head[8] or 0) or None,
        "customer_name": str(head[9] or "").strip() or None,
        "salesdoc": str(head[15] or "").strip() or None,
        "header_lines": header_lines,
        "footer_lines": footer_lines,
        "lines": receipt_lines,
        "totals": {
            "line_count": len(receipt_lines),
            "qty_total": round(qty_total, 3),
            "subtotal": round(subtotal, 3),
            "line_discounts": round(max(0.0, subtotal - lines_total), 3),
            "invoice_discount": round(header_discount, 3),
            "vat": round(vat_total, 3) if vat_total > 0.0005 else None,
            "rounding": round(float(head[14] or 0), 3),
            "net_total": round(net_total, 3),
            "paid": round(float(head[11] or 0), 3),
            "remainder": round(float(head[12] or 0), 3),
        },
        "payments": payments,
        "tendered": round(tendered, 3),
        "change": round(change, 3),
        "fetched_at": utc_now_iso(),
    }


def backfill_pos_receipt_snapshots(cursor, *, limit: int = 10) -> int:
    """Cache the finalized receipt once in orders.pos_receipt_snapshot.

    Only orders from the last 3 days that have an invoice code and no
    snapshot are considered; an invoice not found on the POS is retried at
    most every 10 minutes, and a stored snapshot is never re-read.
    """
    global _POS_RECEIPT_SNAPSHOT_DISABLED
    if _POS_RECEIPT_SNAPSHOT_DISABLED:
        return 0
    cutoff = datetime.now(timezone.utc) - timedelta(days=3)
    try:
        res = (
            supabase.table("orders")
            .select("id, fujitsu_invoice_code")
            .not_.is_("fujitsu_invoice_code", "null")
            .is_("pos_receipt_snapshot", "null")
            .gte("created_at", cutoff.isoformat())
            .order("created_at", desc=True)
            .limit(limit * 3)
            .execute()
        )
    except Exception as exc:
        if "pos_receipt_snapshot" in str(exc).lower():
            _POS_RECEIPT_SNAPSHOT_DISABLED = True
            log(
                "⚠️ orders.pos_receipt_snapshot missing — apply migration "
                "20261220230000_orders_pos_receipt_snapshot.sql"
            )
        else:
            log(f"⚠️ receipt snapshot poll failed: {exc}")
        return 0

    now = time.monotonic()
    stored = 0
    tried = 0
    for order in res.data or []:
        if tried >= limit:
            break
        oid = str(order.get("id") or "")
        last_miss = _RECEIPT_SNAPSHOT_MISSES.get(oid)
        if last_miss is not None and now - last_miss < _RECEIPT_SNAPSHOT_RETRY_SECONDS:
            continue
        tried += 1
        try:
            receipt = fetch_system_receipt(
                cursor, str(order.get("fujitsu_invoice_code") or "")
            )
        except Exception as exc:
            log(f"⚠️ receipt snapshot read failed for {oid}: {exc}")
            _RECEIPT_SNAPSHOT_MISSES[oid] = now
            continue
        if receipt is None:
            _RECEIPT_SNAPSHOT_MISSES[oid] = now
            continue
        try:
            _orders_bridge_update(oid, {"pos_receipt_snapshot": receipt})
            _RECEIPT_SNAPSHOT_MISSES.pop(oid, None)
            stored += 1
        except Exception as exc:
            if "pos_receipt_snapshot" in str(exc).lower():
                _POS_RECEIPT_SNAPSHOT_DISABLED = True
                return stored
            log(f"⚠️ receipt snapshot update failed for {oid}: {exc}")
            _RECEIPT_SNAPSHOT_MISSES[oid] = now
    return stored


def backfill_fujitsu_invoice_snapshots(
    cursor,
    *,
    limit: int = 40,
    refresh_days: Optional[int] = None,
) -> int:
    """Fill fujitsu_invoice_items for orders that already have an invoice code.

    With [refresh_days], recompute existing snapshots for orders created in
    the last N days too (e.g. after the voided-line / net-price fix).
    """
    global _FUJITSU_INVOICE_ITEMS_DISABLED
    if _FUJITSU_INVOICE_ITEMS_DISABLED:
        return 0
    try:
        query = (
            supabase.table("orders")
            .select(
                "id, fujitsu_invoice_code, total_amount, "
                "fujitsu_invoice_items, invoice_has_mismatch"
            )
            .not_.is_("fujitsu_invoice_code", "null")
        )
        if refresh_days is not None:
            cutoff = datetime.now(timezone.utc) - timedelta(
                days=max(1, refresh_days)
            )
            query = query.gte("created_at", cutoff.isoformat())
        else:
            query = query.is_("fujitsu_invoice_items", "null")
        res = (
            query.order("prep_completed_at", desc=True)
            .limit(limit)
            .execute()
        )
    except Exception as exc:
        msg = str(exc).lower()
        if "fujitsu_invoice_items" in msg:
            _FUJITSU_INVOICE_ITEMS_DISABLED = True
            log(
                "⚠️ orders.fujitsu_invoice_items missing — apply migration "
                "20261205180000_orders_fujitsu_invoice_compare.sql"
            )
        else:
            log(f"⚠️ invoice snapshot backfill poll failed: {exc}")
        return 0

    updated = 0
    for order in res.data or []:
        code = _normalize_invoice_code(order.get("fujitsu_invoice_code"))
        try:
            inv = _fetch_closed_invoice_by_code(cursor, code)
            if inv is None:
                # Not a closed invoice: the linker repairs or clears it.
                continue
            inv["items"] = _fetch_sal_invoice_items(cursor, inv)
        except Exception as exc:
            log(f"⚠️ backfill items failed for {code}: {exc}")
            continue
        if not inv["items"]:
            continue
        patch = _invoice_compare_patch(order, inv)
        if not patch:
            continue
        try:
            _orders_bridge_update(str(order["id"]), patch)
            updated += 1
        except Exception as exc:
            msg = str(exc).lower()
            if "fujitsu_invoice_items" in msg or "invoice_has_mismatch" in msg:
                _FUJITSU_INVOICE_ITEMS_DISABLED = True
                log(
                    "⚠️ invoice compare columns missing — apply migration "
                    "20261205180000_orders_fujitsu_invoice_compare.sql"
                )
                return updated
            log(f"⚠️ invoice snapshot update failed for {order.get('id')}: {exc}")
    if updated:
        log(f"🧾 backfilled Fujitsu invoice snapshots on {updated} order(s)")
    return updated


# ---------------------------------------------------------------------------
# Permanent invoice linking across every order status
# ---------------------------------------------------------------------------
INVOICE_LINK_POLL_SECONDS = 15
INVOICE_LINK_LOOKBACK_DAYS = 7
INVOICE_LINK_MAX_GAP_HOURS = 12
INVOICE_REQUEST_POLL_SECONDS = 2
_INVOICE_LINK_STATUSES = (
    "preparing",
    "processing",
    "ready_for_delivery",
    "readyForDelivery",
    "out_for_delivery",
    "outForDelivery",
    "delivered",
    "completed",
)
_INVOICE_LINK_COLS = (
    "id, status, created_at, prep_started_at, prep_completed_at, "
    "total_amount, fujitsu_order_id, fujitsu_customer_no, "
    "fujitsu_invoice_code, fujitsu_invoice_total, order_source"
)
_INVOICE_LINK_VERIFIED: set[str] = set()
_INVOICE_LINK_MISSES: dict[str, float] = {}
_INVOICE_TABLE_DISABLED_UNTIL = 0.0
_INVOICE_REQUESTS_DISABLED_UNTIL = 0.0


def _cleared_invoice_patch() -> dict[str, Any]:
    return {
        "fujitsu_invoice_code": None,
        "fujitsu_invoice_items": None,
        "fujitsu_invoice_total": None,
        "invoice_has_mismatch": False,
        "invoice_mismatch_count": 0,
        "pos_receipt_snapshot": None,
    }


def _clear_order_invoice(order_id: str) -> None:
    """Detach an invoice that proved to be open, voided or someone else's."""
    _orders_bridge_update(order_id, _cleared_invoice_patch())
    if _invoice_table_available():
        try:
            supabase.table("order_fujitsu_invoices").update(
                {"match_status": "unlinked", "updated_at": utc_now_iso()}
            ).eq("order_id", order_id).execute()
        except Exception as exc:
            _note_invoice_table_error(exc)


def _release_invoice_code_from_others(code: str, order_id: str) -> None:
    try:
        res = (
            supabase.table("orders")
            .select("id")
            .eq("fujitsu_invoice_code", code)
            .neq("id", order_id)
            .execute()
        )
        for row in res.data or []:
            _clear_order_invoice(str(row["id"]))
            _INVOICE_LINK_VERIFIED.discard(str(row["id"]))
    except Exception as exc:
        log(f"⚠️ could not release invoice {code}: {exc}")


def _invoice_table_available() -> bool:
    return time.monotonic() >= _INVOICE_TABLE_DISABLED_UNTIL


def _note_invoice_table_error(exc: Exception) -> None:
    global _INVOICE_TABLE_DISABLED_UNTIL
    msg = str(exc).lower()
    if "order_fujitsu_invoices" in msg and (
        "does not exist" in msg or "schema cache" in msg or "pgrst205" in msg
    ):
        # Migration not applied yet; re-check in 5 minutes.
        _INVOICE_TABLE_DISABLED_UNTIL = time.monotonic() + 300
        return
    log(f"⚠️ order_fujitsu_invoices write failed: {exc}")


def _invoice_day_window(order: dict[str, Any]) -> tuple[datetime, datetime]:
    created = _parse_iso_dt(order.get("created_at")) or datetime.now(timezone.utc)
    local = created.astimezone(EGYPT_TZ)
    day = datetime(local.year, local.month, local.day)
    return day, day + timedelta(days=2)


def _order_customer_code(cursor, order: dict[str, Any]) -> int:
    code = normalize_customer_code(order.get("fujitsu_customer_no"))
    if code:
        return code
    fj = _normalize_salesdoc(order.get("fujitsu_order_id"))
    if fj.isdigit():
        snap = _fetch_fujitsu_order_snapshots(cursor, [int(fj)]).get(int(fj)) or {}
        return normalize_customer_code(snap.get("customer_no"))
    return 0


def _invoice_belongs_to_order(order: dict[str, Any], inv: dict[str, Any]) -> bool:
    """Sanity check for an already-linked invoice."""
    if not _is_closed_retail_invoice(inv):
        return False
    salesdoc = _normalize_salesdoc(inv.get("salesdoc"))
    own = _normalize_salesdoc(order.get("fujitsu_order_id"))
    if _salesdoc_is_order_ref(salesdoc):
        return salesdoc == own
    cust = normalize_customer_code(order.get("fujitsu_customer_no"))
    if cust and inv.get("customerno") and inv["customerno"] != cust:
        return False
    inv_ts = _invoice_trans_utc(inv)
    created = _parse_iso_dt(order.get("created_at"))
    if inv_ts is None:
        return False
    if created is not None and inv_ts <= created:
        return False
    return True


def _claimed_codes_among(codes: list[str], order_id: str) -> set[str]:
    if not codes:
        return set()
    res = (
        supabase.table("orders")
        .select("id, fujitsu_invoice_code")
        .in_("fujitsu_invoice_code", codes[:200])
        .neq("id", order_id)
        .execute()
    )
    return {
        _normalize_invoice_code(r.get("fujitsu_invoice_code"))
        for r in res.data or []
    }


def _next_customer_order_start(
    order: dict[str, Any], customer: int
) -> Optional[datetime]:
    """Start of the same customer's next order: later receipts are theirs."""
    created = _parse_iso_dt(order.get("created_at"))
    if created is None or not customer:
        return None
    res = (
        supabase.table("orders")
        .select("id, created_at, prep_started_at, status")
        .eq("fujitsu_customer_no", customer)
        .gt("created_at", created.isoformat())
        .lt("created_at", (created + timedelta(days=1)).isoformat())
        .order("created_at")
        .limit(10)
        .execute()
    )
    for row in res.data or []:
        if str(row.get("status") or "").lower() in ("cancelled", "canceled"):
            continue
        start = _parse_iso_dt(row.get("prep_started_at"))
        if start is not None:
            return start
    return None


def find_closed_invoice_for_order(
    cursor, order: dict[str, Any]
) -> Optional[tuple[dict[str, Any], str]]:
    """(invoice, match_method) for [order], closed invoices only."""
    day_from, day_to = _invoice_day_window(order)
    own = _normalize_salesdoc(order.get("fujitsu_order_id"))
    order_id = str(order.get("id") or "")
    created = _parse_iso_dt(order.get("created_at"))

    if _salesdoc_is_order_ref(own):
        direct = _fetch_retail_invoices_by_salesdoc(
            cursor, [own], day_from=day_from - timedelta(days=1), day_to=day_to
        ).get(own, [])
        for inv in direct:
            inv_ts = _invoice_trans_utc(inv)
            if inv_ts is None:
                continue
            if created is not None and inv_ts <= created:
                continue
            return inv, "salesdoc"

    customer = _order_customer_code(cursor, order)
    if not customer:
        return None
    invoices = _fetch_retail_delivery_invoices(
        cursor, [customer], day_from=day_from, day_to=day_to
    ).get(customer, [])
    invoices = [i for i in invoices if not _salesdoc_is_order_ref(i.get("salesdoc"))]
    if not invoices:
        return None
    claimed = _claimed_codes_among(
        [_format_retail_invoice_code(i) for i in invoices], order_id
    )
    anchor = _parse_iso_dt(order.get("prep_started_at")) or created
    next_start = _next_customer_order_start(order, customer)
    expected = _order_total_for_match(order, None)
    scored: list[tuple[tuple[int, float], dict[str, Any]]] = []
    for inv in invoices:
        inv_ts = _invoice_eligible_for_order(
            order,
            inv,
            used_keys=set(),
            claimed_codes=claimed,
            require_fresh=False,
        )
        if inv_ts is None:
            continue
        gap = (inv_ts - anchor).total_seconds() if anchor else 0.0
        if gap > INVOICE_LINK_MAX_GAP_HOURS * 3600:
            continue
        if next_start is not None and inv_ts >= next_start:
            continue
        delta = abs(float(inv.get("totalvalue") or 0) - expected)
        exact = 0 if expected > 0 and delta <= INVOICE_TOTAL_EXACT_TOLERANCE else 1
        scored.append(((exact, gap), inv))
    if not scored:
        return None
    scored.sort(key=lambda x: x[0])
    return scored[0][1], "customer"


def persist_order_invoice(
    cursor,
    order: dict[str, Any],
    inv: dict[str, Any],
    *,
    match_method: str,
) -> Optional[dict[str, Any]]:
    """Store the closed invoice snapshot + comparison. Never touches status."""
    if not _is_closed_retail_invoice(inv):
        return None
    order_id = str(order["id"])
    code = _normalize_invoice_code(_format_retail_invoice_code(inv))
    if "items" not in inv or not inv.get("items"):
        inv["items"] = _fetch_sal_invoice_items(cursor, inv)
    if not inv["items"]:
        return None
    receipt = fetch_system_receipt(cursor, code)
    if receipt is None:
        return None
    patch = _invoice_compare_patch(order, inv)
    if not patch:
        return None
    comparison = inv.get("comparison") or {}
    receipt["comparison"] = comparison
    receipt["match_status"] = comparison.get("status")
    if _normalize_invoice_code(order.get("fujitsu_invoice_code")) != code:
        _release_invoice_code_from_others(code, order_id)
        patch["fujitsu_invoice_code"] = code
    patch["pos_receipt_snapshot"] = receipt
    _orders_bridge_update(order_id, patch)
    _claim_invoice_code(code)

    closed = _invoice_trans_utc(inv)
    record = {
        "order_id": order_id,
        "invoice_code": code,
        "closed_at": closed.isoformat() if closed else None,
        "customer_no": inv.get("customerno") or None,
        "salesdoc": inv.get("salesdoc") or None,
        "total": patch["fujitsu_invoice_total"],
        "paid": round(float(inv.get("payedvalue") or 0), 3),
        "totals": receipt.get("totals") or {},
        "payments": receipt.get("payments") or [],
        "items": patch["fujitsu_invoice_items"],
        "receipt": receipt,
        "match_status": comparison.get("status") or "has_diff",
        "mismatch_count": patch["invoice_mismatch_count"],
        "comparison": comparison,
        "match_method": match_method,
        "updated_at": utc_now_iso(),
    }
    if _invoice_table_available():
        try:
            supabase.table("order_fujitsu_invoices").upsert(
                record, on_conflict="order_id"
            ).execute()
        except Exception as exc:
            _note_invoice_table_error(exc)
    _INVOICE_LINK_VERIFIED.add(order_id)
    return {"patch": patch, "record": record}


def link_order_invoice(cursor, order: dict[str, Any]) -> dict[str, Any]:
    """Verify or (re)link one order's closed invoice."""
    order_id = str(order["id"])
    code = _normalize_invoice_code(order.get("fujitsu_invoice_code"))
    own = _normalize_salesdoc(order.get("fujitsu_order_id"))
    if code:
        current = _fetch_closed_invoice_by_code(cursor, code)
        if current is not None and _invoice_belongs_to_order(order, current):
            method = (
                "salesdoc"
                if own and _normalize_salesdoc(current.get("salesdoc")) == own
                else "customer"
            )
            if method == "customer":
                better = find_closed_invoice_for_order(cursor, order)
                if better is not None and better[1] == "salesdoc":
                    current, method = better
            saved = persist_order_invoice(cursor, order, current, match_method=method)
            if saved:
                return {"linked": True, **saved}
            return {"linked": False, "reason": "invoice_lines_missing"}
        _clear_order_invoice(order_id)
        _claimed_invoice_codes.discard(code)
        order = {**order, "fujitsu_invoice_code": None}
        log(f"🧹 detached non-final / foreign invoice {code} from {order_id}")

    found = find_closed_invoice_for_order(cursor, order)
    if found is None:
        return {"linked": False, "reason": "no_closed_invoice"}
    inv, method = found
    saved = persist_order_invoice(cursor, order, inv, match_method=method)
    if not saved:
        return {"linked": False, "reason": "invoice_lines_missing"}
    log(
        f"🧾 linked closed invoice {_format_retail_invoice_code(inv)} "
        f"→ #{own or order_id} ({method})"
    )
    return {"linked": True, **saved}


def _fetch_invoice_link_order(order_id: str) -> Optional[dict[str, Any]]:
    res = (
        supabase.table("orders")
        .select(_INVOICE_LINK_COLS)
        .eq("id", order_id)
        .limit(1)
        .execute()
    )
    return (res.data or [None])[0]


def _invoice_already_persisted(cursor, order: dict[str, Any], code: str) -> bool:
    """True when [code] is closed, owned and already stored in full."""
    inv = _fetch_closed_invoice_by_code(cursor, code)
    if inv is None or not _invoice_belongs_to_order(order, inv):
        return False
    oid = str(order["id"])
    if _invoice_table_available():
        try:
            res = (
                supabase.table("order_fujitsu_invoices")
                .select("invoice_code, match_status")
                .eq("order_id", oid)
                .limit(1)
                .execute()
            )
            row = (res.data or [None])[0]
            return bool(
                row
                and row.get("invoice_code") == code
                and row.get("match_status") in ("matched", "has_diff")
            )
        except Exception as exc:
            _note_invoice_table_error(exc)
    res = (
        supabase.table("orders")
        .select("finalized:pos_receipt_snapshot->>finalized, "
                "code:pos_receipt_snapshot->>invoice_code, "
                "status:pos_receipt_snapshot->>match_status")
        .eq("id", oid)
        .limit(1)
        .execute()
    )
    row = (res.data or [{}])[0]
    return (
        row.get("finalized") == "true"
        and row.get("code") == code
        and bool(row.get("status"))
    )


def sync_order_invoice_links(cursor, *, limit: int = 12) -> int:
    """Link / verify invoices for recent orders in every relevant status."""
    cutoff = datetime.now(timezone.utc) - timedelta(days=INVOICE_LINK_LOOKBACK_DAYS)
    rows: list[dict[str, Any]] = []
    page = 500
    start = 0
    while start < 3000:
        res = (
            supabase.table("orders")
            .select(_INVOICE_LINK_COLS)
            .in_("status", list(_INVOICE_LINK_STATUSES))
            .gte("created_at", cutoff.isoformat())
            .order("created_at", desc=True)
            .range(start, start + page - 1)
            .execute()
        )
        batch = res.data or []
        rows.extend(batch)
        if len(batch) < page:
            break
        start += page

    now = time.monotonic()
    done = 0
    # Unlinked orders first so fresh receipts show up immediately.
    rows.sort(key=lambda r: 1 if r.get("fujitsu_invoice_code") else 0)
    for order in rows:
        if done >= limit:
            break
        oid = str(order.get("id") or "")
        if not oid or oid in _INVOICE_LINK_VERIFIED:
            continue
        if str(order.get("order_source") or "").lower() == "external":
            continue
        fj = str(order.get("fujitsu_order_id") or "").strip()
        if fj.upper() == "SKIPPED":
            continue
        status = str(order.get("status") or "").lower()
        if (
            status in ("preparing", "processing")
            and not order.get("prep_completed_at")
            and not order.get("fujitsu_invoice_code")
        ):
            # The cashier auto-complete owns still-open preparation.
            continue
        retry_at = _INVOICE_LINK_MISSES.get(oid)
        if retry_at is not None and now < retry_at:
            continue
        done += 1
        try:
            code = _normalize_invoice_code(order.get("fujitsu_invoice_code"))
            if code and _invoice_already_persisted(cursor, order, code):
                _INVOICE_LINK_VERIFIED.add(oid)
                continue
            result = link_order_invoice(cursor, order)
        except Exception as exc:
            log(f"⚠️ invoice link failed for {oid}: {exc}")
            _INVOICE_LINK_MISSES[oid] = now + 120
            continue
        if result.get("linked"):
            _INVOICE_LINK_MISSES.pop(oid, None)
        else:
            created = _parse_iso_dt(order.get("created_at"))
            fresh = created is not None and (
                datetime.now(timezone.utc) - created
            ) < timedelta(hours=6)
            _INVOICE_LINK_MISSES[oid] = now + (30 if fresh else 1800)
    return done


def process_invoice_link_requests(cursor_runner: Any) -> int:
    """Serve on-demand «سحب الفاتورة» requests queued through Supabase."""
    global _INVOICE_REQUESTS_DISABLED_UNTIL
    if time.monotonic() < _INVOICE_REQUESTS_DISABLED_UNTIL:
        return 0
    try:
        res = (
            supabase.table("order_fujitsu_invoice_requests")
            .select("order_id, requested_at")
            .eq("status", "pending")
            .order("requested_at")
            .limit(5)
            .execute()
        )
    except Exception as exc:
        msg = str(exc).lower()
        if "order_fujitsu_invoice_requests" in msg:
            _INVOICE_REQUESTS_DISABLED_UNTIL = time.monotonic() + 300
        else:
            log(f"⚠️ invoice request poll failed: {exc}")
        return 0
    handled = 0
    for req in res.data or []:
        oid = str(req.get("order_id") or "")
        status, detail = "error", None
        try:
            order = _fetch_invoice_link_order(oid)
            if order is None:
                detail = "order_not_found"
            else:
                result = cursor_runner(lambda cur, o=order: link_order_invoice(cur, o))
                if result.get("linked"):
                    status = "linked"
                    detail = result["record"]["invoice_code"]
                else:
                    status = "not_found"
                    detail = result.get("reason")
        except Exception as exc:
            detail = str(exc)[:300]
        try:
            supabase.table("order_fujitsu_invoice_requests").update(
                {"status": status, "detail": detail, "handled_at": utc_now_iso()}
            ).eq("order_id", oid).execute()
        except Exception as exc:
            log(f"⚠️ invoice request update failed for {oid}: {exc}")
        handled += 1
    return handled


def apply_cashier_auto_complete(
    order: dict[str, Any],
    snap: dict[str, Any],
    *,
    mapped_status: str,
    retail_invoice: Optional[dict[str, Any]] = None,
) -> bool:
    """Stamp prep KPI + ready status for a cashier-finished Fujitsu order.

    Completion may come from hd_orders StatusCode≥4 *or* a matched
    retail.dbo.sal_invoices delivery row (typical on this store).

    Returns True when Supabase was updated.
    """
    if order.get("prep_completed_at"):
        return False
    if retail_invoice is not None and not _is_closed_retail_invoice(retail_invoice):
        retail_invoice = None
    if retail_invoice is None and not _fujitsu_hd_cashier_completed(snap):
        return False

    completed_at = None
    if retail_invoice is not None:
        completed_at = _sql_egypt_to_utc(retail_invoice.get("transdate"))
    if completed_at is None:
        completed_at = _sql_egypt_to_utc(
            snap.get("picking_end_time")
        ) or _sql_egypt_to_utc(snap.get("invoice_date"))
    kpi = _build_prep_kpi_patch(
        order,
        completed_at=completed_at,
        item_count_hint=int(snap.get("order_line_count") or 0),
    )
    patch: dict[str, Any] = {
        **kpi,
        "status": mapped_status
        if mapped_status
        in ("ready_for_delivery", "out_for_delivery", "delivered")
        else "ready_for_delivery",
    }

    invoice_code = ""
    if retail_invoice is not None:
        invoice_code = _normalize_invoice_code(
            _format_retail_invoice_code(retail_invoice)
        )
        if invoice_code and not _FUJITSU_INVOICE_CODE_DISABLED:
            patch["fujitsu_invoice_code"] = invoice_code
            # If a stale order wrongly claimed this code, free it first so
            # the unique index / salesdoc reassignment can succeed.
            _release_invoice_code_from_others(invoice_code, str(order["id"]))
        # Snapshot cashier lines for admin audit («مقارنة الطلب بالسيستم»).
        if not _FUJITSU_INVOICE_ITEMS_DISABLED and retail_invoice.get("items"):
            patch.update(_invoice_compare_patch(order, retail_invoice))

    status_code = int(snap.get("status_code") or 0)
    # When only sal_invoices proves completion, keep watermark at least
    # STATUS_PREP_DONE so App→Fujitsu won't fight the ready status.
    watermark_code = (
        status_code
        if _fujitsu_hd_cashier_completed(snap)
        else max(status_code, STATUS_PREP_DONE)
    )
    try:
        prev_code = (
            int(order["fujitsu_status_code"])
            if order.get("fujitsu_status_code") is not None
            else None
        )
    except (TypeError, ValueError):
        prev_code = None
    if prev_code != watermark_code:
        patch["fujitsu_status_code"] = watermark_code
        patch["fujitsu_status_synced_at"] = utc_now_iso()

    try:
        _orders_bridge_update(str(order["id"]), patch)
    except Exception as exc:
        # Migration may not be applied yet — drop unknown columns and retry.
        msg = str(exc).lower()
        drop_keys: list[str] = []
        if "fujitsu_invoice_code" in msg:
            drop_keys.append("fujitsu_invoice_code")
            globals()["_FUJITSU_INVOICE_CODE_DISABLED"] = True
        if "fujitsu_invoice_items" in msg or "invoice_has_mismatch" in msg:
            drop_keys.extend(
                (
                    "fujitsu_invoice_items",
                    "fujitsu_invoice_total",
                    "invoice_has_mismatch",
                    "invoice_mismatch_count",
                )
            )
            globals()["_FUJITSU_INVOICE_ITEMS_DISABLED"] = True
        if "prep_score" in msg or "prep_duration" in msg or "prep_item" in msg:
            drop_keys.extend(
                ("prep_score_pct", "prep_duration_seconds", "prep_item_count")
            )
        if drop_keys:
            slim = {k: v for k, v in patch.items() if k not in drop_keys}
            try:
                _orders_bridge_update(str(order["id"]), slim)
            except Exception as exc2:
                log(
                    f"⚠️ cashier auto-complete failed for "
                    f"{order.get('fujitsu_order_id')}: {exc2}"
                )
                return False
        else:
            log(
                f"⚠️ cashier auto-complete failed for "
                f"{order.get('fujitsu_order_id')}: {exc}"
            )
            return False

    if invoice_code:
        _claim_invoice_code(invoice_code)
        # The linker stores the receipt + structured comparison next pass.
        _INVOICE_LINK_VERIFIED.discard(str(order["id"]))

    fj = str(order.get("fujitsu_order_id") or "").strip()
    preparer = str(
        order.get("preparer_name")
        or snap.get("picker_name")
        or "—"
    ).strip() or "—"
    duration = int(kpi.get("prep_duration_seconds") or 0)
    score = kpi.get("prep_score_pct")
    score_txt = (
        f"{float(score):g}%"
        if isinstance(score, (int, float))
        else f"{score}%"
    )
    invoice_bit = f" | فاتورة: {invoice_code}" if invoice_code else ""
    mm = int(patch.get("invoice_mismatch_count") or 0)
    mm_bit = f" | فرق أصناف: {mm}" if mm else ""
    log(
        f"✅ [Cashier Auto-Complete] Order #{fj}{invoice_bit}{mm_bit} | "
        f"محضر: {preparer} | المدة: {_format_prep_minutes(duration)} | "
        f"التقييم: {score_txt}"
    )
    return True


def sync_fujitsu_status_to_supabase() -> None:
    """Pull StatusCode / Picker / Pilot from hd_orders into Supabase orders.

    Anti-loop: skips states we just pushed App→Fujitsu (in-memory bridge
    watermark) and only writes when status / preparer / driver genuinely differ.
    Cashier StatusCode>=4 also stamps prep KPI via apply_cashier_auto_complete.
    """
    global _REVERSE_STATUS_SYNC_DISABLED
    if _REVERSE_STATUS_SYNC_DISABLED:
        return
    try:
        res = (
            supabase.table("orders")
            .select(
                "id, status, preparer_name, driver_name, prep_completed_at, "
                "prep_started_at, prep_score_pct, created_at, "
                "fujitsu_order_id, fujitsu_status_code, fujitsu_invoice_code"
            )
            .not_.is_("fujitsu_order_id", "null")
            .neq("fujitsu_order_id", "SKIPPED")
            .order("created_at", desc=True)
            .limit(80)
            .execute()
        )
    except Exception as exc:
        msg = str(exc)
        if "fujitsu_status_code" in msg:
            _REVERSE_STATUS_SYNC_DISABLED = True
            log(
                "⚠️ reverse status sync disabled until migration "
                "20261125230000_trusty_qr_parity.sql is applied"
            )
            return
        if "fujitsu_invoice_code" in msg:
            globals()["_FUJITSU_INVOICE_CODE_DISABLED"] = True
            try:
                res = (
                    supabase.table("orders")
                    .select(
                        "id, status, preparer_name, driver_name, "
                        "prep_completed_at, prep_started_at, prep_score_pct, "
                        "created_at, fujitsu_order_id, fujitsu_status_code"
                    )
                    .not_.is_("fujitsu_order_id", "null")
                    .neq("fujitsu_order_id", "SKIPPED")
                    .order("created_at", desc=True)
                    .limit(80)
                    .execute()
                )
            except Exception as exc2:
                log(f"⚠️ reverse status sync query failed: {exc2}")
                return
        elif "prep_started_at" in msg or "prep_score" in msg:
            # Older schema — retry without KPI columns.
            try:
                res = (
                    supabase.table("orders")
                    .select(
                        "id, status, preparer_name, driver_name, "
                        "prep_completed_at, created_at, "
                        "fujitsu_order_id, fujitsu_status_code"
                    )
                    .not_.is_("fujitsu_order_id", "null")
                    .neq("fujitsu_order_id", "SKIPPED")
                    .order("created_at", desc=True)
                    .limit(80)
                    .execute()
                )
            except Exception as exc2:
                log(f"⚠️ reverse status sync query failed: {exc2}")
                return
        else:
            log(f"⚠️ reverse status sync query failed: {exc}")
            return

    rows = res.data or []
    if not rows:
        return

    by_fj: dict[str, dict[str, Any]] = {}
    fj_ints: list[int] = []
    for order in rows:
        fj = str(order.get("fujitsu_order_id") or "").strip()
        if not fj or fj.upper() == "SKIPPED":
            continue
        try:
            fj_ints.append(int(fj))
        except (TypeError, ValueError):
            continue
        by_fj[fj] = order

    if not fj_ints:
        return

    conn = connect_sql()
    cursor = conn.cursor()
    try:
        snapshots = _fetch_fujitsu_order_snapshots(cursor, fj_ints)
    finally:
        cursor.close()
        conn.close()

    for fj_str, order in by_fj.items():
        try:
            fj_id = int(fj_str)
        except (TypeError, ValueError):
            continue
        snap = snapshots.get(fj_id)
        if not snap:
            continue

        status_code = int(snap["status_code"] or 0)
        picker_no = int(snap["picker_no"] or 0)
        pilot_no = int(snap["pilot_no"] or 0)
        mapped = STATUS_REVERSE_MAP.get(status_code)
        if mapped is None:
            continue

        # Skip echo of a state we just pushed App → Fujitsu.
        if _was_just_bridged(fj_str, status_code, picker_no, pilot_no):
            continue

        current_status = str(order.get("status") or "").strip().lower()
        if current_status in ("canceled",):
            current_status = "cancelled"

        # Cashier auto-complete already stamped ready — never let stuck
        # hd_orders StatusCode=3 pull the order back to preparing.
        cashier_locked = bool(
            order.get("prep_completed_at")
            or order.get("fujitsu_invoice_code")
        )
        if cashier_locked and current_status in (
            "ready_for_delivery",
            "out_for_delivery",
            "delivered",
        ):
            mapped_for_status = (
                current_status
                if not _status_is_forward_or_same(current_status, mapped)
                else mapped
            )
        else:
            mapped_for_status = mapped

        # Cashier rung up / prep finished on Fujitsu → auto-complete + KPI.
        if (
            current_status in ("pending", "preparing", "processing")
            and not order.get("prep_completed_at")
            and _fujitsu_cashier_completed(snap)
        ):
            if apply_cashier_auto_complete(
                order, snap, mapped_status=mapped or "ready_for_delivery"
            ):
                _remember_bridged_state(
                    fj_str,
                    max(status_code, STATUS_PREP_DONE),
                    picker_no,
                    pilot_no,
                )
                continue

        preparer = _resolve_preparer_from_fujitsu(
            picker_no, str(snap.get("picker_name") or "")
        )
        driver = _resolve_driver_from_fujitsu(
            pilot_no, str(snap.get("pilot_name") or "")
        )

        current_preparer = str(order.get("preparer_name") or "").strip()
        current_driver = str(order.get("driver_name") or "").strip()

        patch: dict[str, Any] = {}
        # Forward-only status: pending → preparing → ready → out → delivered
        # (cancelled always allowed). Never downgrade ready→preparing.
        if mapped_for_status != current_status and _status_is_forward_or_same(
            current_status, mapped_for_status
        ):
            patch["status"] = mapped_for_status
        elif (
            cashier_locked
            and current_status == "preparing"
            and order.get("prep_completed_at")
        ):
            # Repair: prep done but reverse sync previously downgraded status.
            # Ignore bogus completions stamped from an older reused invoice
            # (prep_completed_at must be after order.created_at).
            done_at = _parse_iso_dt(order.get("prep_completed_at"))
            created_at = _parse_iso_dt(order.get("created_at"))
            if (
                done_at is not None
                and created_at is not None
                and done_at.timestamp() > created_at.timestamp()
            ):
                patch["status"] = "ready_for_delivery"
            else:
                # Clear false KPI so the order can complete on a real invoice.
                patch.update(
                    {
                        "prep_completed_at": None,
                        "prep_duration_seconds": None,
                        "prep_score_pct": None,
                        "prep_item_count": None,
                    }
                )
                if order.get("fujitsu_invoice_code"):
                    patch["fujitsu_invoice_code"] = None

        # Preparer: update when Fujitsu has a real assignment that differs.
        # Never resurrect staff onto a cancelled App order (admin cancel
        # clears preparer_name to free the preparer).
        if (
            current_status != "cancelled"
            and preparer
            and not _names_match(preparer, current_preparer)
        ):
            # Don't wipe a real app preparer with empty Fujitsu at pending.
            patch["preparer_name"] = preparer

        if (
            current_status != "cancelled"
            and driver
            and not _names_match(driver, current_driver)
        ):
            patch["driver_name"] = driver

        # Prep KPI only when Fujitsu confirms cashier completion
        # (StatusCode ≥ 4 / invoice fields) — never on app-only status.
        if (
            mapped
            in (
                "ready_for_delivery",
                "out_for_delivery",
                "delivered",
            )
            and not order.get("prep_completed_at")
            and _fujitsu_cashier_completed(snap)
        ):
            patch.update(
                _build_prep_kpi_patch(
                    order,
                    completed_at=_sql_egypt_to_utc(
                        snap.get("picking_end_time")
                    ),
                    item_count_hint=int(snap.get("order_line_count") or 0),
                )
            )

        # Keep the forward-sync watermark aligned so App→Fujitsu won't re-push.
        # After cashier auto-complete via sal_invoices, never drop below 4
        # just because hd_orders is still stuck at StatusCode=3.
        effective_code = status_code
        if cashier_locked or (
            "status" in patch
            and patch["status"]
            in ("ready_for_delivery", "out_for_delivery", "delivered")
        ):
            effective_code = max(status_code, STATUS_PREP_DONE)
        try:
            prev_code = (
                int(order["fujitsu_status_code"])
                if order.get("fujitsu_status_code") is not None
                else None
            )
        except (TypeError, ValueError):
            prev_code = None
        if prev_code != effective_code:
            patch["fujitsu_status_code"] = effective_code
            patch["fujitsu_status_synced_at"] = utc_now_iso()

        if not patch:
            # Still remember the observed Fujitsu state to avoid thrash.
            _remember_bridged_state(
                fj_str, effective_code, picker_no, pilot_no
            )
            continue

        # Nothing meaningful besides watermark? Skip if status/staff unchanged.
        meaningful = any(
            k in patch
            for k in (
                "status",
                "preparer_name",
                "driver_name",
                "prep_completed_at",
                "prep_score_pct",
            )
        )
        if not meaningful and set(patch.keys()) <= {
            "fujitsu_status_code",
            "fujitsu_status_synced_at",
        }:
            # Watermark-only: still write so forward sync stays quiet.
            pass

        try:
            _orders_bridge_update(str(order["id"]), patch)
        except Exception as exc:
            log(f"⚠️ Fujitsu→App update failed for {fj_str}: {exc}")
            continue

        _remember_bridged_state(fj_str, effective_code, picker_no, pilot_no)

        if meaningful:
            if "prep_score_pct" in patch:
                preparer_name = str(
                    patch.get("preparer_name")
                    or order.get("preparer_name")
                    or "—"
                )
                duration = int(patch.get("prep_duration_seconds") or 0)
                score = patch.get("prep_score_pct")
                log(
                    f"✅ [Cashier Auto-Complete] Order #{fj_str} | "
                    f"محضر: {preparer_name} | "
                    f"المدة: {_format_prep_minutes(duration)} | "
                    f"التقييم: {score}%"
                )
            else:
                shown = patch.get("status") or mapped_for_status or mapped
                bits = [shown]
                if "preparer_name" in patch:
                    bits.append(f"محضر: {patch['preparer_name']}")
                if "driver_name" in patch:
                    bits.append(f"طيار: {patch['driver_name']}")
                log(f"⬇️ [Fujitsu → App] Order #{fj_str}: {' | '.join(bits)}")


def _fetch_preparing_orders_for_cashier() -> list[dict[str, Any]]:
    """Lightweight Supabase query — empty list means skip SQL entirely."""
    select_cols = (
        "id, status, preparer_name, driver_name, prep_completed_at, "
        "prep_started_at, created_at, total_amount, fujitsu_order_id, "
        "fujitsu_status_code, fujitsu_invoice_code"
    )
    try:
        def _run(client: Client) -> list[dict[str, Any]]:
            res = (
                client.table("orders")
                .select(select_cols)
                .eq("status", "preparing")
                .is_("prep_completed_at", "null")
                .not_.is_("fujitsu_order_id", "null")
                .neq("fujitsu_order_id", "SKIPPED")
                .order("created_at", desc=True)
                .limit(60)
                .execute()
            )
            return res.data or []

        return supabase_call(_run)
    except Exception as exc:
        msg = str(exc).lower()
        if "fujitsu_invoice_code" in msg:
            globals()["_FUJITSU_INVOICE_CODE_DISABLED"] = True
            try:
                res = (
                    supabase.table("orders")
                    .select(
                        "id, status, preparer_name, driver_name, "
                        "prep_completed_at, prep_started_at, created_at, "
                        "total_amount, fujitsu_order_id, fujitsu_status_code"
                    )
                    .eq("status", "preparing")
                    .is_("prep_completed_at", "null")
                    .not_.is_("fujitsu_order_id", "null")
                    .neq("fujitsu_order_id", "SKIPPED")
                    .order("created_at", desc=True)
                    .limit(60)
                    .execute()
                )
                return res.data or []
            except Exception as exc2:
                log(f"⚠️ cashier auto-complete poll failed: {exc2}")
                return []
        if "prep_started_at" in msg or "total_amount" in msg:
            try:
                res = (
                    supabase.table("orders")
                    .select(
                        "id, status, preparer_name, driver_name, "
                        "prep_completed_at, created_at, fujitsu_order_id, "
                        "fujitsu_status_code"
                    )
                    .eq("status", "preparing")
                    .is_("prep_completed_at", "null")
                    .not_.is_("fujitsu_order_id", "null")
                    .neq("fujitsu_order_id", "SKIPPED")
                    .order("created_at", desc=True)
                    .limit(60)
                    .execute()
                )
                return res.data or []
            except Exception as exc2:
                log(f"⚠️ cashier auto-complete poll failed: {exc2}")
                return []
        log(f"⚠️ cashier auto-complete poll failed: {exc}")
        return []


def sync_cashier_auto_complete_preparing(
    cursor: Any = None,
    rows: Optional[list[dict[str, Any]]] = None,
) -> None:
    """Complete preparing orders when cashier rings in retail.sal_invoices.

    Invoice→order assignment (never let yesterday steal today's invoice):
      1. salesdoc / QR == fujitsu_order_id (direct hit)
      2. same CustomerNo, order age ≤ 12h, exact total, newest-first

    Pass an open SQL cursor to reuse a persistent connection (fast thread).
    """
    _ensure_claimed_invoice_codes_loaded()
    if rows is None:
        rows = _fetch_preparing_orders_for_cashier()
    if not rows:
        return

    by_fj: dict[str, dict[str, Any]] = {}
    fj_ints: list[int] = []
    for order in rows:
        fj = str(order.get("fujitsu_order_id") or "").strip()
        if not fj or fj.upper() == "SKIPPED":
            continue
        try:
            fj_ints.append(int(fj))
        except (TypeError, ValueError):
            continue
        by_fj[fj] = order
        code = _normalize_invoice_code(order.get("fujitsu_invoice_code"))
        if code:
            _claim_invoice_code(code)
    if not fj_ints:
        return

    owns_conn = cursor is None
    conn = None
    local_cur = cursor
    try:
        if local_cur is None:
            conn = connect_sql()
            local_cur = conn.cursor()

        snapshots = _fetch_fujitsu_order_snapshots(local_cur, fj_ints)
        customer_nos = [
            int(snap.get("customer_no") or 0)
            for snap in snapshots.values()
            if int(snap.get("customer_no") or 0) > 0
        ]
        now_local = datetime.now()
        today = datetime(now_local.year, now_local.month, now_local.day)
        day_from = today - timedelta(days=1)
        day_to = today + timedelta(days=1)
        invoices_by_customer = _fetch_retail_delivery_invoices(
            local_cur,
            customer_nos,
            day_from=day_from,
            day_to=day_to,
        )
        # Pull cashier line items while the SQL cursor is still open.
        flat_for_items: list[dict[str, Any]] = []
        for inv_list in invoices_by_customer.values():
            flat_for_items.extend(inv_list)
        _enrich_retail_invoice_items(local_cur, flat_for_items)
        # Also backfill snapshots for already-completed orders missing items.
        try:
            backfill_fujitsu_invoice_snapshots(local_cur, limit=25)
        except Exception as exc:
            log(f"⚠️ invoice snapshot backfill error: {exc}")
    finally:
        if owns_conn:
            try:
                if local_cur is not None:
                    local_cur.close()
            except Exception:
                pass
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass

    fj_by_customer: dict[int, list[str]] = {}
    for fj_str, snap in (
        (str(oid), snapshots[oid]) for oid in snapshots
    ):
        cust = int(snap.get("customer_no") or 0)
        if cust > 0 and fj_str in by_fj:
            fj_by_customer.setdefault(cust, []).append(fj_str)

    # Flatten invoices newest-first (fetch already DESC).
    all_invoices: list[dict[str, Any]] = []
    for inv_list in invoices_by_customer.values():
        all_invoices.extend(inv_list)
    all_invoices.sort(
        key=lambda inv: (
            _invoice_trans_utc(inv) or datetime.min.replace(tzinfo=timezone.utc)
        ),
        reverse=True,
    )

    used_invoice_keys: set[tuple[Any, ...]] = set()
    used_order_ids: set[str] = set()
    assigned: dict[str, dict[str, Any]] = {}

    for inv in all_invoices:
        hit = _match_order_for_retail_invoice(
            inv,
            orders_by_fj=by_fj,
            snapshots=snapshots,
            fj_by_customer=fj_by_customer,
            used_order_ids=used_order_ids,
            used_keys=used_invoice_keys,
            claimed_codes=_claimed_invoice_codes,
        )
        if hit is None:
            continue
        fj_str, matched_inv = hit
        assigned[fj_str] = matched_inv
        used_order_ids.add(fj_str)
        used_invoice_keys.add(_retail_invoice_key(matched_inv))

    for fj_str, order in by_fj.items():
        try:
            fj_id = int(fj_str)
        except (TypeError, ValueError):
            continue
        snap = snapshots.get(fj_id)
        if not snap:
            continue

        retail_invoice = assigned.get(fj_str)
        hd_done = _fujitsu_hd_cashier_completed(snap)
        if not retail_invoice and not hd_done:
            continue

        status_code = int(snap.get("status_code") or 0)
        mapped = STATUS_REVERSE_MAP.get(status_code, "ready_for_delivery")
        if retail_invoice is not None and not hd_done:
            mapped = "ready_for_delivery"

        if apply_cashier_auto_complete(
            order,
            snap,
            mapped_status=mapped,
            retail_invoice=retail_invoice,
        ):
            if retail_invoice is not None:
                _claim_invoice_code(_format_retail_invoice_code(retail_invoice))
            _remember_bridged_state(
                fj_str,
                max(status_code, STATUS_PREP_DONE),
                int(snap.get("picker_no") or 0),
                int(snap.get("pilot_no") or 0),
            )


_cashier_thread_started = False
_cashier_sql = _PersistentSqlConnection(label="cashier")


def _cashier_fast_loop() -> None:
    """Dedicated 1.5s poller — never blocked by staff/order sync."""
    # Own Supabase HTTP/1.1 client — never share with the main loop thread.
    reset_supabase()
    log(
        f"⚡ cashier auto-complete thread started "
        f"(every {CASHIER_POLL_SECONDS}s, dedicated supabase client)"
    )
    last_receipt_backfill = 0.0
    last_invoice_link = 0.0
    last_invoice_requests = 0.0
    while True:
        started = time.monotonic()
        try:
            # Idle skip: no preparing orders → no SQL Server hit.
            preparing = _fetch_preparing_orders_for_cashier()
            if preparing:
                _cashier_sql.run(
                    lambda cur: sync_cashier_auto_complete_preparing(
                        cur, rows=preparing
                    )
                )
            if (
                not _POS_RECEIPT_SNAPSHOT_DISABLED
                and started - last_receipt_backfill >= RECEIPT_SNAPSHOT_POLL_SECONDS
            ):
                last_receipt_backfill = started
                _cashier_sql.run(
                    lambda cur: backfill_pos_receipt_snapshots(cur, limit=10)
                )
            if started - last_invoice_requests >= INVOICE_REQUEST_POLL_SECONDS:
                last_invoice_requests = started
                process_invoice_link_requests(_cashier_sql.run)
            if started - last_invoice_link >= INVOICE_LINK_POLL_SECONDS:
                last_invoice_link = started
                _cashier_sql.run(lambda cur: sync_order_invoice_links(cur))
        except Exception as exc:
            if _is_transient_supabase_error(exc):
                log(f"⚠️ cashier supabase reset after: {exc}")
                reset_supabase()
            else:
                log(f"⚠️ cashier fast loop error: {exc}")
                traceback.print_exc()
        elapsed = time.monotonic() - started
        time.sleep(max(0.05, CASHIER_POLL_SECONDS - elapsed))


def start_cashier_fast_thread() -> None:
    global _cashier_thread_started
    if _cashier_thread_started:
        return
    _cashier_thread_started = True
    t = threading.Thread(
        target=_cashier_fast_loop,
        name="cashier-auto-complete",
        daemon=True,
    )
    t.start()


def sync_status_and_cancellations() -> None:
    """Push Supabase status / cancel onto hd_orders + hd_order_log."""
    global _STATUS_SYNC_DISABLED
    if _STATUS_SYNC_DISABLED:
        return
    # Requires fujitsu_status_code watermark (migration 20261125230000).
    try:
        res = (
            supabase.table("orders")
            .select(
                "id, status, created_at, preparer_name, driver_name, "
                "cancellation_reason, fujitsu_order_id, fujitsu_status_code"
            )
            .not_.is_("fujitsu_order_id", "null")
            .neq("fujitsu_order_id", "SKIPPED")
            .order("created_at", desc=True)
            .limit(40)
            .execute()
        )
    except Exception as exc:
        msg = str(exc)
        if "fujitsu_status_code" in msg:
            _STATUS_SYNC_DISABLED = True
            log(
                "⚠️ status sync disabled until migration "
                "20261125230000_trusty_qr_parity.sql is applied"
            )
            return
        if "cancellation_reason" in msg:
            try:
                res = (
                    supabase.table("orders")
                    .select(
                        "id, status, created_at, preparer_name, driver_name, "
                        "fujitsu_order_id, fujitsu_status_code"
                    )
                    .not_.is_("fujitsu_order_id", "null")
                    .neq("fujitsu_order_id", "SKIPPED")
                    .order("created_at", desc=True)
                    .limit(40)
                    .execute()
                )
            except Exception as exc2:
                log(f"⚠️ status sync query failed: {exc2}")
                return
        else:
            log(f"⚠️ status sync query failed: {exc}")
            return
    for order in res.data or []:
        fujitsu_id = str(order.get("fujitsu_order_id") or "").strip()
        if not fujitsu_id:
            continue
        status_raw = str(order.get("status") or "").strip().lower()
        mapped = STATUS_MAP.get(status_raw)
        if mapped is None:
            continue
        prev = order.get("fujitsu_status_code")
        try:
            prev_i = int(prev) if prev is not None else None
        except (TypeError, ValueError):
            prev_i = None
        if prev_i is not None and prev_i == mapped:
            continue
        # Fresh sync leaves status at WaitingPicking(2); don't force pending→2 again.
        if prev_i is None and mapped == STATUS_WAITING_PREP:
            try:
                _orders_bridge_update(
                    str(order["id"]),
                    {
                        "fujitsu_status_code": STATUS_WAITING_PREP,
                        "fujitsu_status_synced_at": utc_now_iso(),
                    },
                )
            except Exception:
                pass
            continue
        cancel_reason = str(order.get("cancellation_reason") or "").strip() or None
        try:
            _apply_fujitsu_status(
                order_id=str(order["id"]),
                fujitsu_order_id_str=fujitsu_id,
                new_status=mapped,
                old_status=prev_i if prev_i is not None else STATUS_WAITING_PREP,
                created_at=order.get("created_at"),
                cancel_reason=cancel_reason,
                preparer_name=str(order.get("preparer_name") or ""),
                driver_name=str(order.get("driver_name") or ""),
            )
        except Exception as exc:
            log(f"⚠️ status sync failed for {fujitsu_id}: {exc}")


def _apply_fujitsu_preparer_reassign(
    *,
    order_id: str,
    fujitsu_order_id_str: str,
    preparer_name: str,
    current_status_code: int,
) -> bool:
    """Update PickerNo/PickerName on hd_orders without changing StatusCode.

    Used when the dashboard reassigns the preparer while the order is already
    preparing (or later). Remembers the bridged (status, picker, pilot) tuple
    so reverse sync does not echo the change back.
    """
    name = (preparer_name or "").strip()
    if not name or not fujitsu_order_id_str:
        return False
    if fujitsu_order_id_str.upper() == "SKIPPED":
        return False

    fujitsu_order_id = int(fujitsu_order_id_str)
    conn = connect_sql()
    cursor = conn.cursor()
    try:
        picker_id, picker_name = resolve_picker(
            cursor, name, allow_default=False
        )
        bridged_picker = int(picker_id or 0)
        display_name = truncate(picker_name or name, 150, name)

        cursor.execute(
            """
            SELECT ISNULL(PickerNo, 0), ISNULL(PilotNo, 0),
                   LTRIM(RTRIM(ISNULL(PickerName, N'')))
            FROM hd_orders WHERE OrderId = ?
            """,
            (fujitsu_order_id,),
        )
        row = cursor.fetchone()
        if not row:
            return False
        old_picker = int(row[0] or 0)
        bridged_pilot = int(row[1] or 0)
        old_name = str(row[2] or "").strip()

        # Already matches — just refresh anti-loop watermark.
        if old_picker == bridged_picker and _names_match(old_name, display_name):
            _remember_bridged_state(
                fujitsu_order_id_str,
                current_status_code,
                bridged_picker,
                bridged_pilot,
            )
            return False

        cursor.execute(
            """
            UPDATE hd_orders
            SET PickerNo = ?,
                PickerName = ?,
                ModifiedTime = GETDATE(),
                DateModified = GETDATE()
            WHERE OrderId = ?
            """,
            (bridged_picker, display_name, fujitsu_order_id),
        )
        conn.commit()
        _remember_bridged_state(
            fujitsu_order_id_str,
            current_status_code,
            bridged_picker,
            bridged_pilot,
        )
        log(
            f"👷 preparer reassign {fujitsu_order_id_str}: "
            f"{old_name or old_picker} → {display_name} (#{bridged_picker})"
        )
        return True
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


def sync_preparer_reassignments() -> None:
    """Push preparer_name changes to Fujitsu even when status is unchanged.

    Status sync alone skips when fujitsu_status_code already matches (e.g.
    both sides are preparing / StatusCode=3). Reassignment must still update
    hd_orders.PickerNo / PickerName so the new preparer's screen owns the
    order without a reverse-sync loop.
    """
    try:
        res = (
            supabase.table("orders")
            .select(
                "id, status, preparer_name, fujitsu_order_id, fujitsu_status_code"
            )
            .not_.is_("fujitsu_order_id", "null")
            .neq("fujitsu_order_id", "SKIPPED")
            .not_.is_("preparer_name", "null")
            .neq("preparer_name", "")
            .in_("status", ["preparing", "processing", "ready_for_delivery"])
            .order("created_at", desc=True)
            .limit(40)
            .execute()
        )
    except Exception as exc:
        log(f"⚠️ preparer reassign query failed: {exc}")
        return

    rows = res.data or []
    if not rows:
        return

    # Batch-read current Fujitsu pickers.
    by_fj: dict[str, dict[str, Any]] = {}
    fj_ints: list[int] = []
    for order in rows:
        fj = str(order.get("fujitsu_order_id") or "").strip()
        if not fj or fj.upper() == "SKIPPED":
            continue
        try:
            fj_ints.append(int(fj))
        except (TypeError, ValueError):
            continue
        by_fj[fj] = order
    if not fj_ints:
        return

    conn = connect_sql()
    cursor = conn.cursor()
    try:
        snapshots = _fetch_fujitsu_order_snapshots(cursor, fj_ints)
    finally:
        cursor.close()
        conn.close()

    for fj_str, order in by_fj.items():
        try:
            fj_id = int(fj_str)
        except (TypeError, ValueError):
            continue
        snap = snapshots.get(fj_id)
        if not snap:
            continue
        preparer = str(order.get("preparer_name") or "").strip()
        if not preparer:
            continue
        fj_picker_name = str(snap.get("picker_name") or "").strip()
        fj_picker_no = int(snap.get("picker_no") or 0)
        status_code = int(snap.get("status_code") or 0)
        # Desired picker from staff.fujitsu_picker_no when available.
        desired_no = _staff_picker_no(preparer) or 0

        same_by_id = desired_no > 0 and desired_no == fj_picker_no
        same_by_name = _names_match(preparer, fj_picker_name)
        if same_by_id or (desired_no <= 0 and same_by_name):
            # Keep anti-loop watermark aligned with live Fujitsu state.
            if not _was_just_bridged(
                fj_str, status_code, fj_picker_no, int(snap.get("pilot_no") or 0)
            ):
                _remember_bridged_state(
                    fj_str,
                    status_code,
                    fj_picker_no,
                    int(snap.get("pilot_no") or 0),
                )
            continue

        # Prefer the watermark status code (App→Fujitsu) when present.
        try:
            watermark = (
                int(order["fujitsu_status_code"])
                if order.get("fujitsu_status_code") is not None
                else status_code
            )
        except (TypeError, ValueError):
            watermark = status_code or STATUS_PREPARING

        try:
            _apply_fujitsu_preparer_reassign(
                order_id=str(order["id"]),
                fujitsu_order_id_str=fj_str,
                preparer_name=preparer,
                current_status_code=watermark,
            )
        except Exception as exc:
            log(f"⚠️ preparer reassign failed for {fj_str}: {exc}")


# ---------------------------------------------------------------------------
# Historical backfill: Fujitsu hd_orders / hd_order_items → Supabase
# ---------------------------------------------------------------------------

# Completed / cancelled statuses worth showing in «الطلبات السابقة».
_BACKFILL_STATUS_CODES = (4, 5, 6, 200)

# order_items.product_id is NOT NULL in this project (all place_* RPCs require
# it and there is no product_name column on order_items) — skip unmatched
# barcodes instead of inserting null product_id.
_ORDER_ITEMS_PRODUCT_ID_NULLABLE = False


def payment_method_from_code(code: Any) -> str:
    try:
        c = int(code or 1)
    except (TypeError, ValueError):
        c = 1
    if c == 2:
        return "card"
    if c == 3:
        return "instapay"
    return "cash_on_delivery"


def order_source_from_fujitsu(raw: Any) -> str:
    try:
        if int(raw or 0) == 1:
            return "app"
    except (TypeError, ValueError):
        pass
    return "phone"


def reverse_line_qty_and_price(
    qty: Any,
    total_value: Any,
    *,
    is_weight_based: bool = False,
) -> dict[str, Any]:
    """Inverse of line_qty_and_unit_price for Fujitsu → Supabase lines."""
    try:
        qty_f = float(qty or 0)
    except (TypeError, ValueError):
        qty_f = 0.0
    try:
        total = float(total_value or 0)
    except (TypeError, ValueError):
        total = 0.0
    is_fractional = abs(qty_f - float(int(qty_f))) > 1e-6 if qty_f else False
    if is_fractional or is_weight_based:
        grams = int(round(qty_f * 1000.0))
        if grams <= 0:
            grams = 1
        return {
            "quantity": 1,
            "weight_in_grams": grams,
            "price_at_time": total,
        }
    q = int(round(qty_f)) if qty_f else 1
    if q <= 0:
        q = 1
    unit = (total / q) if q else total
    return {
        "quantity": q,
        "weight_in_grams": None,
        "price_at_time": unit,
    }


def _load_existing_fujitsu_order_ids(page_size: int = 1000) -> set[str]:
    """All fujitsu_order_id values already in Supabase (anti-dupe set)."""
    found: set[str] = set()
    offset = 0
    while True:
        res = (
            supabase.table("orders")
            .select("fujitsu_order_id")
            .not_.is_("fujitsu_order_id", "null")
            .range(offset, offset + page_size - 1)
            .execute()
        )
        rows = list(res.data or [])
        if not rows:
            break
        for row in rows:
            key = str(row.get("fujitsu_order_id") or "").strip()
            if key:
                found.add(key)
        if len(rows) < page_size:
            break
        offset += page_size
    return found


def _load_pos_customer_lookups(
    page_size: int = 1000,
) -> tuple[dict[str, int], dict[str, int], dict[int, dict[str, Any]]]:
    """fujitsu_customer_no → id, normalized phone → id, id → {name, phone}."""
    by_fujitsu: dict[str, int] = {}
    by_phone: dict[str, int] = {}
    by_id: dict[int, dict[str, Any]] = {}
    offset = 0
    while True:
        res = (
            supabase.table("pos_customers")
            .select(
                "id, full_name, phone, phone2, phone3, "
                "fujitsu_customer_no, fujitsu_customer_id, last_seen"
            )
            .order("last_seen", desc=True)
            .range(offset, offset + page_size - 1)
            .execute()
        )
        rows = list(res.data or [])
        if not rows:
            break
        for row in rows:
            try:
                pos_id = int(row["id"])
            except (KeyError, TypeError, ValueError):
                continue
            by_id[pos_id] = {
                "full_name": (row.get("full_name") or "").strip(),
                "phone": normalize_phone(row.get("phone"))
                or normalize_phone(row.get("phone2"))
                or normalize_phone(row.get("phone3")),
            }
            for key in (
                row.get("fujitsu_customer_no"),
                row.get("fujitsu_customer_id"),
            ):
                if key is None or str(key).strip() == "":
                    continue
                try:
                    by_fujitsu[str(int(key))] = pos_id
                except (TypeError, ValueError):
                    by_fujitsu[str(key).strip()] = pos_id
            for raw_phone in (row.get("phone"), row.get("phone2"), row.get("phone3")):
                digits = normalize_phone(raw_phone)
                if digits and digits not in by_phone:
                    by_phone[digits] = pos_id
        if len(rows) < page_size:
            break
        offset += page_size
    return by_fujitsu, by_phone, by_id


def _load_products_by_barcode(
    page_size: int = 1000,
) -> dict[str, dict[str, Any]]:
    """barcode → {id, is_weight_based, name}."""
    mapping: dict[str, dict[str, Any]] = {}
    offset = 0
    while True:
        res = (
            supabase.table("products")
            .select("id, barcode, is_weight_based, name")
            .not_.is_("barcode", "null")
            .range(offset, offset + page_size - 1)
            .execute()
        )
        rows = list(res.data or [])
        if not rows:
            break
        for row in rows:
            bc = str(row.get("barcode") or "").strip()
            if not bc:
                continue
            mapping[bc] = {
                "id": row.get("id"),
                "is_weight_based": bool(row.get("is_weight_based")),
                "name": row.get("name") or "",
            }
        if len(rows) < page_size:
            break
        offset += page_size
    return mapping


def _backfill_since_egypt(days: int) -> Optional[datetime]:
    """Cutoff in Egypt local wall-clock, or None for full history (days<=0)."""
    if days is None or days <= 0:
        return None
    now_egypt = datetime.now(EGYPT_TZ)
    return (now_egypt - timedelta(days=int(days))).replace(tzinfo=None)


def _fetch_hd_orders_batch(
    cursor,
    *,
    after_order_id: int,
    batch_size: int,
    since_local: Optional[datetime],
) -> list[Any]:
    """Next window of completed/cancelled hd_orders ordered by OrderId."""
    codes = ",".join(str(c) for c in _BACKFILL_STATUS_CODES)
    if since_local is None:
        cursor.execute(
            f"""
            SELECT TOP (?)
                OrderId, OrderDate, CreatedTime, StatusCode, StatusName,
                CustomerNo, CustomerName, CustomerPhone, ShippingAddress,
                AddressId, DeliveryFees, TotalValue, PaymentMethod,
                OrderSource, TakerName, PickerName, PilotName, OrderLineCount
            FROM hd_orders
            WHERE OrderId > ?
              AND StatusCode IN ({codes})
            ORDER BY OrderId
            """,
            (int(batch_size), int(after_order_id)),
        )
    else:
        cursor.execute(
            f"""
            SELECT TOP (?)
                OrderId, OrderDate, CreatedTime, StatusCode, StatusName,
                CustomerNo, CustomerName, CustomerPhone, ShippingAddress,
                AddressId, DeliveryFees, TotalValue, PaymentMethod,
                OrderSource, TakerName, PickerName, PilotName, OrderLineCount
            FROM hd_orders
            WHERE OrderId > ?
              AND StatusCode IN ({codes})
              AND COALESCE(CreatedTime, OrderDate) >= ?
            ORDER BY OrderId
            """,
            (int(batch_size), int(after_order_id), since_local),
        )
    return list(cursor.fetchall() or [])


def _fetch_hd_order_items_for(
    cursor, order_ids: list[int]
) -> dict[int, list[dict[str, Any]]]:
    """Latest OrderVersion lines for the given OrderIds."""
    if not order_ids:
        return {}
    placeholders = ",".join("?" for _ in order_ids)
    cursor.execute(
        f"""
        SELECT
            oi.OrderId, oi.OrderLineNo, oi.Barcode, oi.ItemName,
            oi.Qty, oi.TotalValue, oi.ItemCount, oi.RetailPrice
        FROM hd_order_items oi
        INNER JOIN (
            SELECT OrderId, MAX(OrderVersion) AS mv
            FROM hd_order_items
            WHERE OrderId IN ({placeholders})
            GROUP BY OrderId
        ) v ON v.OrderId = oi.OrderId AND v.mv = oi.OrderVersion
        WHERE oi.OrderId IN ({placeholders})
        ORDER BY oi.OrderId, oi.OrderLineNo
        """,
        (*order_ids, *order_ids),
    )
    cols = [d[0] for d in cursor.description] if cursor.description else []
    out: dict[int, list[dict[str, Any]]] = {}
    for row in cursor.fetchall() or []:
        data = dict(zip(cols, row))
        try:
            oid = int(data["OrderId"])
        except (KeyError, TypeError, ValueError):
            continue
        out.setdefault(oid, []).append(data)
    return out


def _resolve_pos_customer_id(
    *,
    customer_no: Any,
    customer_phone: Any,
    by_fujitsu: dict[str, int],
    by_phone: dict[str, int],
) -> Optional[int]:
    try:
        cno = int(customer_no or 0)
    except (TypeError, ValueError):
        cno = 0
    if cno > 0:
        pos_id = by_fujitsu.get(str(cno))
        if pos_id is not None:
            return pos_id
    digits = normalize_phone(customer_phone)
    if digits:
        return by_phone.get(digits)
    return None


def _insert_backfilled_order(
    *,
    header: Any,
    lines: list[dict[str, Any]],
    pos_id: int,
    pos_info: dict[str, Any],
    products: dict[str, dict[str, Any]],
) -> tuple[bool, int, int]:
    """Insert one order + items. Returns (ok, items_inserted, items_skipped)."""
    order_id = int(header.OrderId)
    fj_id = str(order_id)
    status_code = int(header.StatusCode or 0)
    status = STATUS_REVERSE_MAP.get(status_code, "delivered")
    created_utc = _sql_egypt_to_utc(header.CreatedTime) or _sql_egypt_to_utc(
        header.OrderDate
    )
    if created_utc is None:
        created_utc = datetime.now(timezone.utc)
    created_iso = created_utc.astimezone(timezone.utc).isoformat().replace(
        "+00:00", "Z"
    )
    now_iso = utc_now_iso()

    try:
        cust_no = int(header.CustomerNo or 0) or None
    except (TypeError, ValueError):
        cust_no = None
    try:
        addr_id = int(header.AddressId or 0) or None
    except (TypeError, ValueError):
        addr_id = None
    try:
        delivery_fee = float(header.DeliveryFees or 0)
    except (TypeError, ValueError):
        delivery_fee = 0.0
    try:
        total_amount = float(header.TotalValue or 0)
    except (TypeError, ValueError):
        total_amount = 0.0

    phone = normalize_phone(header.CustomerPhone) or pos_info.get("phone") or ""
    name = (
        truncate(str(header.CustomerName or ""), 150)
        or pos_info.get("full_name")
        or "عميل"
    )

    order_payload = {
        "pos_customer_id": pos_id,
        "customer_name": name,
        "customer_phone": phone or None,
        "address_details": truncate(str(header.ShippingAddress or ""), 1000)
        or None,
        "delivery_fee": delivery_fee,
        "total_amount": total_amount,
        "status": status,
        "payment_method": payment_method_from_code(header.PaymentMethod),
        "order_source": order_source_from_fujitsu(header.OrderSource),
        "taker_name": truncate(str(header.TakerName or ""), 150) or None,
        "preparer_name": truncate(str(header.PickerName or ""), 150) or None,
        "driver_name": truncate(str(header.PilotName or ""), 150) or None,
        "fujitsu_order_id": fj_id,
        "fujitsu_customer_no": cust_no,
        "fujitsu_address_id": addr_id,
        "fujitsu_status_code": status_code,
        "fujitsu_synced_at": now_iso,
        "fujitsu_status_synced_at": now_iso,
        "fujitsu_items_synced_at": now_iso,
        "fujitsu_sync_error": None,
        "pos_receipt_number": fj_id,
        "created_at": created_iso,
    }

    try:
        inserted = (
            supabase.table("orders").insert(order_payload).execute()
        )
    except Exception as exc:
        # Unique index race / already present — treat as skip.
        msg = str(exc).lower()
        if "fujitsu_order_id" in msg or "duplicate" in msg or "unique" in msg:
            return False, 0, 0
        raise

    rows = list(inserted.data or [])
    if not rows:
        return False, 0, 0
    order_uuid = rows[0].get("id")
    if not order_uuid:
        return False, 0, 0

    item_rows: list[dict[str, Any]] = []
    skipped = 0
    for line in lines:
        barcode = str(line.get("Barcode") or "").strip()
        product = products.get(barcode) if barcode else None
        if product is None or not product.get("id"):
            skipped += 1
            if not _ORDER_ITEMS_PRODUCT_ID_NULLABLE:
                continue
            # Schema would allow null product_id — not used in this project.
            continue
        mapped = reverse_line_qty_and_price(
            line.get("Qty"),
            line.get("TotalValue"),
            is_weight_based=bool(product.get("is_weight_based")),
        )
        item_rows.append(
            {
                "order_id": order_uuid,
                "product_id": product["id"],
                "quantity": mapped["quantity"],
                "price_at_time": mapped["price_at_time"],
                "weight_in_grams": mapped["weight_in_grams"],
            }
        )

    if item_rows:
        # Chunk inserts to keep payloads small.
        chunk = 100
        for i in range(0, len(item_rows), chunk):
            supabase.table("order_items").insert(item_rows[i : i + chunk]).execute()

    return True, len(item_rows), skipped


def backfill_fujitsu_orders(
    *,
    days: int = 365,
    batch_size: int = 200,
) -> dict[str, int]:
    """Pull completed/cancelled Fujitsu orders into Supabase (one-shot).

    Skips any OrderId that already has orders.fujitsu_order_id set so re-runs
    never duplicate headers or lines, and stamps fujitsu_* sync timestamps so
    the live bridge loop does not push these rows back to Fujitsu.
    """
    t0 = time.time()
    since_local = _backfill_since_egypt(days)
    window_label = "كل التاريخ" if since_local is None else f"آخر {days} يوم"
    log(f"📦 بدء سحب الطلبات السابقة من فوجيتسو ({window_label})...")

    log("🔗 تحميل ربط العملاء والمنتجات ومعرّفات فوجيتسو الموجودة...")
    by_fujitsu, by_phone, by_id = _load_pos_customer_lookups()
    products = _load_products_by_barcode()
    existing = _load_existing_fujitsu_order_ids()
    log(
        f"   عملاء مربوطون: {len(by_fujitsu)} برقم فوجيتسو / "
        f"{len(by_phone)} بهاتف | منتجات: {len(products)} | "
        f"طلبات موجودة مسبقاً: {len(existing)}"
    )

    stats = {
        "seen": 0,
        "inserted": 0,
        "skipped_existing": 0,
        "skipped_no_customer": 0,
        "items_inserted": 0,
        "items_skipped": 0,
        "errors": 0,
    }

    after_id = 0
    conn = connect_sql()
    try:
        cursor = conn.cursor()
        while True:
            batch = _fetch_hd_orders_batch(
                cursor,
                after_order_id=after_id,
                batch_size=batch_size,
                since_local=since_local,
            )
            if not batch:
                break

            order_ids: list[int] = []
            for header in batch:
                try:
                    oid = int(header.OrderId)
                except (TypeError, ValueError):
                    continue
                after_id = max(after_id, oid)
                order_ids.append(oid)
            stats["seen"] += len(batch)

            need_items = [
                oid
                for oid in order_ids
                if str(oid) not in existing
            ]
            items_by_order = (
                _fetch_hd_order_items_for(cursor, need_items) if need_items else {}
            )

            for header in batch:
                try:
                    oid = int(header.OrderId)
                except (TypeError, ValueError):
                    continue
                fj_key = str(oid)
                if fj_key in existing:
                    stats["skipped_existing"] += 1
                    continue

                pos_id = _resolve_pos_customer_id(
                    customer_no=header.CustomerNo,
                    customer_phone=header.CustomerPhone,
                    by_fujitsu=by_fujitsu,
                    by_phone=by_phone,
                )
                if pos_id is None:
                    stats["skipped_no_customer"] += 1
                    continue

                try:
                    ok, n_items, n_skip = _insert_backfilled_order(
                        header=header,
                        lines=items_by_order.get(oid, []),
                        pos_id=pos_id,
                        pos_info=by_id.get(pos_id, {}),
                        products=products,
                    )
                except Exception as exc:
                    stats["errors"] += 1
                    log(f"⚠️ فشل إدخال طلب فوجيتسو {fj_key}: {exc}")
                    continue

                if ok:
                    existing.add(fj_key)
                    stats["inserted"] += 1
                    stats["items_inserted"] += n_items
                    stats["items_skipped"] += n_skip
                else:
                    stats["skipped_existing"] += 1
                    existing.add(fj_key)

            log(
                f"📍 تقدّم: شوهد {stats['seen']} | أُدخل {stats['inserted']} | "
                f"موجود مسبقاً {stats['skipped_existing']} | "
                f"بدون عميل {stats['skipped_no_customer']} | "
                f"أصناف {stats['items_inserted']} "
                f"(تخطّي {stats['items_skipped']}) | "
                f"آخر OrderId={after_id}"
            )
    finally:
        try:
            conn.close()
        except Exception:
            pass

    elapsed = time.time() - t0
    log(
        f"✅ انتهت تعبئة الطلبات ({window_label}) في {elapsed:.1f}s — "
        f"أُدخل {stats['inserted']} طلب / {stats['items_inserted']} صنف، "
        f"تخطّي موجود {stats['skipped_existing']}، "
        f"بدون عميل مربوط {stats['skipped_no_customer']}، "
        f"أخطاء {stats['errors']}."
    )
    return stats


# ---------------------------------------------------------------------------
# Unified sync queue (App → Fujitsu)
# ---------------------------------------------------------------------------


def _fetch_order_row(order_id: str) -> Optional[dict[str, Any]]:
    res = (
        supabase.table("orders")
        .select(
            "id, created_at, status, preparer_name, driver_name, taker_name, "
            "customer_name, customer_phone, address_details, delivery_fee, "
            "payment_method, total_amount, order_source, pos_customer_id, "
            "cancellation_reason, is_being_edited, items_updated_at, "
            "fujitsu_order_id, fujitsu_customer_no, fujitsu_address_id, "
            "fujitsu_status_code, fujitsu_zone_id"
        )
        .eq("id", order_id)
        .limit(1)
        .execute()
    )
    rows = res.data or []
    return rows[0] if rows else None


def _mark_queue_job(
    job_id: int,
    *,
    status: str,
    attempts: Optional[int] = None,
    last_error: Optional[str] = None,
    processed: bool = False,
) -> None:
    patch: dict[str, Any] = {"status": status}
    if attempts is not None:
        patch["attempts"] = attempts
    if last_error is not None:
        patch["last_error"] = truncate(last_error, 1800)
    elif status == "done":
        patch["last_error"] = None
    if processed:
        patch["processed_at"] = utc_now_iso()
    supabase.table("fujitsu_sync_queue").update(patch).eq("id", job_id).execute()


def _apply_fujitsu_header_update(
    *,
    order_id: str,
    fujitsu_order_id_str: str,
    shipping_address: str,
    address_id: Any,
    payment_method: int,
    delivery_fee: float,
    total_amount: float,
    customer_name: str,
    customer_phone: str,
) -> None:
    """Push header fields onto hd_orders (address / payment / fees / totals)."""
    if not fujitsu_order_id_str or fujitsu_order_id_str.upper() == "SKIPPED":
        return
    fujitsu_order_id = int(fujitsu_order_id_str)
    try:
        addr_id = int(address_id) if address_id is not None else 0
    except (TypeError, ValueError):
        addr_id = 0
    conn = connect_sql()
    cursor = conn.cursor()
    try:
        cursor.execute(
            """
            UPDATE hd_orders
            SET ShippingAddress = ?,
                AddressId = CASE WHEN ? > 0 THEN ? ELSE AddressId END,
                PaymentMethod = ?,
                DeliveryFees = ?,
                TotalValue = ?,
                CustomerName = ?,
                CustomerPhone = ?,
                ModifiedTime = GETDATE(),
                DateModified = GETDATE()
            WHERE OrderId = ?
            """,
            (
                truncate(shipping_address, 1000, "بدون عنوان"),
                addr_id,
                addr_id,
                int(payment_method),
                float(delivery_fee),
                float(total_amount),
                truncate(customer_name, 150, "عميل"),
                truncate(customer_phone, 200, "0"),
                fujitsu_order_id,
            ),
        )
        conn.commit()
        _orders_bridge_update(
            order_id,
            {
                "fujitsu_synced_at": utc_now_iso(),
                "fujitsu_sync_error": None,
            },
        )
        log(f"🏠 header synced for {fujitsu_order_id_str}")
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


def _apply_fujitsu_driver_reassign(
    *,
    order_id: str,
    fujitsu_order_id_str: str,
    driver_name: str,
    current_status_code: int,
) -> bool:
    """Update PilotNo/PilotName without changing StatusCode."""
    name = (driver_name or "").strip()
    if not name or not fujitsu_order_id_str:
        return False
    if fujitsu_order_id_str.upper() == "SKIPPED":
        return False

    fujitsu_order_id = int(fujitsu_order_id_str)
    conn = connect_sql()
    cursor = conn.cursor()
    try:
        pilot_no, pilot_name = resolve_pilot(cursor, name)
        bridged_pilot = int(pilot_no or 0)
        display_name = truncate(pilot_name or name, 150, name)
        if _is_junk_person_name(display_name):
            display_name = truncate(name, 150, STAFF_USER_NAME)

        cursor.execute(
            """
            SELECT ISNULL(PickerNo, 0), ISNULL(PilotNo, 0),
                   LTRIM(RTRIM(ISNULL(PilotName, N'')))
            FROM hd_orders WHERE OrderId = ?
            """,
            (fujitsu_order_id,),
        )
        row = cursor.fetchone()
        if not row:
            return False
        bridged_picker = int(row[0] or 0)
        old_pilot = int(row[1] or 0)
        old_name = str(row[2] or "").strip()

        if old_pilot == bridged_pilot and _names_match(old_name, display_name):
            _remember_bridged_state(
                fujitsu_order_id_str,
                current_status_code,
                bridged_picker,
                bridged_pilot,
            )
            return False

        cursor.execute(
            """
            UPDATE hd_orders
            SET PilotNo = ?,
                PilotName = ?,
                ModifiedTime = GETDATE(),
                DateModified = GETDATE()
            WHERE OrderId = ?
            """,
            (bridged_pilot, display_name, fujitsu_order_id),
        )
        conn.commit()
        _remember_bridged_state(
            fujitsu_order_id_str,
            current_status_code,
            bridged_picker,
            bridged_pilot,
        )
        log(
            f"🛵 driver reassign {fujitsu_order_id_str}: "
            f"{old_name or old_pilot} → {display_name} (#{bridged_pilot})"
        )
        return True
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()


def _process_queue_job(job: dict[str, Any]) -> None:
    job_id = int(job["id"])
    order_id = str(job.get("order_id") or "")
    action = str(job.get("action") or "").strip()
    attempts = int(job.get("attempts") or 0) + 1

    if not order_id or not action:
        _mark_queue_job(
            job_id,
            status="failed",
            attempts=attempts,
            last_error="missing order_id/action",
            processed=True,
        )
        return

    _mark_queue_job(job_id, status="processing", attempts=attempts)
    order = _fetch_order_row(order_id)
    if order is None:
        _mark_queue_job(
            job_id,
            status="failed",
            attempts=attempts,
            last_error="order not found",
            processed=True,
        )
        return

    fujitsu_id = str(order.get("fujitsu_order_id") or "").strip()
    status_raw = str(order.get("status") or "").strip().lower()

    try:
        order_source = str(order.get("order_source") or "").strip().lower()
        if order_source == "external" or fujitsu_id.upper() == "SKIPPED":
            # Walk-in / external cashier orders never go to Fujitsu.
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if not fujitsu_id and status_raw in ("cancelled", "canceled"):
            # Cancelled before it reached the POS (e.g. Reception «تراجع»):
            # nothing to create or cancel on the cashier.
            _mark_queue_job(
                job_id,
                status="done",
                attempts=attempts,
                processed=True,
                last_error="cancelled before Fujitsu push",
            )
            return

        if action == "create":
            if fujitsu_id and fujitsu_id.upper() != "SKIPPED":
                # Already linked — idempotent success (Reserved1 / write-back).
                _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
                return
            sync_one_order(order)
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if not fujitsu_id or fujitsu_id.upper() == "SKIPPED":
            # Not on Fujitsu yet — re-queue create, then retry this job later.
            if action != "create":
                try:
                    supabase.rpc(
                        "enqueue_fujitsu_sync",
                        {"p_order_id": order_id, "p_action": "create"},
                    ).execute()
                except Exception:
                    pass
            raise RuntimeError(
                f"action={action} requires fujitsu_order_id (missing)"
            )

        if action == "update_items":
            if order.get("is_being_edited") is True:
                # Still editing — put back to pending without burning attempts.
                _mark_queue_job(
                    job_id,
                    status="pending",
                    attempts=max(0, attempts - 1),
                    last_error="waiting is_being_edited=false",
                )
                return
            _rebuild_fujitsu_items(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_id,
                customer_no=order.get("fujitsu_customer_no"),
                preparer_name=str(order.get("preparer_name") or ""),
                created_at=order.get("created_at"),
                delivery_fee=float(order.get("delivery_fee") or 0),
            )
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if action == "update_header":
            _apply_fujitsu_header_update(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_id,
                shipping_address=str(order.get("address_details") or ""),
                address_id=order.get("fujitsu_address_id"),
                payment_method=payment_code(order.get("payment_method")),
                delivery_fee=float(order.get("delivery_fee") or 0),
                total_amount=float(order.get("total_amount") or 0),
                customer_name=str(order.get("customer_name") or "عميل"),
                customer_phone=normalize_phone(order.get("customer_phone"))
                or str(order.get("customer_phone") or "0"),
            )
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if action in ("update_status", "cancel"):
            mapped = STATUS_MAP.get(status_raw)
            if mapped is None and action == "cancel":
                mapped = STATUS_CANCELLED
            if mapped is None:
                _mark_queue_job(
                    job_id,
                    status="done",
                    attempts=attempts,
                    processed=True,
                    last_error=f"unmapped status {status_raw}",
                )
                return
            prev = order.get("fujitsu_status_code")
            try:
                prev_i = int(prev) if prev is not None else STATUS_WAITING_PREP
            except (TypeError, ValueError):
                prev_i = STATUS_WAITING_PREP
            cancel_reason = (
                str(order.get("cancellation_reason") or "").strip() or None
            )
            _apply_fujitsu_status(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_id,
                new_status=mapped,
                old_status=prev_i,
                created_at=order.get("created_at"),
                cancel_reason=cancel_reason,
                preparer_name=str(order.get("preparer_name") or ""),
                driver_name=str(order.get("driver_name") or ""),
            )
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if action == "assign_preparer":
            try:
                watermark = (
                    int(order["fujitsu_status_code"])
                    if order.get("fujitsu_status_code") is not None
                    else STATUS_PREPARING
                )
            except (TypeError, ValueError):
                watermark = STATUS_PREPARING
            _apply_fujitsu_preparer_reassign(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_id,
                preparer_name=str(order.get("preparer_name") or ""),
                current_status_code=watermark,
            )
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        if action == "assign_driver":
            try:
                watermark = (
                    int(order["fujitsu_status_code"])
                    if order.get("fujitsu_status_code") is not None
                    else 5  # جارى توصيل الطلب
                )
            except (TypeError, ValueError):
                watermark = 5
            _apply_fujitsu_driver_reassign(
                order_id=order_id,
                fujitsu_order_id_str=fujitsu_id,
                driver_name=str(order.get("driver_name") or ""),
                current_status_code=watermark,
            )
            _mark_queue_job(job_id, status="done", attempts=attempts, processed=True)
            return

        raise RuntimeError(f"unknown action: {action}")
    except Exception as exc:
        err = str(exc)[:1800]
        if attempts >= QUEUE_MAX_ATTEMPTS:
            _mark_queue_job(
                job_id,
                status="failed",
                attempts=attempts,
                last_error=err,
                processed=True,
            )
            log(f"❌ queue job #{job_id} {action} failed permanently: {err}")
        else:
            _mark_queue_job(
                job_id,
                status="pending",
                attempts=attempts,
                last_error=err,
            )
            log(
                f"⚠️ queue job #{job_id} {action} attempt {attempts}/"
                f"{QUEUE_MAX_ATTEMPTS}: {err}"
            )


def process_fujitsu_sync_queue() -> int:
    """Pull pending jobs oldest-first and process one-by-one."""
    global _QUEUE_DISABLED
    if _QUEUE_DISABLED:
        return 0
    try:
        res = (
            supabase.table("fujitsu_sync_queue")
            .select(
                "id, order_id, action, status, attempts, last_error, created_at"
            )
            .eq("status", "pending")
            .order("id")
            .limit(QUEUE_BATCH_SIZE)
            .execute()
        )
    except Exception as exc:
        msg = str(exc).lower()
        if "fujitsu_sync_queue" in msg or "does not exist" in msg:
            _QUEUE_DISABLED = True
            log(
                "⚠️ fujitsu_sync_queue missing — falling back to legacy pollers "
                "until migration 20261201140000_fujitsu_sync_queue.sql is applied"
            )
            return 0
        raise

    jobs = list(res.data or [])
    if not jobs:
        return 0

    # Strict per-order ordering: process jobs sorted by id; within the batch
    # keep order_id groups sequential by not parallelizing.
    log(f"📬 processing {len(jobs)} fujitsu_sync_queue job(s)")
    for job in jobs:
        try:
            _process_queue_job(job)
        except Exception:
            traceback.print_exc()
    return len(jobs)


POS_WRITER_LOCK_PORTS = {"orders": 47811, "promos": 47812, "products": 47813}
_pos_writer_lock_sockets: dict[str, Any] = {}


def acquire_pos_writer_lock(name: str) -> bool:
    """Single POS writer per machine: hold a localhost port for [name].

    The Local Hub takes the same ports, so the hub and a standalone copy of
    this script can never push to Fujitsu at the same time.
    """
    import socket

    if name in _pos_writer_lock_sockets:
        return True
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(("127.0.0.1", POS_WRITER_LOCK_PORTS[name]))
        sock.listen(1)
    except OSError:
        sock.close()
        return False
    _pos_writer_lock_sockets[name] = sock
    return True


def run_live_tick(state: dict[str, Any]) -> None:
    """One round of the live bridge (shared by run_live_loop and the Local Hub)."""
    try:
        now_ts = time.time()
        if now_ts - float(state.get("last_staff_sync") or 0.0) >= (
            STAFF_SYNC_INTERVAL_SECONDS
        ):
            try:
                conn = connect_sql()
                try:
                    cur = conn.cursor()
                    pulled_p, pulled_d, pushed_p, pushed_d = sync_fujitsu_staff(
                        cur
                    )
                    conn.commit()
                    if pulled_p:
                        log(f"👷 synced/updated {pulled_p} Fujitsu preparer(s)")
                    if pulled_d:
                        log(f"🛵 synced/updated {pulled_d} Fujitsu pilot(s)")
                    if pushed_p:
                        log(f"👷 pushed {pushed_p} new preparer(s) → hd_pickers")
                    if pushed_d:
                        log(f"🛵 pushed {pushed_d} new pilot(s) → sal_cashier")
                except Exception:
                    conn.rollback()
                    raise
                finally:
                    conn.close()
            except Exception as exc:
                log(f"⚠️ staff/picker/pilot sync failed: {exc}")
            state["last_staff_sync"] = now_ts

        # Primary path: unified queue (ordered, idempotent).
        try:
            process_fujitsu_sync_queue()
        except Exception:
            traceback.print_exc()

        # Legacy safety nets while queue migrates / for orphaned rows.
        if _QUEUE_DISABLED:
            pending = fetch_pending_orders()
            if pending:
                log(f"Found {len(pending)} order(s) awaiting Fujitsu sync")
            for order in pending:
                try:
                    sync_one_order(order)
                except Exception:
                    traceback.print_exc()
            try:
                sync_edited_fujitsu_items()
            except Exception:
                traceback.print_exc()
            try:
                sync_substitutions()
            except Exception:
                traceback.print_exc()
            try:
                sync_status_and_cancellations()
            except Exception:
                traceback.print_exc()
            try:
                sync_preparer_reassignments()
            except Exception:
                traceback.print_exc()
        else:
            # Light catch-up for rows that never got a queue job.
            try:
                sync_edited_fujitsu_items()
            except Exception:
                traceback.print_exc()
            try:
                sync_substitutions()
            except Exception:
                traceback.print_exc()

        try:
            sync_fujitsu_status_to_supabase()
        except Exception:
            traceback.print_exc()
        # Cashier auto-complete runs in start_cashier_fast_thread()
        # every CASHIER_POLL_SECONDS — do not block it here.
    except Exception as exc:
        log(f"loop error: {exc}")
        traceback.print_exc()


def run_live_loop() -> None:
    log(
        "🚀 sync_orders_to_fujitsu started (Trusty parity + unified queue every "
        f"{POLL_SECONDS}s) → {SQL_SERVER}/{SQL_DATABASE}"
    )
    try:
        _ensure_claimed_invoice_codes_loaded()
    except Exception as exc:
        log(f"⚠️ claimed invoice bootstrap failed: {exc}")
    start_cashier_fast_thread()
    state: dict[str, Any] = {"last_staff_sync": 0.0}
    while True:
        run_live_tick(state)
        time.sleep(POLL_SECONDS)


def main(argv: Optional[list[str]] = None) -> None:
    import argparse

    parser = argparse.ArgumentParser(
        description="مزامنة طلبات التوصيل سفير ماركت ↔ فوجيتسو"
    )
    parser.add_argument(
        "--backfill-orders",
        action="store_true",
        help=(
            "سحب الطلبات المكتملة/الملغية من hd_orders (+ أصنافها) إلى "
            "Supabase ثم الخروج (بدون حلقة المزامنة)."
        ),
    )
    parser.add_argument(
        "--days",
        type=int,
        default=365,
        help=(
            "مع --backfill-orders: عدد الأيام للسحب من CreatedTime/OrderDate "
            "(الافتراضي 365). استخدم 0 لسحب كل التاريخ."
        ),
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=200,
        help="حجم دفعة hd_orders لكل استعلام أثناء التعبئة (افتراضي 200).",
    )
    parser.add_argument(
        "--backfill-invoice-snapshots",
        action="store_true",
        help=(
            "جلب أصناف فواتير الكاشير (sal_invoices_items) للطلبات التي لديها "
            "fujitsu_invoice_code بدون لقطة، ثم الخروج."
        ),
    )
    parser.add_argument(
        "--refresh-invoice-snapshots",
        action="store_true",
        help=(
            "إعادة حساب لقطات فواتير الكاشير (استبعاد الأصناف الملغاة + "
            "صافي سعر العرض) للطلبات خلال آخر --days يوم، ثم الخروج."
        ),
    )
    parser.add_argument(
        "--invoice-limit",
        type=int,
        default=200,
        help="حد أقصى لطلبات --backfill-invoice-snapshots (افتراضي 200).",
    )
    args = parser.parse_args(argv)

    if args.backfill_orders:
        print("=" * 65)
        print("📦 تعبئة الطلبات السابقة من فوجيتسو → سوبابيز")
        print("=" * 65)
        backfill_fujitsu_orders(days=args.days, batch_size=max(1, args.batch_size))
        print("🏁 تعبئة الطلبات انتهت — خروج.")
        return

    if args.backfill_invoice_snapshots or args.refresh_invoice_snapshots:
        print("=" * 65)
        print("🧾 تعبئة لقطات فواتير الكاشير → orders.fujitsu_invoice_items")
        print("=" * 65)
        conn = connect_sql()
        try:
            cur = conn.cursor()
            n = backfill_fujitsu_invoice_snapshots(
                cur,
                limit=max(1, args.invoice_limit),
                refresh_days=(
                    args.days if args.refresh_invoice_snapshots else None
                ),
            )
            print(f"🏁 تم تحديث {n} طلب — خروج.")
        finally:
            try:
                cur.close()
            except Exception:
                pass
            conn.close()
        return

    if not acquire_pos_writer_lock("orders"):
        print(
            "⛔ يوجد بالفعل ناقل طلبات فوجيتسو يعمل على هذا الجهاز "
            "(local_hub أو نسخة أخرى من هذا السكريبت) — خروج لمنع التكرار."
        )
        return
    run_live_loop()


if __name__ == "__main__":
    main()
