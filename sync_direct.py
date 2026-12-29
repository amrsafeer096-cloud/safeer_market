import argparse
import hashlib
import json
import math
import pyodbc
import re
import time
from datetime import datetime

import httpx
from postgrest.exceptions import APIError
from supabase import Client, ClientOptions, create_client

# ==========================================
# 1. إعدادات سوبابيز
# ==========================================
SUPABASE_URL = "https://jugdxfhmjakmzjvfltjv.supabase.co"
SUPABASE_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp1Z2R4ZmhtamFrbXpqdmZsdGp2Iiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc5MDg1ODQ4MiwiZXhwIjoyMTA2NDM0NDgyfQ.mYevkOHQRX0dYIl73LMm8XI37yd5_i5paUU23uhpUVE"
_HTTP_TIMEOUT = httpx.Timeout(connect=15.0, read=60.0, write=60.0, pool=15.0)
_RETRY_DELAYS = (2, 5, 10, 20, 30)
_TRANSIENT_HTTP = {408, 429, 500, 502, 503, 504, 520, 521, 522, 523, 524}
_FULL_SYNC_EVERY_SEC = 30 * 60
_http_client: httpx.Client | None = None
supabase: Client

# Last successfully uploaded product / supplier fingerprints. Updated only
# after the matching upsert batch succeeds.
_product_fingerprints: dict[str, str] = {}
_supplier_fingerprints: dict[int, str] = {}
_last_full_sync_at: float | None = None


def _new_http_client() -> httpx.Client:
    """HTTP/1.1 client. Cloudflare HTTP/2 resets are what drop large upserts."""
    return httpx.Client(
        http2=False,
        timeout=_HTTP_TIMEOUT,
        follow_redirects=True,
    )


def reset_supabase_client() -> Client:
    """Close any broken HTTP session and open a fresh Supabase client."""
    global supabase, _http_client
    old_http = _http_client
    try:
        if "supabase" in globals() and supabase is not None:
            supabase.postgrest.session.close()
    except Exception:
        pass
    if old_http is not None:
        try:
            old_http.close()
        except Exception:
            pass
    _http_client = _new_http_client()
    supabase = create_client(
        SUPABASE_URL,
        SUPABASE_KEY,
        options=ClientOptions(httpx_client=_http_client),
    )
    return supabase


def _error_blob(exc: BaseException) -> str:
    parts = [str(exc)]
    if isinstance(exc, APIError):
        parts.extend(
            str(value)
            for value in (exc.code, exc.message, exc.hint, exc.details)
            if value is not None
        )
    return "\n".join(parts)


def _http_status(exc: BaseException) -> int | None:
    if isinstance(exc, APIError) and exc.code is not None:
        try:
            return int(str(exc.code).strip())
        except (TypeError, ValueError):
            pass
    blob = _error_blob(exc)
    for code in sorted(_TRANSIENT_HTTP, reverse=True):
        if f"HTTP {code}" in blob or f"| {code}" in blob or f" {code}:" in blob:
            return code
    return None


def _looks_like_html(text: str) -> bool:
    lowered = text.lower()
    return "<html" in lowered or "<!doctype html" in lowered or "<title>" in lowered


def is_transient_error(exc: BaseException) -> bool:
    if isinstance(
        exc,
        (
            httpx.RemoteProtocolError,
            httpx.ConnectError,
            httpx.ReadTimeout,
            httpx.WriteTimeout,
            httpx.PoolTimeout,
            httpx.NetworkError,
            ConnectionError,
            TimeoutError,
        ),
    ):
        return True
    status = _http_status(exc)
    if status in _TRANSIENT_HTTP:
        return True
    if isinstance(exc, APIError) and _looks_like_html(_error_blob(exc)):
        return True
    return False


def transient_error_message(exc: BaseException, *, retry_in: int | None = None) -> str:
    """One-line Arabic summary. Never includes a Cloudflare HTML body."""
    status = _http_status(exc)
    if status == 521:
        detail = "HTTP 521 — السيرفر غير متاح مؤقتاً"
    elif status in _TRANSIENT_HTTP:
        detail = f"HTTP {status} — الخدمة غير متاحة مؤقتاً"
    elif isinstance(exc, httpx.RemoteProtocolError) or "StreamReset" in str(exc):
        detail = "انقطع اتصال HTTP مؤقتاً"
    elif is_transient_error(exc):
        detail = "انقطع الاتصال مؤقتاً"
    else:
        detail = "خطأ أثناء المزامنة"
    suffix = (
        f" — إعادة المحاولة بعد {retry_in} ثانية..."
        if retry_in is not None
        else ""
    )
    if is_transient_error(exc):
        return f"⚠️ خطأ مؤقت من سوبابيز ({detail}){suffix}"
    short = " ".join(str(exc).split())
    if _looks_like_html(short) or len(short) > 180:
        short = short[:180].rstrip() + "…"
    return f"❌ حصل خطأ أثناء المزامنة: {short}"


def execute_with_retry(fn, *, label: str, max_retries: int = 5):
    """Run one Supabase call, recreating the client after a transient failure."""
    attempts = max(1, int(max_retries))
    last_exc: BaseException | None = None
    for attempt in range(1, attempts + 1):
        try:
            return fn()
        except Exception as exc:
            last_exc = exc
            if not is_transient_error(exc) or attempt >= attempts:
                raise
            delay = _RETRY_DELAYS[min(attempt - 1, len(_RETRY_DELAYS) - 1)]
            print(
                f"⚠️ إعادة محاولة {label} (محاولة {attempt + 1}/{attempts}) "
                f"بعد {delay} ثوانٍ..."
            )
            reset_supabase_client()
            time.sleep(delay)
    if last_exc is not None:
        raise last_exc
    raise RuntimeError(f"retry failed: {label}")


def _row_fingerprint(row: dict) -> str:
    payload = json.dumps(row, sort_keys=True, ensure_ascii=False, default=str)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def _needs_full_sync(*, force_full: bool) -> bool:
    if force_full or _last_full_sync_at is None or not _product_fingerprints:
        return True
    return (time.monotonic() - _last_full_sync_at) >= _FULL_SYNC_EVERY_SEC


reset_supabase_client()

# ==========================================
# 2. إعدادات سيستم المحل (فوجيتسو)
# ==========================================
SQL_SERVER = "40.40.40.2"
SQL_DATABASE = "retail"
SQL_USER = "sa"
SQL_PASSWORD = "retipr"

connection_string = f"DRIVER={{ODBC Driver 18 for SQL Server}};SERVER={SQL_SERVER};DATABASE={SQL_DATABASE};UID={SQL_USER};PWD={SQL_PASSWORD};TrustServerCertificate=yes;"

