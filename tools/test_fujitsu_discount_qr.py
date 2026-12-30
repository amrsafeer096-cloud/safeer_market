"""Create TEST delivery orders in Fujitsu POS and render their cashier QR codes.

Each TEST order carries a different hd_orders header discount so a cashier
lane can show whether scanning the DlvOrd QR applies that discount.

Writes are limited to:
  * advancing the daily order counter in hd_sequence (same logic as
    sync_orders_to_fujitsu.allocate_daily_order_identity)
  * inserting new hd_orders / hd_order_items rows tagged TEST_DISCOUNT_CHECK

The customer, address and product rows are only read.

Usage:
  python tools/test_fujitsu_discount_qr.py          # reuse today's TEST orders if present
  python tools/test_fujitsu_discount_qr.py --new    # always create a fresh set
  python tools/test_fujitsu_discount_qr.py --round2 # CommitPrices=1 tests 4 and 5
"""

from __future__ import annotations

import argparse
import ast
import html
import re
from datetime import date, datetime, timedelta
from pathlib import Path

import pyodbc

HERE = Path(__file__).resolve().parent
BRIDGE_FILE = HERE.parent / "sync_orders_to_fujitsu.py"
OUTPUT_HTML = HERE / "fujitsu_discount_test_qrs.html"

TAG = "TEST_DISCOUNT_CHECK"

# Same constants as sync_orders_to_fujitsu.py.
BRANCH_ID = 101
TERMINAL_NO = 0
ORDER_VERSION = 0
APP_VERSION = "1.0.0.56"
STAFF_USER_ID = 7
DOC_ORDER = 4
STATUS_WAITING_PREP = 2
STATUS_WAITING_PREP_NAME = "فى إنتظار التجهيز"

# Internal Safeer customer that has already been rung up on a POS lane.
PREFERRED_CUSTOMER_NO = 2019143
PREFERRED_ADDRESS_ID = 19164
# A 100 EGP single-piece item, used only as the order's line.
PREFERRED_BARCODE = "6221029500126"

ORDER_SOURCE = 1
COMMIT_PRICES = 0
PILOT_NO = 0
DELIVERY_FEES = 25.00
PAYMENT_METHOD = 1  # cash

TESTS = [
    {
        "n": 1,
        "title": "تجربة 1 — خصم مبلغ ثابت (Type 108 — قيمة 10 ج.م)",
        "discount_type": 108,
        "discount_value": 10.00,
        "discount_no": 0,
    },
    {
        "n": 2,
        "title": "تجربة 2 — خصم حركة جزئي بمبلغ ثابت (Type 105 — قيمة 10 ج.م)",
        "discount_type": 105,
        "discount_value": 10.00,
        "discount_no": 0,
    },
    {
        "n": 3,
        "title": "تجربة 3 — خصم نسبة على إجمالي الحركة (Type 104 — قيمة 10%)",
        "discount_type": 104,
        "discount_value": 10.00,
        "discount_no": 0,
    },
]

ROUND2_TESTS = [
    {
        "n": 4,
        "title": "تجربة 4 — CommitPrices = 1 + خصم على إجمالي الطلب (Type 108 — قيمة 10 ج.م)",
        "discount_type": 108,
        "discount_value": 10.00,
        "discount_no": 0,
        "commit_prices": 1,
    },
    {
        "n": 5,
        "title": "تجربة 5 — CommitPrices = 1 + خصم على الصنف (Type 102 — قيمة 10 ج.م)",
        "discount_type": 0,
        "discount_value": 0.00,
        "discount_no": 0,
        "commit_prices": 1,
        # 102 = fixed item discount; hd_order_items.DiscountValue stores EGP.
        "line_discount_type": 102,
        "line_discount_value": 10.00,
    },
]

REMINDER = (
    "امسح الكود ← اضرب صنف واحد بـ 100 ج.م ← اضغط الإجمالي وشوف الخصم نزل "
    "ولا لأ ← اعمل إلغاء/Void للسلة بدون قفل الفاتورة"
)