VALID_APP_SUBCATEGORIES = {
    'جبن تترباك و مثلثات و كوب', 'اجبان معبأ ولبنة و كريمة وسمنة', 'أجبان وزن',
    'جبن موزاريلا', 'زبادي وارز باللبن', 'البان طويلة الاجل', 'زبدة معبأ', 'بيض مغلف',
    'شيكولاتة', 'بسكويت', 'حلويات', 'مقرمشات و محمصات', 'تسالي و مكسرات وزن',
    'حلاوة وزبدة', 'ياميش رمضان', 'مياه ومشروبات و عصائر و ايس كريم', 'مشروبات',
    'عصائر', 'عصائر بودر', 'دواجن مجمدة ومصنعات دوراجن', 'لحوم مجمدة', 'مصنعات لحوم',
    'أسماك مجمدة', 'اسماك مدخنة', 'خضروات وفاكهه مجمدة', 'معجنات مجمدة',
    'مخبوزات', 'باتيه و وتش', 'كورن فليكس و موسلي وشوفان', 'مكرونه', 'ارز',
    'بقوليات وعطارة وبقسماط معبأة', 'شوربات ومرقات و خلطات', 'زيوت', 'سمن',
    'سكر ودقيق', 'معلبات', 'مشهيات', 'زيتون ومخللات', 'زيتون ومخلل معبأ',
    'عطارة وزن', 'علافة وزن', 'مستلزمات حلويات وبودر', 'سلاطات أنواع وزن',
    'مساحيق ومنعمات', 'صابون سائل ومزيلات بقع', 'كلور ومطهرات', 'ملمعات',
    'مبيدات ومعطرات', 'مناديل و ورق تواليت', 'سلك وليف', 'أسفنج و سلك',
    'مسلكات بلوعات', 'بخور', 'شامبو وبلسم', 'شاور جل وهاند ووش', 'صابون',
    'برفانات ومزيلات عرق', 'كريمات وسيرم', 'مستلزمات أسنان', 'مستلزمات حلاقة',
    'صبغات وحنة', 'مستلزمات عناية شخصية', 'حافضات و فوط صحية', 'اكل اطفال',
    'مستلزمات اطفال', 'ادوات منزلية', 'ادوات كهربية', 'مستلزمات كهربائية',
    'بلاستيكات وأكياس', 'فويل', 'خردوات', 'بطاريات وحجاره', 'كبريت و ولاعات',
    'مستلزمات حيوانات', 'مستلزمات رمضان',
}

UNLISTED_CATEGORIES = {
    'اصناف لا تتم بيعها', 'خدمة توصيل', 'خدمة فوري', 'كروت وكتب'
}

def normalize_ar(text):
    if not text: return ""
    t = " ".join(text.strip().split())
    return t.replace('أ', 'ا').replace('إ', 'ا').replace('آ', 'ا').replace('ة', 'ه')

NORMALIZED_APP_MAP = {normalize_ar(c): c for c in VALID_APP_SUBCATEGORIES}


def unit_stock_from_base(base_stock: int, pieces: int, *, is_weight_based: bool) -> int:
    """Convert Fujitsu base-piece stock into this barcode's sellable units.

    Fujitsu tracks inventory in pieces (base unit). A box/carton barcode with
    ``pieces = 12`` must expose ``floor(base / 12)`` units — never the raw
    piece count (otherwise 1 piece would look like 1 available box).

    Rules:
      * ``pieces <= 1`` or weight-based → return ``base_stock`` unchanged.
      * ``pieces > 1`` and ``base_stock > 0`` → ``math.floor(base_stock / pieces)``.
      * ``pieces > 1`` and ``base_stock <= 0`` → ``0``.
      * ``pieces`` null/zero is treated as ``1`` (no division by zero).
    """
    pack = int(pieces) if pieces and pieces > 0 else 1
    base = int(base_stock)
    if is_weight_based or pack <= 1:
        return base
    if base <= 0:
        return 0
    return math.floor(base / pack)


# Fujitsu sys_unit 2001 = كيلوجرام.
WEIGHT_UNIT_CODES = {"2001"}
WEIGHT_UNITS = {
    "وزن", "بالوزن", "الوزن", "كيلو", "كجم", "كيلوجرام", "كيلوغرام",
    "kg", "kgs", "kilo", "kilogram",
}
# In-store scale items: 23 + 5-digit PLU + 00000 + check digit.
SCALE_BARCODE_RE = re.compile(r"^23\d{5}00000\d$")
# Whole words only: «ثاوزند» and «فروزن» contain «وزن» but are piece items.
WEIGHTED_NAME_RE = re.compile(
    r'(?:^|[\s\-/(),.+])(?:وزن|بالوزن|سائب|سايب)(?:$|[\s\-/(),.+])'
)


def is_weight_unit(unit, unit_code=None) -> bool:
    if unit_code is not None and str(unit_code).strip() in WEIGHT_UNIT_CODES:
        return True
    return str(unit or "").strip().lower() in WEIGHT_UNITS


def is_scale_barcode(barcode) -> bool:
    return bool(SCALE_BARCODE_RE.match(str(barcode or "").strip()))


def is_weighted_product_name(name) -> bool:
    return bool(WEIGHTED_NAME_RE.search(str(name or "")))


def is_weighted_item(name, *, barcode=None, unit=None, unit_code=None, pieces=1) -> bool:
    """Per-barcode rule: weighted ONLY when pieces <= 1.

    Pieces > 1 is always a pack/sack (integer qty), even if the item name
    says «وزن» or the sibling barcode is sold by kg.
    """
    if pieces and pieces > 1:
        return False
    return (
        is_weight_unit(unit, unit_code)
        or is_scale_barcode(barcode)
        or is_weighted_product_name(name)
    )


def classify_product_unit(name, *, barcode, unit, unit_code=None, pieces=1):
    """Return ``(unit, is_weight_based)`` for the Supabase product row."""
    weighted = is_weighted_item(
        name, barcode=barcode, unit=unit, unit_code=unit_code, pieces=pieces
    )
    if weighted:
        return "وزن", True
    if pieces > 1:
        # Prefer ERP carton code «ك * N» so Flutter pack helpers work.
        if not (unit.startswith("ك") and any(ch.isdigit() for ch in unit)):
            unit = f"ك * {pieces}"
    return unit, False