# ---------------------------------------------------------------- database


def connection_string() -> str:
    """Read the SQL settings from the bridge file without importing it."""
    tree = ast.parse(BRIDGE_FILE.read_text(encoding="utf-8"))
    cfg: dict[str, str] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and isinstance(node.value, ast.Constant):
            for target in node.targets:
                if isinstance(target, ast.Name) and target.id.startswith("SQL_"):
                    cfg[target.id] = str(node.value.value)
    return (
        "DRIVER={ODBC Driver 18 for SQL Server};"
        f"SERVER={cfg['SQL_SERVER']};DATABASE={cfg['SQL_DATABASE']};"
        f"UID={cfg['SQL_USER']};PWD={cfg['SQL_PASSWORD']};TrustServerCertificate=yes;"
    )


_FORBIDDEN = re.compile(r"\b(DROP|DELETE|TRUNCATE|ALTER|MERGE|EXEC|EXECUTE)\b", re.I)
_WRITE_TARGET = re.compile(r"\b(?:INSERT\s+INTO|UPDATE)\s+(\w+)", re.I)
_ALLOWED_WRITES = {"hd_sequence", "hd_orders", "hd_order_items"}


def run(cursor, sql: str, params: tuple = ()):
    """Execute a statement after checking it only touches allowed tables."""
    if _FORBIDDEN.search(sql):
        raise RuntimeError("Refusing forbidden SQL statement")
    for match in _WRITE_TARGET.finditer(sql):
        table = match.group(1).lower()
        if table not in _ALLOWED_WRITES:
            raise RuntimeError(f"Refusing write to {table}")
        if match.group(0).upper().startswith("UPDATE") and table != "hd_sequence":
            raise RuntimeError(f"Refusing UPDATE on {table}")
    cursor.execute(sql, params)
    return cursor


def working_date(cursor) -> date:
    run(
        cursor,
        "SELECT TOP 1 TRY_CAST(setting_value AS int) FROM hd_settings "
        "WHERE setting_name = N'order processing shift hours'",
    )
    row = cursor.fetchone()
    shift = abs(int(row[0])) if row and row[0] is not None else 0
    run(cursor, "SELECT CONVERT(date, DATEADD(hh, ?, GETDATE()))", (-shift,))
    value = cursor.fetchone()[0]
    return value.date() if isinstance(value, datetime) else value