def get_exact_app_category(subcat_raw, sec_raw):
    sub = subcat_raw.strip()
    sec = sec_raw.strip()

    if sub in VALID_APP_SUBCATEGORIES: return sub
    if sec in VALID_APP_SUBCATEGORIES: return sec

    norm_sub = normalize_ar(sub)
    if norm_sub in NORMALIZED_APP_MAP: return NORMALIZED_APP_MAP[norm_sub]
    norm_sec = normalize_ar(sec)
    if norm_sec in NORMALIZED_APP_MAP: return NORMALIZED_APP_MAP[norm_sec]

    combined = f"{sub} {sec}"
    if any(w in combined for w in ["تترباك", "تتبراك", "مثلثات"]): return 'جبن تترباك و مثلثات و كوب'
    if any(w in combined for w in ["موزاريلا", "موتزاريلا"]): return 'جبن موزاريلا'
    if any(w in combined for w in ["لبنة", "كريمة", "اجبان معبأ"]): return 'اجبان معبأ ولبنة و كريمة وسمنة'
    if any(w in combined for w in ["جبن", "أجبان", "اجبان"]): return 'أجبان وزن'
    if any(w in combined for w in ["زبادي", "ارز باللبن"]): return 'زبادي وارز باللبن'
    if any(w in combined for w in ["لبن", "حليب", "ألبان", "البان"]): return 'البان طويلة الاجل'
    if "زبدة" in combined and "حلاوة" not in combined: return 'زبدة معبأ'
    if "بيض" in combined: return 'بيض مغلف'

    if "شيكولات" in combined: return 'شيكولاتة'
    if any(w in combined for w in ["بسكويت", "ويفر", "كيك", "مولتو"]): return 'بسكويت'
    if any(w in combined for w in ["مقرمشات", "محمصات", "شيبسي"]): return 'مقرمشات و محمصات'
    if any(w in combined for w in ["تسالي", "مكسرات"]): return 'تسالي و مكسرات وزن'
    if "حلاوة" in combined: return 'حلاوة وزبدة'
    if "ياميش" in combined: return 'ياميش رمضان'
    if any(w in combined for w in ["حلو", "طوفي", "توفي", "لبان", "ملبس"]): return 'حلويات'

    if "بودر" in combined and "عصير" in combined: return 'عصائر بودر'
    if any(w in combined for w in ["ايس كريم", "أيس كريم", "مياه"]): return 'مياه ومشروبات و عصائر و ايس كريم'
    if any(w in combined for w in ["عصير", "عصائر"]): return 'عصائر'
    if any(w in combined for w in ["مشروب", "بيبسي", "كانز", "غازية", "شاي", "قهوة", "بن", "نسكافيه", "ينسون", "اعشاب"]): return 'مشروبات'

    if any(w in combined for w in ["دواجن", "دوراجن", "فراخ", "بانيه"]): return 'دواجن مجمدة ومصنعات دوراجن'
    if "مصنعات" in combined or "لانشون" in combined or "بسطرمة" in combined or "برجر" in combined or "سجق" in combined: return 'مصنعات لحوم'
    if "مدخن" in combined or "رنجة" in combined: return 'اسماك مدخنة'
    if any(w in combined for w in ["سمك", "أسماك", "اسماك", "جمبري"]): return 'أسماك مجمدة'
    if any(w in combined for w in ["خضروات", "خضار", "فاكه", "بامية", "بسلة", "بطاطس"]): return 'خضروات وفاكهه مجمدة'
    if "معجنات" in combined or "سمبوسك" in combined or "جلاش" in combined: return 'معجنات مجمدة'
    if "لحوم" in combined or "لحم" in combined or "كفتة" in combined: return 'لحوم مجمدة'

    if any(w in combined for w in ["باتيه", "وتش", "كرواسون"]): return 'باتيه و وتش'
    if any(w in combined for w in ["فليكس", "موسلي", "شوفان"]): return 'كورن فليكس و موسلي وشوفان'
    if any(w in combined for w in ["مخبوز", "عيش", "خبز", "توست", "بقسماط"]): return 'مخبوزات'

    if "مكرون" in combined or "شعرية" in combined: return 'مكرونه'
    if any(w in combined for w in ["أرز", "ارز"]): return 'ارز'
    if any(w in combined for w in ["شورب", "مرق", "خلط"]): return 'شوربات ومرقات و خلطات'
    if any(w in combined for w in ["بقوليات", "عدس", "فاصوليا", "لوبيا", "فول"]): return 'بقوليات وعطارة وبقسماط معبأة'

    if any(w in combined for w in ["شامبو", "بلسم"]): return 'شامبو وبلسم'
    if any(w in combined for w in ["شاور", "هاند ووش"]): return 'شاور جل وهاند ووش'
    if any(w in combined for w in ["برفان", "مزيل", "عرق", "سبراي"]): return 'برفانات ومزيلات عرق'
    if any(w in combined for w in ["كريم", "سيرم", "لوشن", "بشرة"]): return 'كريمات وسيرم'
    if any(w in combined for w in ["أسنان", "اسنان", "معجون", "فرشاة"]): return 'مستلزمات أسنان'
    if "حلاقة" in combined or "شفرات" in combined: return 'مستلزمات حلاقة'
    if any(w in combined for w in ["صبغ", "حنة"]): return 'صبغات وحنة'
    if "صابون سائل" in combined or "مزيلات بقع" in combined or "فيبا" in combined or "بريل" in combined: return 'صابون سائل ومزيلات بقع'
    if "صابون" in combined: return 'صابون'
    if any(w in combined for w in ["عناية شخصية", "تجميل", "شعر", "جل"]): return 'مستلزمات عناية شخصية'

    if any(w in combined for w in ["مساحيق", "مسحوق", "منعم", "اريال", "برسيل", "أوكسي", "اوكسي", "داوني"]): return 'مساحيق ومنعمات'
    if any(w in combined for w in ["كلور", "مطهر", "ديتول"]): return 'كلور ومطهرات'
    if "ملمع" in combined: return 'ملمعات'
    if any(w in combined for w in ["مبيد", "معطر", "ريد", "بيروسول"]): return 'مبيدات ومعطرات'
    if any(w in combined for w in ["مناديل", "تواليت", "ورق"]): return 'مناديل و ورق تواليت'
    if any(w in combined for w in ["سلك", "ليف", "إسفنج", "أسفنج"]): return 'سلك وليف'
    if "مسلك" in combined or "بلوعات" in combined: return 'مسلكات بلوعات'
    if "بخور" in combined: return 'بخور'

    if any(w in combined for w in ["حافضات", "حفاضات", "فوط", "بامبرز", "أولويز"]): return 'حافضات و فوط صحية'
    if "اكل اطفال" in combined or "سيريلاك" in combined: return 'اكل اطفال'
    if any(w in combined for w in ["اطفال", "أطفال", "طفل", "بيبي", "ببرونة"]): return 'مستلزمات اطفال'

    if any(w in combined for w in ["كهرب", "لمب", "مشترك"]): return 'ادوات كهربية'
    if any(w in combined for w in ["بلاستيك", "أكياس", "اكياس", "شنط"]): return 'بلاستيكات وأكياس'
    if "فويل" in combined or "استرتش" in combined: return 'فويل'
    if any(w in combined for w in ["بطاري", "حجار"]): return 'بطاريات وحجاره'
    if any(w in combined for w in ["كبريت", "ولاع", "فحم"]): return 'كبريت و ولاعات'
    if any(w in combined for w in ["حيوان", "قطط", "كلاب", "دراي فود"]): return 'مستلزمات حيوانات'
    if any(w in combined for w in ["منزل", "ادوات", "أدوات", "خردوات"]): return 'ادوات منزلية'

    if any(w in combined for w in ["زيت", "زيوت"]) and "زيتون" not in combined: return 'زيوت'
    if "سمن" in combined: return 'سمن'
    if any(w in combined for w in ["سكر", "دقيق"]): return 'سكر ودقيق'
    if any(w in combined for w in ["معلبات", "تونة", "صلصة", "فول مدمس", "ذرة", "مشروم"]): return 'معلبات'
    if any(w in combined for w in ["مشهيات", "كاتشب", "مايونيز", "مسطردة", "خل", "صوص", "طحينة"]): return 'مشهيات'
    if any(w in combined for w in ["زيتون", "مخلل"]): return 'زيتون ومخلل معبأ'
    if any(w in combined for w in ["عطارة", "توابل", "بهارات", "فلفل", "كمون"]): return 'عطارة وزن'
    if "مستلزمات حلويات" in combined or "فانيليا" in combined or "بيكنج" in combined or "جيلي" in combined or "كريم شانتيه" in combined: return 'مستلزمات حلويات وبودر'

    return 'معلبات'

BRANCH_ID = 101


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


def _unit_discount(retail, discount_value, discount_type):
    """Trusty ItemDiscount: 101=% , 102/3=fixed amount."""
    try:
        retail = float(retail or 0)
        discount_value = float(discount_value or 0)
        discount_type = int(discount_type or 0)
    except (TypeError, ValueError):
        return 0.0
    if discount_type in (102, 3):
        return discount_value
    if discount_type == 101:
        return retail * discount_value / 100.0
    return 0.0


def _offer_price_from_discount(retail, discount_value, discount_type, *, prom_price=None):
    """Resolve the final promotional shelf price for a barcode.

    ``pos_promotion_items`` (type 3) stores the promotional shelf price in
    ``prom_price`` — use it directly. ``sys_discount`` types 101/102 store a
    percent or absolute discount amount.
    """
    try:
        retail = float(retail or 0)
    except (TypeError, ValueError):
        return None
    if retail <= 0:
        return None

    if prom_price is not None:
        try:
            offered = float(prom_price)
        except (TypeError, ValueError):
            return None
    else:
        unit_disc = _unit_discount(retail, discount_value, discount_type)
        offered = retail - unit_disc

    if offered <= 0 or offered >= retail:
        return None
    # Guard against absurd / bad rows (more than 80% off).
    if offered <= (retail * 0.2):
        return None
    return round(offered, 3)


def _iso_ts(value):
    """Serialize Fujitsu datetime to ISO-8601 for Supabase timestamptz."""
    if value is None:
        return None
    if hasattr(value, "isoformat"):
        return value.isoformat()
    return str(value)


def _load_last_supplier_costs(cursor) -> dict[str, float]:
    """Latest supplier unit cost per barcode.

    Prefer the newest goods-receipt line (``stk_order`` doctype 2010,
    ``stk_order_items.costprice``). When a barcode has no receipt in the last
    two years, fall back to ``sys_item_units.costprice``.
    """
    latest: dict[str, tuple] = {}
    try:
        cursor.execute(
            """
            SELECT
                LTRIM(RTRIM(CAST(oi.barcode AS NVARCHAR(50)))) AS barcode,
                o.orderdate,
                oi.costprice
            FROM stk_order o WITH (NOLOCK)
            JOIN stk_order_items oi WITH (NOLOCK)
              ON o.company = oi.company
             AND o.branch = oi.branch
             AND o.doctype = oi.doctype
             AND o.orderno = oi.orderno
             AND o.orderdate = oi.orderdate
            WHERE o.doctype = 2010
              AND o.branch = ?
              AND oi.costprice > 0
              AND o.orderdate >= DATEADD(year, -2, GETDATE())
            """,
            (BRANCH_ID,),
        )
        for barcode, orderdate, cost in cursor.fetchall():
            bc = str(barcode or "").strip()
            if not bc:
                continue
            try:
                value = float(cost or 0)
            except (TypeError, ValueError):
                continue
            if value <= 0:
                continue
            prev = latest.get(bc)
            stamp = orderdate or datetime.min
            if prev is None or stamp >= prev[0]:
                latest[bc] = (stamp, value)
    except Exception as exc:
        print(f"  last GRN cost lookup skipped: {exc}")

    costs = {bc: pair[1] for bc, pair in latest.items()}
    try:
        cursor.execute(
            """
            SELECT
                LTRIM(RTRIM(CAST(barcode AS NVARCHAR(50)))) AS barcode,
                costprice
            FROM sys_item_units WITH (NOLOCK)
            WHERE costprice > 0
            """
        )
        for barcode, cost in cursor.fetchall():
            bc = str(barcode or "").strip()
            if not bc or bc in costs:
                continue
            try:
                value = float(cost or 0)
            except (TypeError, ValueError):
                continue
            if value > 0:
                costs[bc] = value
    except Exception as exc:
        print(f"  unit cost fallback skipped: {exc}")
    return costs


def _load_item_suppliers(cursor) -> dict[str, list[int]]:
    """Active supplier numbers per ItemEan (``sys_item_suppliers``, read-only)."""
    out: dict[str, set[int]] = {}
    try:
        cursor.execute(
            """
            SELECT LTRIM(RTRIM(CAST(itemean AS NVARCHAR(50)))) AS itemean,
                   supplierno
            FROM sys_item_suppliers WITH (NOLOCK)
            WHERE status = 1 AND supplierno IS NOT NULL
            """
        )
        for itemean, supplier_no in cursor.fetchall():
            ean = str(itemean or "").strip()
            if not ean:
                continue
            try:
                no = int(supplier_no)
            except (TypeError, ValueError):
                continue
            out.setdefault(ean, set()).add(no)
    except Exception as exc:
        print(f"  item supplier lookup skipped: {exc}")
    return {ean: sorted(nos) for ean, nos in out.items()}