def allocate_daily_order_identity(cursor) -> tuple[int, int, date]:
    """Same allocation as sync_orders_to_fujitsu.allocate_daily_order_identity."""
    working = working_date(cursor)
    run(
        cursor,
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
    run(
        cursor,
        """
        SELECT ISNULL(MAX(OrderNo), 0)
        FROM hd_orders WITH (UPDLOCK, HOLDLOCK)
        WHERE CAST(OrderDate AS DATE) = ?
        """,
        (working,),
    )
    max_existing = int((cursor.fetchone() or [0])[0] or 0)
    run(
        cursor,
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
        run(cursor, "SELECT 1 FROM hd_orders WHERE OrderId = ?", (order_id,))
        if cursor.fetchone() is None:
            run(
                cursor,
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
    raise RuntimeError(f"Could not allocate unique OrderId for OrderDate={working}")


def pick_customer(cursor) -> dict:
    run(
        cursor,
        """
        SELECT c.CustomerNo, a.AddressId, c.ArabicName,
               COALESCE(NULLIF(c.Mobile, ''), NULLIF(c.Phone1, ''), '0'),
               COALESCE(NULLIF(a.FullAddress, N''), a.StreetAddress, N'بدون عنوان')
        FROM Customers c WITH (NOLOCK)
        JOIN CustomerAddresses a WITH (NOLOCK) ON a.CustomerNo = c.CustomerNo
        WHERE c.CustomerNo = ? AND a.AddressId = ?
          AND ISNULL(c.IsDisabled, 0) = 0 AND ISNULL(a.IsDisabled, 0) = 0
        """,
        (PREFERRED_CUSTOMER_NO, PREFERRED_ADDRESS_ID),
    )
    row = cursor.fetchone()
    if row is None:
        run(
            cursor,
            """
            SELECT TOP 1 o.CustomerNo, o.AddressId, c.ArabicName,
                   o.CustomerPhone, o.ShippingAddress
            FROM hd_orders o WITH (NOLOCK)
            JOIN Customers c WITH (NOLOCK) ON c.CustomerNo = o.CustomerNo
            JOIN CustomerAddresses a WITH (NOLOCK)
              ON a.AddressId = o.AddressId AND a.CustomerNo = o.CustomerNo
            WHERE ISNULL(c.IsDisabled, 0) = 0 AND ISNULL(a.IsDisabled, 0) = 0
              AND ISNULL(c.IsDeliveryAgent, 0) = 0
            ORDER BY o.CreatedTime DESC
            """,
        )
        row = cursor.fetchone()
    if row is None:
        raise RuntimeError("No valid CustomerNo / AddressId found")
    return {
        "customer_no": int(row[0]),
        "address_id": int(row[1]),
        "name": str(row[2] or "عميل").strip(),
        "phone": str(row[3] or "0").strip(),
        "address": str(row[4] or "بدون عنوان").strip(),
    }


def pick_item(cursor) -> dict:
    columns = """
        LTRIM(RTRIM(CAST(v.ItemEan AS NVARCHAR(50)))),
        LTRIM(RTRIM(CAST(v.Barcode AS NVARCHAR(50)))),
        v.AName, v.RetailPrice, v.Unit, ISNULL(v.Pieces, 1),
        CAST(ISNULL(v.ItemClass, 0) AS INT), ISNULL(v.ItemClassName, N''),
        CAST(ISNULL(v.ItemSection, 0) AS INT), ISNULL(v.ItemSectionName, N''),
        CAST(ISNULL(v.ItemGroup, 0) AS INT), ISNULL(v.ItemGroupName, N''),
        CAST(ISNULL(v.Department, 0) AS INT), ISNULL(v.DepartmentName, N'')
    """
    no_promo = """
        NOT EXISTS (
            SELECT 1 FROM pos_promotion_items p WITH (NOLOCK)
            WHERE p.barcode = v.Barcode AND GETDATE() BETWEEN p.sdate AND p.edate
        )
    """
    run(
        cursor,
        f"SELECT TOP 1 {columns} FROM dbo.v_hd_items v "
        f"WHERE v.Barcode = ? AND v.RetailPrice = 100 AND ISNULL(v.NotForSale, 0) = 0 "
        f"AND {no_promo}",
        (PREFERRED_BARCODE,),
    )
    row = cursor.fetchone()
    if row is None:
        run(
            cursor,
            f"SELECT TOP 1 {columns} FROM dbo.v_hd_items v "
            f"WHERE v.RetailPrice = 100 AND v.Unit = 1001 AND ISNULL(v.Pieces, 1) = 1 "
            f"AND ISNULL(v.NotForSale, 0) = 0 AND {no_promo} ORDER BY v.Barcode",
        )
        row = cursor.fetchone()
    if row is None:
        raise RuntimeError("No 100 EGP item found")
    keys = (
        "itemean", "barcode", "name", "retail", "unit", "pieces",
        "class_id", "class_name", "section_id", "section_name",
        "group_id", "group_name", "department_id", "department_name",
    )
    item = dict(zip(keys, row))
    run(
        cursor,
        "SELECT TOP 1 ISNULL(costprice, 0) FROM sys_item_units WITH (NOLOCK) "
        "WHERE barcode = ?",
        (item["barcode"],),
    )
    cost = cursor.fetchone()
    item["cost"] = float(cost[0] or 0) if cost else 0.0
    item["retail"] = float(item["retail"])
    item["unit"] = int(item["unit"] or 1001)
    item["pieces"] = int(item["pieces"] or 1)
    return item


def insert_test_order(cursor, test: dict, customer: dict, item: dict) -> int:
    order_id, order_no, working = allocate_daily_order_identity(cursor)
    order_day = datetime(working.year, working.month, working.day)
    now = datetime.now()
    line_discount = float(test.get("line_discount_value", 0.0))
    line_type = int(test.get("line_discount_type", 0))
    merchandise = item["retail"] - line_discount
    total = merchandise - test["discount_value"] + DELIVERY_FEES
    commit_prices = int(test.get("commit_prices", COMMIT_PRICES))
    commit_until = (
        order_day + timedelta(days=1, hours=23, minutes=59, seconds=59)
        if commit_prices
        else None
    )
    notes = f"{TAG} #{test['n']}"

    run(
        cursor,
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
            DateCreated, DateModified, Reserved1, CustomerNotes, Notes,
            CommitPricesDateTo
        ) VALUES (
            ?, ?, ?, ?, ?, ?,
            ?, ?, 0, ?, 0,
            ?, ?, ?, ?, 0,
            0, 0, N'',
            0, 0,
            ?, ?, ?, ?,
            1, ?, ?, ?, NULL,
            ?, ?, 0, ?,
            ?, ?, ?, ?,
            1, N'القاهرة', 1, N'مدينة نصر', 2, N'الحى السابع',
            1, 0, 0, 0, ?,
            ?, 0, 0, 0, 0,
            GETDATE(), GETDATE(), ?, ?, ?,
            ?
        )
        """,
        (
            order_id, ORDER_VERSION, order_day, order_no, TERMINAL_NO, BRANCH_ID,
            STATUS_WAITING_PREP, STATUS_WAITING_PREP_NAME, now,
            STAFF_USER_ID, TAG, now, now,
            customer["customer_no"],
            f"{TAG} {customer['name']}"[:150],
            customer["phone"][:200],
            customer["address"][:1000],
            test["discount_value"], test["discount_no"], test["discount_type"],
            PAYMENT_METHOD, DELIVERY_FEES, total,
            ORDER_SOURCE, now, now, customer["address_id"],
            commit_prices,
            APP_VERSION,
            f"{TAG}_{test['n']}", notes, notes,
            commit_until,
        ),
    )

    run(
        cursor,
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
            ?, ?, ?, 0, 0, 2080,
            ?, ?, ?, 0,
            1, 1, ?, ?,
            ?, ?, 0, 0,
            0, ?, NULL,
            ?, ?, ?, 0, 0, N'',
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
            int(f"{order_id}0000"), ORDER_VERSION, order_id, ORDER_VERSION,
            order_day, order_no, TERMINAL_NO,
            str(item["itemean"])[:20], str(item["barcode"])[:20],
            str(item["name"] or "صنف").strip()[:150],
            item["retail"], item["cost"],
            line_discount, merchandise,
            line_type,
            item["unit"], item["pieces"], STAFF_USER_ID,
            customer["customer_no"],
            item["class_id"], str(item["class_name"]).strip()[:100],
            item["section_id"], str(item["section_name"]).strip()[:100],
            item["group_id"], str(item["group_name"]).strip()[:100],
            item["department_id"], str(item["department_name"]).strip()[:100],
            notes, notes,
            now, now,
        ),
    )
    return order_id


def existing_test_orders(cursor, tests: list[dict] = TESTS) -> dict[int, int]:
    working = working_date(cursor)
    found: dict[int, int] = {}
    for test in tests:
        run(
            cursor,
            """
            SELECT TOP 1 OrderId FROM hd_orders WITH (NOLOCK)
            WHERE OrderDate = ? AND Reserved1 = ? AND StatusCode < 200
            ORDER BY CreatedTime DESC
            """,
            (datetime(working.year, working.month, working.day), f"{TAG}_{test['n']}"),
        )
        row = cursor.fetchone()
        if row:
            found[test["n"]] = int(row[0])
    return found


def load_test_order(cursor, order_id: int) -> dict:
    run(
        cursor,
        """
        SELECT o.OrderId, o.CustomerNo, o.AddressId, o.OrderSource, o.CommitPrices,
               o.DeliveryFees, o.DiscountType, o.DiscountValue, o.DiscountNo,
               o.IsFirstOrder, o.TotalValue, i.Barcode, i.ItemName,
               o.CommitPricesDateTo, i.DiscountType, i.DiscountValue, i.TotalValue
        FROM hd_orders o
        LEFT JOIN hd_order_items i ON i.OrderId = o.OrderId AND i.OrderLineNo = 0
        WHERE o.OrderId = ?
        """,
        (order_id,),
    )
    r = cursor.fetchone()
    return {
        "order_id": int(r[0]),
        "customer_no": int(r[1]),
        "address_id": int(r[2]),
        "order_source": int(r[3]),
        "commit_prices": int(r[4]),
        "delivery_fees": float(r[5]),
        "discount_type": int(r[6]),
        "discount_value": float(r[7]),
        "discount_no": int(r[8]),
        "is_first_order": int(r[9]),
        "total": float(r[10]),
        "barcode": str(r[11] or "").strip(),
        "item_name": str(r[12] or "").strip(),
        "commit_until": r[13],
        "line_discount_type": int(r[14] or 0),
        "line_discount_value": float(r[15] or 0),
        "line_total": float(r[16] or 0),
    }


def build_qr(order: dict) -> str:
    """Same format as PrepReceipt.cashierQrPayload in prep_receipt.dart."""
    return (
        f"DlvOrd,001,01,{order['order_id']},{order['order_source']},"
        f"{order['commit_prices']},{order['customer_no']},{order['address_id']},"
        f"{PILOT_NO},{order['delivery_fees']:.2f}"
    )


# ---------------------------------------------------------------- QR code
# Minimal QR encoder: byte mode, error correction level M, versions 1-6.

# version -> (total codewords, ecc codewords per block, blocks, alignment center)
_QR_M = {
    1: (26, 10, 1, 0),
    2: (44, 16, 1, 18),
    3: (70, 26, 1, 22),
    4: (100, 18, 2, 26),
    5: (134, 24, 2, 30),
    6: (172, 16, 4, 34),
}


def _gf_mul(a: int, b: int) -> int:
    result = 0
    while b:
        if b & 1:
            result ^= a
        a <<= 1
        if a & 0x100:
            a ^= 0x11D
        b >>= 1
    return result


def _rs_ecc(data: list[int], degree: int) -> list[int]:
    gen = [0] * (degree - 1) + [1]
    root = 1
    for _ in range(degree):
        for j in range(degree):
            gen[j] = _gf_mul(gen[j], root)
            if j + 1 < degree:
                gen[j] ^= gen[j + 1]
        root = _gf_mul(root, 2)
    rem = [0] * degree
    for byte in data:
        factor = byte ^ rem.pop(0)
        rem.append(0)
        for j in range(degree):
            rem[j] ^= _gf_mul(gen[j], factor)
    return rem


def _qr_codewords(payload: bytes) -> tuple[int, list[int]]:
    for version, (total, ecc, blocks, _) in _QR_M.items():
        capacity = total - ecc * blocks
        if len(payload) + 2 <= capacity:
            break
    else:
        raise ValueError("QR payload too long")

    bits: list[int] = []

    def put(value: int, width: int) -> None:
        bits.extend((value >> i) & 1 for i in reversed(range(width)))

    put(0b0100, 4)
    put(len(payload), 8)
    for byte in payload:
        put(byte, 8)
    put(0, min(4, capacity * 8 - len(bits)))
    put(0, -len(bits) % 8)
    data = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    pad = 0xEC
    while len(data) < capacity:
        data.append(pad)
        pad ^= 0xEC ^ 0x11

    size = capacity // blocks
    chunks = [data[i * size:(i + 1) * size] for i in range(blocks)]
    eccs = [_rs_ecc(chunk, ecc) for chunk in chunks]
    out = [chunk[i] for i in range(size) for chunk in chunks]
    out += [chunk[i] for i in range(ecc) for chunk in eccs]
    return version, out


_MASKS = (
    lambda r, c: (r + c) % 2 == 0,
    lambda r, c: r % 2 == 0,
    lambda r, c: c % 3 == 0,
    lambda r, c: (r + c) % 3 == 0,
    lambda r, c: (r // 2 + c // 3) % 2 == 0,
    lambda r, c: (r * c) % 2 + (r * c) % 3 == 0,
    lambda r, c: ((r * c) % 2 + (r * c) % 3) % 2 == 0,
    lambda r, c: ((r + c) % 2 + (r * c) % 3) % 2 == 0,
)


def _penalty(m: list[list[bool]]) -> int:
    n = len(m)
    score = 0
    lines = [row for row in m] + [[m[r][c] for r in range(n)] for c in range(n)]
    pattern_a = "10111010000"
    pattern_b = "00001011101"
    for line in lines:
        run_len = 1
        for i in range(1, n + 1):
            if i < n and line[i] == line[i - 1]:
                run_len += 1
                continue
            if run_len >= 5:
                score += run_len - 2
            run_len = 1
        text = "".join("1" if v else "0" for v in line)
        for i in range(n - 10):
            if text[i:i + 11] in (pattern_a, pattern_b):
                score += 40
    for r in range(n - 1):
        for c in range(n - 1):
            if m[r][c] == m[r][c + 1] == m[r + 1][c] == m[r + 1][c + 1]:
                score += 3
    dark = sum(sum(row) for row in m)
    score += abs(dark * 20 - n * n * 10) // (n * n) * 10
    return score


def qr_matrix(text: str, mask: int | None = None) -> list[list[bool]]:
    version, codewords = _qr_codewords(text.encode("utf-8"))
    n = version * 4 + 17
    grid = [[False] * n for _ in range(n)]
    fixed = [[False] * n for _ in range(n)]

    def place(r: int, c: int, dark: bool) -> None:
        grid[r][c] = dark
        fixed[r][c] = True

    for i in range(n):
        place(6, i, i % 2 == 0)
        place(i, 6, i % 2 == 0)

    for cr, cc in ((3, 3), (3, n - 4), (n - 4, 3)):
        for dr in range(-4, 5):
            for dc in range(-4, 5):
                r, c = cr + dr, cc + dc
                if 0 <= r < n and 0 <= c < n:
                    place(r, c, max(abs(dr), abs(dc)) not in (2, 4))

    center = _QR_M[version][3]
    if center:
        for dr in range(-2, 3):
            for dc in range(-2, 3):
                place(center + dr, center + dc, max(abs(dr), abs(dc)) != 1)

    def draw_format(target: list[list[bool]], m: int) -> None:
        data = m  # level M has format bits 00
        rem = data
        for _ in range(10):
            rem = (rem << 1) ^ ((rem >> 9) * 0x537)
        fmt = ((data << 10) | rem) ^ 0x5412

        def bit(i: int) -> bool:
            return bool((fmt >> i) & 1)

        for i in range(6):
            target[i][8] = bit(i)
        target[7][8] = bit(6)
        target[8][8] = bit(7)
        target[8][7] = bit(8)
        for i in range(9, 15):
            target[8][14 - i] = bit(i)
        for i in range(8):
            target[8][n - 1 - i] = bit(i)
        for i in range(8, 15):
            target[n - 15 + i][8] = bit(i)
        target[n - 8][8] = True

    for i in range(9):
        fixed[8][i] = fixed[i][8] = True
    for i in range(8):
        fixed[8][n - 1 - i] = fixed[n - 1 - i][8] = True

    idx = 0
    right = n - 1
    while right >= 1:
        if right == 6:
            right = 5
        upward = ((right + 1) & 2) == 0
        for k in range(n):
            r = n - 1 - k if upward else k
            for c in (right, right - 1):
                if not fixed[r][c] and idx < len(codewords) * 8:
                    grid[r][c] = bool((codewords[idx >> 3] >> (7 - (idx & 7))) & 1)
                    idx += 1
        right -= 2

    best, best_score = None, None
    for m in range(8) if mask is None else (mask,):
        fn = _MASKS[m]
        cand = [
            [grid[r][c] ^ (not fixed[r][c] and fn(r, c)) for c in range(n)]
            for r in range(n)
        ]
        draw_format(cand, m)
        score = _penalty(cand)
        if best_score is None or score < best_score:
            best, best_score = cand, score
    return best


def qr_svg(text: str, quiet: int = 6) -> str:
    m = qr_matrix(text)
    n = len(m)
    size = n + quiet * 2
    path = "".join(
        f"M{c + quiet},{r + quiet}h1v1h-1z"
        for r in range(n)
        for c in range(n)
        if m[r][c]
    )
    return (
        f'<svg class="qr" xmlns="http://www.w3.org/2000/svg" '
        f'viewBox="0 0 {size} {size}" shape-rendering="crispEdges" role="img" '
        f'aria-label="{html.escape(text)}">'
        f'<rect width="{size}" height="{size}" fill="#fff"/>'
        f'<path d="{path}" fill="#000"/></svg>'
    )


# ---------------------------------------------------------------- HTML


def render_html(cases: list[dict]) -> str:
    cards = []
    for case in cases:
        e = html.escape
        qr = case["qr"]
        extra = ""
        reminder = REMINDER
        if case["commit_prices"]:
            until = case["commit_until"]
            until_txt = until.strftime("%Y-%m-%d %H:%M") if until else "-"
            extra = (
                f"<dt>CommitPrices</dt><dd>{case['commit_prices']}</dd>"
                f"<dt>CommitPricesDateTo</dt><dd>{until_txt}</dd>"
                f"<dt>Line DiscountType</dt><dd>{case['line_discount_type']}</dd>"
                f"<dt>Line DiscountValue</dt><dd>{case['line_discount_value']:.2f}</dd>"
                f"<dt>Line TotalValue</dt><dd>{case['line_total']:.2f}</dd>"
            )
            reminder = REMINDER.replace(
                "اضرب صنف واحد بـ 100 ج.م",
                f"اضرب الصنف {case['barcode']} بـ 100 ج.م",
            )
        cards.append(
            f"""
<section class="card">
  <h2>{e(case['title'])}</h2>
  {qr_svg(qr)}
  <dl>
    <dt>OrderId</dt><dd>{case['order_id']}</dd>
    <dt>DiscountType</dt><dd>{case['discount_type']}</dd>
    <dt>DiscountValue</dt><dd>{case['discount_value']:.2f}</dd>
    <dt>DiscountNo</dt><dd>{case['discount_no']}</dd>
    <dt>IsFirstOrder</dt><dd>{case['is_first_order']}</dd>
    <dt>DeliveryFees</dt><dd>{case['delivery_fees']:.2f}</dd>
    <dt>TotalValue</dt><dd>{case['total']:.2f}</dd>
    {extra}
  </dl>
  <code class="payload">{e(qr)}</code>
  <p class="item">الصنف المسجل في الطلب: {e(case['item_name'])}
    <bdi dir="ltr">{e(case['barcode'])}</bdi></p>
  <p class="reminder">{e(reminder)}</p>
</section>"""
        )
    stamp = datetime.now().strftime("%Y-%m-%d %H:%M")
    return f"""<!doctype html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fujitsu discount test QR codes</title>
<style>
  * {{ box-sizing: border-box; }}
  html, body {{ margin: 0; background: #fff; color: #000; }}
  body {{ font-family: "Segoe UI", Tahoma, Arial, sans-serif; padding: 16px; }}
  h1 {{ font-size: 22px; text-align: center; margin: 0 0 4px; }}
  .meta {{ text-align: center; font-size: 13px; margin: 0 0 16px; }}
  .grid {{ display: grid; gap: 24px; grid-template-columns: repeat(auto-fit, minmax(320px, 1fr)); max-width: 1400px; margin: 0 auto; }}
  .card {{ border: 2px solid #000; border-radius: 8px; padding: 16px; text-align: center; break-inside: avoid; page-break-inside: avoid; }}
  h2 {{ font-size: 19px; margin: 0 0 8px; line-height: 1.5; }}
  .qr {{ display: block; width: 100%; max-width: 380px; height: auto; margin: 0 auto 8px; background: #fff; }}
  dl {{ direction: ltr; display: grid; grid-template-columns: auto 1fr; gap: 4px 12px; margin: 0 auto 10px; max-width: 320px; text-align: left; font-size: 15px; }}
  dt {{ font-weight: 600; }}
  dd {{ margin: 0; font-family: Consolas, monospace; }}
  .payload {{ direction: ltr; display: block; font-family: Consolas, monospace; font-size: 14px; word-break: break-all; border: 1px dashed #000; padding: 8px; margin-bottom: 10px; }}
  .item {{ font-size: 14px; margin: 0 0 10px; }}
  .reminder {{ font-size: 15px; font-weight: 700; line-height: 1.7; margin: 0; }}
  @media print {{
    body {{ padding: 0; }}
    .grid {{ display: block; }}
    .card {{ margin-bottom: 16px; }}
    .qr {{ max-width: 70mm; }}
  }}
</style>
</head>
<body>
<h1>اختبار خصم الفاتورة على كاشير فوجيتسو</h1>
<p class="meta" dir="ltr">{TAG} · {stamp}</p>
<main class="grid">{''.join(cards)}
</main>
</body>
</html>
"""


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--new", action="store_true", help="create a fresh set of TEST orders")
    parser.add_argument("--round2", action="store_true", help="run the CommitPrices=1 tests")
    args = parser.parse_args()
    tests = ROUND2_TESTS if args.round2 else TESTS

    conn = pyodbc.connect(connection_string(), autocommit=False, timeout=15)
    cursor = conn.cursor()
    try:
        ids = {} if args.new else existing_test_orders(cursor, tests)
        if len(ids) == len(tests):
            print("Reusing today's existing TEST orders (pass --new for a fresh set).")
        else:
            customer = pick_customer(cursor)
            item = pick_item(cursor)
            if args.round2:
                if (customer["customer_no"], customer["address_id"]) != (
                    PREFERRED_CUSTOMER_NO, PREFERRED_ADDRESS_ID
                ):
                    raise RuntimeError("Internal test customer is not available")
                if item["barcode"] != PREFERRED_BARCODE:
                    raise RuntimeError(f"Test item {PREFERRED_BARCODE} is not available")
            ids = {}
            for test in tests:
                ids[test["n"]] = insert_test_order(cursor, test, customer, item)
                conn.commit()
                print(f"Created TEST order {ids[test['n']]}")
        shown = [(test, ids[test["n"]]) for test in tests]
        if args.round2:
            previous = existing_test_orders(cursor, TESTS)
            shown += [(test, previous[test["n"]]) for test in TESTS if test["n"] in previous]
        cases = []
        for test, order_id in shown:
            order = load_test_order(cursor, order_id)
            order["title"] = test["title"]
            order["qr"] = build_qr(order)
            cases.append(order)
        conn.rollback()
    except Exception:
        conn.rollback()
        raise
    finally:
        cursor.close()
        conn.close()

    OUTPUT_HTML.write_text(render_html(cases), encoding="utf-8")
    for case in cases:
        print(
            f"{case['order_id']}  DiscountType={case['discount_type']}  "
            f"DiscountValue={case['discount_value']:.2f}  "
            f"DiscountNo={case['discount_no']}  QR={case['qr']}"
        )
    print(f"HTML: {OUTPUT_HTML}")


if __name__ == "__main__":
    main()