def _load_suppliers(cursor) -> dict[int, str]:
    """Every Fujitsu supplier (``sys_supplier``, read-only), new ones included."""
    out: dict[int, str] = {}
    cursor.execute("SELECT supplierno, a_name, l_name FROM sys_supplier WITH (NOLOCK)")
    for supplier_no, a_name, l_name in cursor.fetchall():
        try:
            no = int(supplier_no)
        except (TypeError, ValueError):
            continue
        out[no] = (
            str(a_name or "").strip() or str(l_name or "").strip() or str(no)
        )
    return out


def _publish_suppliers(suppliers: dict[int, str], *, full: bool = False) -> None:
    """Upsert into ``app_suppliers`` (id = supplierno). Never deletes.

    Without the unique index on ``app_suppliers.id`` (migration
    20261224000000) PostgREST cannot upsert, so missing suppliers are
    inserted and renamed ones updated one by one instead.
    """
    if not suppliers:
        return
    rows = [{"id": no, "name": name} for no, name in sorted(suppliers.items())]
    if not full and _supplier_fingerprints:
        rows = [
            row
            for row in rows
            if _supplier_fingerprints.get(int(row["id"])) != _row_fingerprint(row)
        ]
        if not rows:
            print("  suppliers unchanged")
            return
    try:
        for i in range(0, len(rows), 500):
            batch = rows[i : i + 500]
            execute_with_retry(
                lambda batch=batch: supabase.table("app_suppliers").upsert(
                    batch, on_conflict="id"
                ).execute(),
                label=f"موردين {i // 500 + 1}",
            )
            for row in batch:
                _supplier_fingerprints[int(row["id"])] = _row_fingerprint(row)
        print(f"  suppliers published: {len(rows)}")
        return
    except Exception as exc:
        if is_transient_error(exc):
            raise
        short = " ".join(str(exc).split())
        if _looks_like_html(short) or len(short) > 120:
            short = short[:120].rstrip() + "…"
        print(f"  supplier upsert unavailable ({short}); inserting new ones")

    existing: dict[int, str] = {}
    start = 0
    while True:
        res = execute_with_retry(
            lambda start=start: (
                supabase.table("app_suppliers")
                .select("id, name")
                .order("id")
                .range(start, start + 999)
                .execute()
            ),
            label="قراءة الموردين",
        )
        for r in res.data or []:
            existing[int(r["id"])] = str(r.get("name") or "")
        if len(res.data or []) < 1000:
            break
        start += 1000
    new_rows = [r for r in rows if r["id"] not in existing]
    if new_rows:
        execute_with_retry(
            lambda: supabase.table("app_suppliers").insert(new_rows).execute(),
            label="إضافة موردين",
        )
    renamed = [
        r for r in rows if r["id"] in existing and existing[r["id"]] != r["name"]
    ]
    for r in renamed:
        execute_with_retry(
            lambda r=r: supabase.table("app_suppliers").update({"name": r["name"]}).eq(
                "id", r["id"]
            ).execute(),
            label=f"تحديث مورد {r['id']}",
        )
    for row in rows:
        _supplier_fingerprints[int(row["id"])] = _row_fingerprint(row)
    print(f"  suppliers: {len(new_rows)} new, {len(renamed)} renamed")


def sync_active_with_categories(*, purge_missing: bool = False, full_sync: bool = False):
    """Trusty SyncItemCache parity: v_hd_items + Func_ItemBalanceOf + active Fujitsu promos.

    Active time-bound promotions come from:
      * ``sys_discount`` / ``sys_discount_items`` (types 101/102)
      * ``pos_promotion`` + ``pos_promotion_items`` (prom_type=3) — dates from the
        **header** (``prom_sdate`` / ``prom_edate``). Item-level ``sdate``/``edate``
        are often both set to the end instant for Excel-loaded promos and must
        not be used for the active window check.
    """
    print(f"\n[{datetime.now().strftime('%I:%M:%S %p')}] جاري سحب الأصناف من v_hd_items + الرصيد + الخصومات...")

    conn = None
    full = _needs_full_sync(force_full=full_sync)
    reset_supabase_client()
    try:
        conn = pyodbc.connect(connection_string)
        cursor = conn.cursor()

        unit_map = {}
        try:
            cursor.execute("SELECT CAST(unit AS VARCHAR), a_name FROM sys_unit WHERE a_name IS NOT NULL")
            for row in cursor.fetchall():
                unit_map[str(row[0]).strip()] = str(row[1]).strip()
        except Exception:
            pass

        # Master from v_hd_items (Trusty SyncItemCache) + live stock calc (same math as
        # Func_ItemBalanceOf opening+movements). Overlay Func_ItemBalanceOf when it
        # returns a row; the TVF often omits items with no current-month MTD row.
        cursor.execute(
            f"""
            SET NOCOUNT ON;
            DECLARE @branchId INT = {BRANCH_ID};
            DECLARE @companyId INT = 1;
            DECLARE @sectionId INT = 0;
            DECLARE @expiryDate SMALLDATETIME = '1900-01-01';
            DECLARE @toDate DATETIME = GETDATE();
            DECLARE @transYear INT, @transMonth INT;
            EXEC sp_get_max_closing_mnoth_year @branchId, @toDate, @transYear OUT, @transMonth OUT;
            DECLARE @fromDate DATETIME = DATEFROMPARTS(@transYear, @transMonth, 1);

            SELECT
                LTRIM(RTRIM(CAST(v.Barcode AS NVARCHAR(50)))) AS barcode,
                LTRIM(RTRIM(CAST(v.ItemEan AS NVARCHAR(50)))) AS itemean,
                v.AName AS a_name,
                v.RetailPrice AS retail_price,
                v.Unit AS unit_code,
                ISNULL(v.Pieces, 1) AS pieces,
                ISNULL(v.ItemSectionName, N'') AS section_name,
                ISNULL(v.ItemGroupName, N'') AS group_name,
                (ISNULL(op.opening_qty, 0) + ISNULL(mv.net_qty, 0)) AS stock_quantity
            FROM dbo.v_hd_items v
            LEFT JOIN (
                SELECT itemean, SUM(item_qtyin) AS opening_qty
                FROM stk_mtod
                WHERE doctype = 0
                  AND transyear = @transYear AND transmonth = @transMonth
                  AND company = @companyId AND branch = @branchId
                  AND section = @sectionId AND expirydate = @expiryDate
                GROUP BY itemean
            ) op ON LTRIM(RTRIM(op.itemean)) = LTRIM(RTRIM(v.ItemEan))
            LEFT JOIN (
                SELECT
                    oi.itemean,
                    SUM(
                        CASE
                            WHEN o.doctype < 2050 THEN (oi.actual_qty + oi.free_qty) * oi.peices
                            ELSE -1 * (oi.actual_qty + oi.free_qty) * oi.peices
                        END
                    ) AS net_qty
                FROM stk_order o
                JOIN stk_order_items oi
                  ON o.company = oi.company AND o.sector = oi.sector
                 AND o.region = oi.region AND o.branch = oi.branch
                 AND o.section = oi.section AND o.transtype = oi.transtype
                 AND o.doctype = oi.doctype AND o.orderno = oi.orderno
                 AND o.orderdate = oi.orderdate
                WHERE o.posting IN (0, 1)
                  AND o.orderdate BETWEEN @fromDate AND @toDate
                  AND o.company = @companyId AND o.branch = @branchId
                  AND o.section = @sectionId AND oi.expirydate = @expiryDate
                GROUP BY oi.itemean
            ) mv ON LTRIM(RTRIM(mv.itemean)) = LTRIM(RTRIM(v.ItemEan))
            WHERE v.Barcode IS NOT NULL
              AND LTRIM(RTRIM(CAST(v.Barcode AS NVARCHAR(50)))) <> ''
              AND v.RetailPrice > 0
              AND ISNULL(v.NotForSale, 0) = 0
            """
        )
        item_rows = cursor.fetchall()
        print(f"  v_hd_items rows: {len(item_rows)}")

        itemeans_raw = []
        for r in item_rows:
            e = str(r.itemean or "").strip()
            if e:
                itemeans_raw.append(e.ljust(13))  # Fujitsu CHAR padding for TVF join
        balance_by_ean = {}
        # barcode → list of raw active discount/promo candidates
        discount_by_barcode = {}
        batch = 400

        for i in range(0, len(itemeans_raw), batch):
            chunk = itemeans_raw[i : i + batch]
            if not chunk:
                continue
            placeholders = ", ".join(
                "(N'" + s.replace("'", "''") + "')" for s in sorted(set(chunk))
            )
            cursor.execute(
                f"""
                DECLARE @ids dbo.TableType_StrIds;
                INSERT INTO @ids (StrId) VALUES {placeholders};
                SELECT LTRIM(RTRIM(ItemEan)), ItemBalance
                FROM dbo.Func_ItemBalanceOf({BRANCH_ID}, @ids);
                """
            )
            _c, rows = _fetch_last_result(cursor)
            for row in rows or []:
                ean = str(row[0] or "").strip()
                try:
                    balance_by_ean[ean] = int(float(row[1] or 0))
                except (TypeError, ValueError):
                    balance_by_ean[ean] = 0

        # Active discounts / promotions (yellow-star offers).
        #
        # IMPORTANT: For pos_promotion_items, use header dates from pos_promotion
        # (prom_sdate / prom_edate). Excel-loaded rows often set item sdate=edate
        # to the end instant only, which makes GETDATE() BETWEEN sdate AND edate
        # miss every currently-running promo (e.g. barcode 6224004841016 / #1687).
        cursor.execute(
            """
            SELECT
                LTRIM(RTRIM(CAST(barcode AS NVARCHAR(50)))) AS barcode,
                DiscountValue,
                DiscountNo,
                DiscountType,
                PromPrice,
                DateFrom,
                DateTo
            FROM (
                SELECT
                    i.barcode,
                    i.discountvalue AS DiscountValue,
                    i.discountno AS DiscountNo,
                    d.discounttype AS DiscountType,
                    CAST(NULL AS DECIMAL(18, 3)) AS PromPrice,
                    i.date_from AS DateFrom,
                    i.date_to AS DateTo
                FROM sys_discount d WITH (NOLOCK)
                INNER JOIN sys_discount_items i WITH (NOLOCK)
                    ON d.discountno = i.discountno
                WHERE GETDATE() BETWEEN i.date_from AND i.date_to
                  AND d.discounttype IN (101, 102)
                  AND i.usage = 1

                UNION ALL

                SELECT
                    pi.barcode,
                    pi.sales_price - pi.prom_price AS DiscountValue,
                    pi.prom_id AS DiscountNo,
                    pi.prom_type AS DiscountType,
                    pi.prom_price AS PromPrice,
                    p.prom_sdate AS DateFrom,
                    p.prom_edate AS DateTo
                FROM pos_promotion_items pi WITH (NOLOCK)
                INNER JOIN pos_promotion p WITH (NOLOCK)
                    ON p.prom_id = pi.prom_id
                   AND p.prom_type = pi.prom_type
                WHERE pi.prom_type = 3
                  AND ISNULL(pi.postflag, 0) = 0
                  AND ISNULL(p.prom_status, 0) = 0
                  AND p.prom_sdate IS NOT NULL
                  AND p.prom_edate IS NOT NULL
                  AND GETDATE() BETWEEN p.prom_sdate AND p.prom_edate
                  AND pi.prom_price IS NOT NULL
                  AND pi.prom_price > 0
            ) active_discounts
            """
        )
        for row in cursor.fetchall() or []:
            bc = str(row[0] or "").strip()
            if not bc:
                continue
            try:
                value = float(row[1] or 0)
            except (TypeError, ValueError):
                value = 0.0
            try:
                dno = int(row[2] or 0)
            except (TypeError, ValueError):
                dno = 0
            try:
                dtype = int(row[3] or 0)
            except (TypeError, ValueError):
                dtype = 0
            prom_price_raw = row[4]
            try:
                prom_price = (
                    float(prom_price_raw) if prom_price_raw is not None else None
                )
            except (TypeError, ValueError):
                prom_price = None
            discount_by_barcode.setdefault(bc, []).append(
                {
                    "value": value,
                    "no": dno,
                    "type": dtype,
                    "prom_price": prom_price,
                    "start": row[5],
                    "end": row[6],
                }
            )
        print(
            f"  active discounts loaded: {len(discount_by_barcode)} barcodes "
            f"({sum(len(v) for v in discount_by_barcode.values())} rows)"
        )

        last_costs = _load_last_supplier_costs(cursor)
        print(f"  last supplier costs: {len(last_costs)} barcodes")

        suppliers_by_ean = _load_item_suppliers(cursor)
        print(f"  item suppliers: {len(suppliers_by_ean)} items")

        try:
            _publish_suppliers(_load_suppliers(cursor), full=full)
        except Exception as exc:
            if is_transient_error(exc):
                raise
            print(f"  supplier list sync skipped: {transient_error_message(exc)}")

        data_to_upsert_dict = {}
        for row in item_rows:
            barcode_val = str(row.barcode or "").strip()
            if not barcode_val:
                continue
            itemean = str(row.itemean or "").strip()
            regular_price = float(row.retail_price or 0)
            if regular_price <= 0:
                continue

            full_item_name = str(row.a_name or "").strip() or f"صنف {barcode_val}"

            uom_code = str(row.unit_code).strip() if row.unit_code is not None else ""
            db_unit = unit_map.get(uom_code, uom_code)
            final_unit = db_unit.strip() if db_unit and db_unit != "None" else "قطعة"

            try:
                pieces = int(float(row.pieces)) if row.pieces is not None else 1
            except (TypeError, ValueError):
                pieces = 1
            if pieces < 1:
                pieces = 1

            final_unit, is_weighted = classify_product_unit(
                full_item_name,
                barcode=barcode_val,
                unit=final_unit,
                unit_code=uom_code,
                pieces=pieces,
            )

            raw_sec = str(row.section_name or "").strip()
            raw_grp = str(row.group_name or "").strip()
            if raw_grp in UNLISTED_CATEGORIES or raw_sec in UNLISTED_CATEGORIES:
                continue
            exact_app_cat = get_exact_app_category(raw_grp, raw_sec)

            try:
                calc_stock = int(float(row.stock_quantity)) if row.stock_quantity is not None else 0
            except (TypeError, ValueError):
                calc_stock = 0
            # Fujitsu balance is always in base pieces (shared across barcodes
            # of the same ItemEan). Convert packs/cartons to whole units.
            base_stock = balance_by_ean.get(itemean, calc_stock)
            real_stock = unit_stock_from_base(
                base_stock, pieces, is_weight_based=is_weighted
            )

            # Pick the lowest valid active promotional price for this barcode.
            promo_price = None
            offer_start = None
            offer_end = None
            for disc in discount_by_barcode.get(barcode_val, []):
                offered = _offer_price_from_discount(
                    regular_price,
                    disc["value"],
                    disc["type"],
                    prom_price=disc.get("prom_price"),
                )
                if offered is None:
                    continue
                if promo_price is None or offered < promo_price:
                    promo_price = offered
                    offer_start = disc.get("start")
                    offer_end = disc.get("end")

            item_data = {
                "barcode": barcode_val,
                "pos_item_ean": itemean or None,
                "name": full_item_name,
                "price": regular_price,
                "stock_quantity": real_stock,
                # App storefront field for "سعر الترويج" (cleared when promo ends).
                "discount_price": promo_price,
                "offer_price": promo_price,
                "is_offer": promo_price is not None,
                "offer_start_date": _iso_ts(offer_start) if promo_price else None,
                "offer_end_date": _iso_ts(offer_end) if promo_price else None,
                "category": exact_app_cat,
                "subcategory": exact_app_cat,
                "unit": final_unit,
                "pieces": pieces,
                "is_weight_based": is_weighted,
                "last_cost": last_costs.get(barcode_val),
                "supplier_nos": suppliers_by_ean.get(itemean) or None,
            }
            data_to_upsert_dict[barcode_val] = item_data
        data_to_upsert = list(data_to_upsert_dict.values())
        conn.close()
        conn = None

        pack_rows = sum(
            1
            for row in data_to_upsert
            if int(row.get("pieces") or 1) > 1 and not row.get("is_weight_based")
        )
        active_offer_count = sum(
            1 for row in data_to_upsert if row.get("discount_price") is not None
        )
        rows_to_upsert = data_to_upsert if full else [
            row
            for row in data_to_upsert
            if _product_fingerprints.get(row["barcode"]) != _row_fingerprint(row)
        ]
        if full:
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                f"جاري رفع أصناف Trusty ({len(data_to_upsert)}) صنف لسوبابيز "
                f"(عروض ترويج نشطة: {active_offer_count} / "
                f"باركودات خصم: {len(discount_by_barcode)}، "
                f"علب/كراتين بعد قسمة القطع: {pack_rows})..."
            )
        elif not rows_to_upsert:
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                "✅ لا توجد تغييرات في الأصناف/الرصيد/الخصومات — كل البيانات محدّثة"
            )
        else:
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                f"مزامنة سريعة: {len(rows_to_upsert)} صنف متغير من أصل {len(data_to_upsert)} "
                f"(عروض ترويج نشطة: {active_offer_count})..."
            )

        batch_size = 1000
        drop_optional_cols = set()
        optional_cols = (
            "pieces",
            "offer_start_date",
            "offer_end_date",
            "offer_price",
            "is_offer",
            "last_cost",
            "supplier_nos",
        )
        upload_started = time.monotonic()
        for i in range(0, len(rows_to_upsert), batch_size):
            source_batch = rows_to_upsert[i : i + batch_size]
            batch = [dict(row) for row in source_batch]
            for col in drop_optional_cols:
                for row in batch:
                    row.pop(col, None)
            batch_no = i // batch_size + 1
            while True:
                try:
                    execute_with_retry(
                        lambda batch=batch: supabase.table("products").upsert(
                            batch, on_conflict="barcode"
                        ).execute(),
                        label=f"دفعة {batch_no}",
                    )
                    break
                except Exception as exc:
                    if is_transient_error(exc):
                        raise
                    msg = str(exc)
                    dropped = False
                    for col in optional_cols:
                        if col not in drop_optional_cols and col in msg:
                            drop_optional_cols.add(col)
                            for row in batch:
                                row.pop(col, None)
                            dropped = True
                    if not dropped:
                        raise
            for row in source_batch:
                _product_fingerprints[row["barcode"]] = _row_fingerprint(row)
            if drop_optional_cols and i == 0:
                print(f"  note: skipping missing columns {sorted(drop_optional_cols)}")

        if full:
            _last_full_sync_at = time.monotonic()
            live = {row["barcode"] for row in data_to_upsert}
            for barcode in list(_product_fingerprints):
                if barcode not in live:
                    _product_fingerprints.pop(barcode, None)
            print(f"[{datetime.now().strftime('%I:%M:%S %p')}] ✅ تمت مزامنة الأصناف/الرصيد/الخصومات بنجاح!")
        elif rows_to_upsert:
            elapsed = time.monotonic() - upload_started
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                f"✅ مزامنة سريعة: تم تحديث {len(rows_to_upsert)} صنف متغير فقط "
                f"(من أصل {len(data_to_upsert)}) في {elapsed:.1f} ثانية!"
            )

        if not purge_missing:
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                "تخطي حذف الأصناف الزائدة (استخدم --purge-missing للتفعيل)."
            )
        else:
            print(
                f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                "جاري فحص جميع صفحات سوبابيز بالكامل لحذف الأصناف القديمة..."
            )

            supabase_barcodes = set()
            start = 0
            step = 1000
            while True:
                res = execute_with_retry(
                    lambda start=start: (
                        supabase.table("products")
                        .select("barcode")
                        .range(start, start + step - 1)
                        .execute()
                    ),
                    label="قراءة باركودات سوبابيز",
                )
                if not res.data:
                    break
                supabase_barcodes.update(
                    item["barcode"] for item in res.data if item.get("barcode")
                )
                if len(res.data) < step:
                    break
                start += step

            fujitsu_barcodes = set(data_to_upsert_dict.keys())
            barcodes_to_delete = list(supabase_barcodes - fujitsu_barcodes)

            if barcodes_to_delete:
                print(
                    f"🧹 تم العثور على ({len(barcodes_to_delete)}) صنف زيادة "
                    "سيتم حذفهم بالكامل لتنظيف الداتابيز..."
                )
                delete_batch_size = 200
                for i in range(0, len(barcodes_to_delete), delete_batch_size):
                    batch = barcodes_to_delete[i : i + delete_batch_size]
                    execute_with_retry(
                        lambda batch=batch: supabase.table("products")
                        .delete()
                        .in_("barcode", batch)
                        .execute(),
                        label="حذف أصناف زائدة",
                    )
                print(
                    f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                    "✅ تم تنظيف سوبابيز بالكامل ليتطابق 100% مع المحل!"
                )
            else:
                print(
                    f"[{datetime.now().strftime('%I:%M:%S %p')}] "
                    "✨ سوبابيز نظيف ومطابق تماماً لفوجيتسو!"
                )

    except Exception as e:
        print(transient_error_message(e))
        raise
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass

def _self_check_unit_stock() -> None:
    """Sanity checks for pack conversion (25/12 → 2, 1/18 → 0)."""
    assert unit_stock_from_base(25, 12, is_weight_based=False) == 2
    assert unit_stock_from_base(1, 18, is_weight_based=False) == 0
    assert unit_stock_from_base(1, 1, is_weight_based=False) == 1
    assert unit_stock_from_base(7, 1, is_weight_based=True) == 7
    assert unit_stock_from_base(0, 12, is_weight_based=False) == 0
    assert unit_stock_from_base(-3, 12, is_weight_based=False) == 0
    assert unit_stock_from_base(18, 0, is_weight_based=False) == 18  # pieces→1
    # Promo #1687 style: shelf price comes from prom_price directly.
    assert _offer_price_from_discount(165.0, 20.05, 3, prom_price=144.95) == 144.95
    assert _offer_price_from_discount(165.0, 10.0, 101) == 148.5
    assert _offer_price_from_discount(165.0, 20.0, 102) == 145.0
    assert _offer_price_from_discount(165.0, 0, 3, prom_price=165.0) is None
    print(
        "✅ unit_stock + offer-price checks OK "
        "(25÷12=2, 1÷18=0, promo 144.95)"
    )

    def classify(name, barcode="", unit="قطعة", pieces=1):
        return classify_product_unit(name, barcode=barcode, unit=unit, pieces=pieces)

    for name, barcode in (
        ("جود فرانس صوص ثاوزند ايلند 500 جم", "6224009463107"),
        ("بطاطس فروزن 1 كجم", ""),
        ("فراولة فروزن 400 جم", ""),
        ("فروزن فراولة 400 جم", ""),
        ("واتسونز سبراي سو سيكسى 150 مل", "2392020029689"),
    ):
        assert classify(name, barcode) == ("قطعة", False), name
    for name, barcode in (
        ("سفير براميلي سادة وزن", "2300601000002"),
        ("شيدر اصفر نيوزلاندي وزن", ""),
        ("قرنفل حب وزن", ""),
        ("جبنة رومي (وزن)", ""),
        ("زيتون اسود بالوزن", ""),
        ("لب سوبر بالوزن", ""),
        ("زيتون اخضر (وزن)", ""),
    ):
        assert classify(name, barcode) == ("وزن", True), name
    assert classify("شيدر", "2300664000001") == ("وزن", True)
    assert classify("شيدر", unit="كيلوجرام") == ("وزن", True)
    assert classify("ارز دمياطي عريض وزن", pieces=25) == ("ك * 25", False)
    print("✅ weighted-item checks OK (ثاوزند/فروزن = قطعة, وزن = وزن)")


def run_sync_loop(
    *,
    once: bool = False,
    purge_missing: bool = False,
    full_sync: bool = False,
    sync_fn=None,
    sleep_fn=None,
) -> None:
    """Keep syncing until Ctrl+C. ``--once`` exits after a single cycle."""
    sync = sync_fn or sync_active_with_categories
    sleeper = sleep_fn or time.sleep
    failures = 0
    while True:
        try:
            sync(purge_missing=purge_missing, full_sync=full_sync)
            failures = 0
            if once:
                print("✅ مزامنة واحدة اكتملت — خروج.")
                return
            print("⏳ في انتظار 3 دقائق للمزامنة القادمة...")
            sleeper(180)
        except KeyboardInterrupt:
            raise
        except Exception as exc:
            failures += 1
            delay = min(30 * failures, 120)
            print(transient_error_message(exc, retry_in=None if once else delay))
            try:
                reset_supabase_client()
            except Exception:
                pass
            if once:
                raise SystemExit(1)
            sleeper(delay)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Safeer Market: Fujitsu → Supabase product/stock sync"
    )
    parser.add_argument(
        "--once",
        action="store_true",
        help="Run one full sync then exit (corrects all pack/carton stocks)",
    )
    parser.add_argument(
        "--purge-missing",
        action="store_true",
        help=(
            "DELETE Supabase products whose barcodes are absent from Fujitsu. "
            "Off by default for safety."
        ),
    )
    parser.add_argument(
        "--full-sync",
        action="store_true",
        help="Upload every product row on each cycle instead of changed rows only",
    )
    args = parser.parse_args()

    # Single product/stock writer per machine (local_hub holds the same port).
    import socket

    _lock_socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        _lock_socket.bind(("127.0.0.1", 47813))
        _lock_socket.listen(1)
    except OSError:
        print(
            "⛔ مزامنة الأصناف تعمل بالفعل على هذا الجهاز "
            "(local_hub أو نسخة أخرى) — خروج لمنع التكرار."
        )
        raise SystemExit(1)

    _self_check_unit_stock()
    print(
        "🚀 تم تشغيل سكريبت سفير ماركت "
        "(المزامنة الشاملة + قسمة مخزون العلب/الكراتين على pieces + عروض الترويج)..."
    )
    run_sync_loop(
        once=args.once,
        purge_missing=args.purge_missing,
        full_sync=args.full_sync,
    )