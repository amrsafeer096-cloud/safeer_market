"""FastAPI app: LAN API (`/api/*`) + Flutter web build (`/`)."""

from __future__ import annotations

import json
import socket
import threading
import time
import traceback
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Optional

from fastapi import Body, Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response

from . import VERSION
from .arabic import (
    arabic_phonetic_key,
    build_search_text,
    like_any_group,
    normalize_ar,
    normalize_arabic_search,
    phone_digits,
    search_synonyms,
    search_token_groups,
    search_tokens,
)
from .keyboard_layout import layout_alternate
from .magazine import MagazineError, MagazineStore
from .auth import (
    ADMIN_ALL,
    LoginError,
    TokenSigner,
    authenticate,
    normalize_role,
    permission_keys,
)
from .bridge_host import BridgeHost
from .cloud import Cloud
from .config import Settings, load_settings
from .db import HubDB, utc_now_iso
from . import order_extras
from .orders_service import OrderError, OrdersService
from .outbox import OutboxWorker
from .pull import Mirror
from .tts import (
    elevenlabs_configured,
    synthesize,
    synthesize_elevenlabs,
    tts_available,
)


def lan_ipv4_addresses() -> list[str]:
    ips: set[str] = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ips.add(info[4][0])
    except OSError:
        pass
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ips.add(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    return sorted(ip for ip in ips if not ip.startswith("127.") and not ip.startswith("169.254."))


class Hub:
    def __init__(self, settings: Settings) -> None:
        self.s = settings
        self.db = HubDB(settings.db_path)
        self.cloud = Cloud(settings)
        self.orders = OrdersService(self.db)
        self.mirror = Mirror(settings, self.db, self.cloud)
        self.bridge = BridgeHost(settings, self.db, self.cloud, self.orders)
        self.magazine = MagazineStore(self.db, self.cloud, settings.magazine_assets_dir)
        self.outbox = OutboxWorker(
            self.db,
            self.cloud,
            dry_run=settings.dry_run,
            pos_bridge_enabled=settings.run_orders_bridge,
            bridge_call=self.bridge.replay_bridge_call,
            magazine=self.magazine,
        )
        self.tokens = TokenSigner(self.db, settings.session_secret)
        self._stop = threading.Event()
        self._wake = threading.Event()
        self.started_at = time.time()

    def start(self) -> None:
        threading.Thread(target=self._sync_loop, daemon=True, name="hub-sync").start()
        self.bridge.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        self.bridge.stop()

    def trigger_sync(self) -> None:
        self._wake.set()

    def _sync_loop(self) -> None:
        while not self._stop.is_set():
            try:
                if not self.cloud.online and not self.cloud.in_backoff():
                    self.cloud.probe()
                if self.cloud.online:
                    # Upstream first so fresh local edits win over the pull.
                    self.outbox.flush()
                    self.mirror.safe_tick()
                    self.outbox.flush()
            except Exception:
                traceback.print_exc()
            self._wake.wait(self.s.pull_interval)
            self._wake.clear()

    def health(self) -> dict[str, Any]:
        return {
            "ok": True,
            "version": VERSION,
            "mode": "hub",
            "dry_run": self.s.dry_run,
            "cloud_online": bool(self.cloud.online),
            "cloud_error": self.cloud.last_error,
            "fujitsu_online": self.bridge.fujitsu_online,
            "fujitsu_checked_at": self.bridge.fujitsu_checked_at,
            "pending_outbox_count": self.db.pending_outbox_count(),
            "last_cloud_sync_at": self.db.get_state("last_cloud_sync_ok_at"),
            "last_pull_at": self.db.get_state("last_pull_at"),
            "mirror_ready": self.mirror.bootstrapped,
            "bridge_loops": self.bridge.loops,
            "lan_urls": [f"http://{ip}:{self.s.port}" for ip in lan_ipv4_addresses()],
            "uptime_seconds": int(time.time() - self.started_at),
            "tts_available": tts_available(),
            "tts_edge_available": tts_available(),
            "tts_elevenlabs_configured": elevenlabs_configured(),
        }


HUB: Optional[Hub] = None


def hub() -> Hub:
    assert HUB is not None, "hub not started"
    return HUB


@asynccontextmanager
async def lifespan(_app: FastAPI):  # type: ignore[no-untyped-def]
    global HUB
    HUB = Hub(load_settings())
    HUB.start()
    try:
        yield
    finally:
        HUB.stop()


app = FastAPI(title="Safeer Local Hub", version=VERSION, lifespan=lifespan)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.exception_handler(OrderError)
async def _order_error(_req: Request, exc: OrderError) -> JSONResponse:
    return JSONResponse(
        {"error": exc.code, "message": exc.message}, status_code=exc.status
    )


@app.exception_handler(MagazineError)
async def _magazine_error(_req: Request, exc: MagazineError) -> JSONResponse:
    return JSONResponse(
        {"detail": {"error": exc.code, "message": exc.message}},
        status_code=exc.status,
    )


def require_staff(
    authorization: Optional[str] = Header(default=None),
    x_hub_token: Optional[str] = Header(default=None),
) -> dict[str, Any]:
    token = x_hub_token
    if not token and authorization and authorization.lower().startswith("bearer "):
        token = authorization[7:].strip()
    body = hub().tokens.verify(token)
    if body is None:
        raise HTTPException(status_code=401, detail="hub_session_required")
    return body


# ====================================================================== API
@app.get("/api/tts")
async def api_tts(
    text: str = Query(""),
    voice: str = Query("ar-EG-ShakirNeural"),
    _staff: dict[str, Any] = Depends(require_staff),
) -> Response:
    """Optional neural speech. 503 lets the app fall back to the browser voice."""
    audio = await synthesize(text, voice)
    if not audio:
        return JSONResponse(
            {"error": "tts_unavailable", "message": "الصوت المحلي غير متاح"},
            status_code=503,
        )
    return Response(content=audio, media_type="audio/mpeg")


@app.post("/api/tts/elevenlabs")
async def api_tts_elevenlabs(
    body: dict[str, Any] = Body(default={}),
    _staff: dict[str, Any] = Depends(require_staff),
) -> Response:
    """Shared ElevenLabs proxy. The API key never leaves the hub."""
    audio = await synthesize_elevenlabs(
        str(body.get("text") or ""),
        str(body.get("voice_id") or "j8wyJ8v7bFg37O0sIkVe"),
        str(body.get("model_id") or "eleven_flash_v2_5"),
    )
    if not audio:
        return JSONResponse(
            {"error": "tts_unavailable", "message": "صوت ElevenLabs غير متاح"},
            status_code=503,
        )
    return Response(content=audio, media_type="audio/mpeg")


@app.get("/api/health")
def api_health() -> dict[str, Any]:
    return hub().health()


@app.post("/api/auth/staff-login")
def api_staff_login(body: dict[str, Any] = Body(...)) -> dict[str, Any]:
    h = hub()
    try:
        staff = authenticate(h.db, str(body.get("username") or ""), str(body.get("password") or ""))
    except LoginError as exc:
        status = 403 if exc.code == "account_disabled" else 401
        raise HTTPException(status_code=status, detail={"error": exc.code, "message": exc.message})
    return {"staff": staff, "token": h.tokens.issue(staff)}


@app.get("/api/auth/me")
def api_me(staff: dict[str, Any] = Depends(require_staff)) -> dict[str, Any]:
    rows = hub().db.query("SELECT * FROM staff WHERE id = ?", (staff.get("sid"),))
    if not rows:
        raise HTTPException(status_code=401, detail="hub_session_required")
    row = rows[0]
    if row.get("is_active") == 0 or row.get("profile_disabled") == 1:
        raise HTTPException(status_code=403, detail={"error": "account_disabled"})
    return {
        "id": row["id"],
        "name": row.get("name") or "",
        "role": normalize_role(row.get("role")) or "",
        "permissions": permission_keys(row),
    }


@app.get("/api/search/customers")
def api_search_customers(
    q: str = Query(""),
    limit: int = Query(30, ge=1, le=100),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    h = hub()
    tokens = search_tokens(q)
    if not tokens or len("".join(tokens)) < 2:
        return []
    digits = phone_digits(q) if all(t.isdigit() for t in tokens) else ""
    fts = h.db.has_fts
    where, params = like_any_group(
        "f.search_text" if fts else "c.search_text", search_token_groups(q)
    )
    sql = (
        "SELECT c.* FROM customers_fts f JOIN customers c ON c.rowid = f.rowid "
        if fts
        else "SELECT c.* FROM customers c "
    ) + "WHERE " + where
    sql += (
        " AND COALESCE(c.is_deleted, 0) = 0"
        " AND NOT (c.pos_customer_id IS NULL AND EXISTS ("
        "SELECT 1 FROM customers d WHERE COALESCE(d.is_deleted, 0) = 1"
        " AND (d.user_id = c.user_id"
        " OR (COALESCE(c.phone_digits, '') <> '' AND d.phone_digits = c.phone_digits))))"
    )
    sql += (
        " ORDER BY (c.phone_digits LIKE ?) DESC, (c.fujitsu_customer_no IS NOT NULL) DESC,"
        " c.last_seen DESC LIMIT ?"
    )
    params.extend([f"{digits}%" if digits else "\x00", limit * 3])
    rows = h.db.query(sql, params)
    seen: set[str] = set()
    out = []
    for r in rows:
        key = r.get("phone_digits") or r["key"]
        if key in seen:
            continue
        seen.add(key)
        out.append(
            {
                "source": r["source"],
                "user_id": r.get("user_id"),
                "pos_customer_id": r.get("pos_customer_id"),
                "full_name": r.get("full_name"),
                "phone": r.get("phone"),
                "phone2": r.get("phone2"),
                "phone3": r.get("phone3"),
                "notes": r.get("notes"),
                "address": r.get("address"),
                "zone": r.get("zone"),
                "fujitsu_zone_id": r.get("fujitsu_zone_id"),
                "fujitsu_customer_no": r.get("fujitsu_customer_no"),
            }
        )
        if len(out) >= limit:
            break
    return out


# ------------------------------------------------------- customers (admin)
# Cloud columns an edit may set (hub-side `admin_update_customer`).
_CUSTOMER_EDIT_FIELDS = (
    "full_name", "phone", "phone2", "phone3", "phone4", "phone5", "notes",
    "address", "street", "zone", "area", "building", "floor", "apartment",
    "landmark",
)
_CUSTOMER_PHONE_FIELDS = ("phone", "phone2", "phone3", "phone4", "phone5")


def _require_permission(staff: dict[str, Any], *keys: str) -> dict[str, Any]:
    rows = hub().db.query("SELECT * FROM staff WHERE id = ?", (staff.get("sid"),))
    if not rows:
        raise HTTPException(status_code=401, detail="hub_session_required")
    perms = permission_keys(rows[0])
    if ADMIN_ALL in perms or any(k in perms for k in keys):
        return rows[0]
    raise HTTPException(
        status_code=403,
        detail={"error": "forbidden", "message": "ليس لديك صلاحية لهذا الإجراء"},
    )


def _local_customer(customer_id: int) -> dict[str, Any]:
    rows = hub().db.query(
        "SELECT * FROM customers WHERE pos_customer_id = ? LIMIT 1", (customer_id,)
    )
    if not rows:
        raise HTTPException(
            status_code=404,
            detail={"error": "customer_not_found", "message": "العميل غير موجود"},
        )
    return rows[0]


def _clean(value: Any) -> Optional[str]:
    text = str(value).strip() if value is not None else ""
    return text or None


def _customer_mutation(
    customer_id: int,
    *,
    action: str,
    local: dict[str, Any],
    cloud_fields: dict[str, Any],
    echo: bool,
) -> dict[str, Any]:
    """Writes [local] to the SQLite mirror and, unless [echo] (the client
    already wrote Supabase), queues [cloud_fields] for `pos_customers`."""
    h = hub()
    row = _local_customer(customer_id)
    merged = {**row, **local}
    local["search_text"] = build_search_text(
        merged.get("full_name"),
        *(merged.get(k) for k in _CUSTOMER_PHONE_FIELDS),
        merged.get("address"),
        merged.get("street"),
        merged.get("zone"),
        merged.get("fujitsu_customer_no"),
    )
    local["phone_digits"] = phone_digits(merged.get("phone"))
    sets = ", ".join(f"{k} = ?" for k in local)
    with h.db.tx() as c:
        c.execute(
            f"UPDATE customers SET {sets} WHERE pos_customer_id = ?",
            (*local.values(), customer_id),
        )
        if h.db.has_fts:
            c.execute("DELETE FROM customers_fts WHERE rowid = ?", (row["rowid"],))
            c.execute(
                "INSERT INTO customers_fts(rowid, search_text) VALUES(?, ?)",
                (row["rowid"], local["search_text"]),
            )
        if not echo:
            h.db.enqueue(
                c,
                entity="customers",
                action=action,
                record_id=f"customer:{customer_id}",
                payload={"id": customer_id, "fields": cloud_fields},
            )
    if not echo:
        h.trigger_sync()
    return {"ok": True, "id": customer_id, **local}


@app.patch("/api/customers/{customer_id}")
def api_update_customer(
    customer_id: int,
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    _require_permission(staff, "manage_customers")
    fields: dict[str, Any] = {}
    for key in _CUSTOMER_EDIT_FIELDS:
        if key not in body:
            continue
        value = _clean(body.get(key))
        if key in _CUSTOMER_PHONE_FIELDS and value is not None:
            value = phone_digits(value) or None
        fields[key] = value
    if "full_name" in fields and not fields["full_name"]:
        raise HTTPException(
            status_code=422,
            detail={"error": "name_required", "message": "اسم العميل مطلوب"},
        )
    if "phone" in fields and not fields["phone"]:
        raise HTTPException(
            status_code=422,
            detail={"error": "invalid_phone", "message": "رقم الهاتف غير صحيح"},
        )
    local = {
        k: v
        for k, v in fields.items()
        if k in ("full_name", "notes", "address", "street", "zone")
        or k in _CUSTOMER_PHONE_FIELDS
    }
    cloud = {**fields, "synced_to_fujitsu": False}
    return _customer_mutation(
        customer_id,
        action="update",
        local=local,
        cloud_fields=cloud,
        echo=bool(body.get("echo")),
    )


@app.post("/api/customers/{customer_id}/soft-delete")
def api_soft_delete_customer(
    customer_id: int,
    body: Optional[dict[str, Any]] = Body(default=None),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    _require_permission(staff, "delete_customers")
    body = body or {}
    actor = _clean(body.get("actor_name")) or _clean(staff.get("name")) or "غير معروف"
    now = utc_now_iso()
    return _customer_mutation(
        customer_id,
        action="soft_delete",
        local={"is_deleted": 1, "deleted_at": now, "deleted_by": actor},
        cloud_fields={"is_deleted": True, "deleted_at": now, "deleted_by": actor},
        echo=bool(body.get("echo")),
    )


@app.post("/api/customers/{customer_id}/restore")
def api_restore_customer(
    customer_id: int,
    body: Optional[dict[str, Any]] = Body(default=None),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    _require_permission(staff, "delete_customers", "manage_customers")
    body = body or {}
    return _customer_mutation(
        customer_id,
        action="restore",
        local={"is_deleted": 0, "deleted_at": None, "deleted_by": None},
        cloud_fields={"is_deleted": False, "deleted_at": None, "deleted_by": None},
        echo=bool(body.get("echo")),
    )


@app.get("/api/search/products")
def api_search_products(
    q: str = Query(""),
    stock: str = Query("in"),
    unit: Optional[str] = Query(None),
    category: Optional[str] = Query(None),
    offers: bool = Query(False),
    exact_price: Optional[float] = Query(None, gt=0),
    supplier: Optional[int] = Query(None, ge=0),
    limit: int = Query(80, ge=1, le=500),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """`exact_price`: «بحث بسعر البيع» — retail `price` within ±0.01.
    `supplier`: «المورد» — Fujitsu supplier number."""
    h = hub()
    tokens = search_tokens(q)
    where = ["COALESCE(p.is_active, 1) = 1"]
    params: list[Any] = []
    if stock == "in":
        where.append("COALESCE(p.stock_quantity, 0) > 0")
    elif stock == "out":
        where.append("COALESCE(p.stock_quantity, 0) <= 0")
    if unit:
        where.append("p.unit = ?")
        params.append(unit)
    if category:
        where.append("(p.category = ? OR p.subcategory = ?)")
        params.extend([category, category])
    if offers:
        where.append(
            "(COALESCE(p.is_offer, 0) = 1 OR "
            "(p.discount_price > 0 AND p.discount_price < p.price))"
        )
    if exact_price is not None:
        where.append("ABS(COALESCE(p.price, 0) - ?) < 0.01")
        params.append(float(exact_price))
    if supplier is not None:
        where.append("p.supplier_nos LIKE ?")
        params.append(f"%,{int(supplier)},%")
    sql = "SELECT p.data_json, p.name, p.barcode, p.item_code FROM products p WHERE " + " AND ".join(where)
    rows = h.db.query(sql, params)
    if not tokens and not (q or "").strip():
        rows = sorted(rows, key=lambda r: r["name"] or "")[:limit]
        return [json.loads(r["data_json"]) for r in rows]

    needles = [normalize_arabic_search(q), *search_synonyms(q)]
    alt = layout_alternate(q)
    if alt:
        needles.append(normalize_arabic_search(alt))
        needles.extend(search_synonyms(alt))
    needles = [n for n in dict.fromkeys(needles) if n]
    phonetic = arabic_phonetic_key(q)
    ranked: list[tuple[int, str, dict[str, Any]]] = []
    for row in rows:
        name = normalize_arabic_search(row["name"])
        barcode = str(row["barcode"] or "")
        score = 0
        if barcode and barcode == (q or "").strip():
            score = 120
        elif any(needle and needle in name for needle in needles):
            score = 100
        elif phonetic and phonetic in arabic_phonetic_key(row["name"]):
            score = 60
        elif name and normalize_arabic_search(q):
            query_norm = normalize_arabic_search(q)
            if len(query_norm) >= 3 and _edit_close(name, query_norm):
                score = 45
        if score:
            ranked.append((score, row["name"] or "", json.loads(row["data_json"])))
    ranked.sort(key=lambda item: (-item[0], item[1]))
    return [item[2] for item in ranked[:limit]]


def _edit_close(haystack: str, query: str) -> bool:
    for word in haystack.split(" "):
        if abs(len(word) - len(query)) > 2:
            continue
        if _levenshtein(word, query) <= (2 if len(query) >= 6 else 1):
            return True
    return False


def _levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        curr = [i]
        for j, cb in enumerate(b, 1):
            curr.append(min(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + (ca != cb)))
        prev = curr
    return prev[-1]


PRODUCT_SNAPSHOT_KEYS = (
    "id", "barcode", "name", "price", "discount_price", "unit", "category",
    "category_id", "stock_quantity", "is_active", "image_url", "is_weight_based",
    "pieces", "pos_item_ean", "last_cost",
)


@app.post("/api/products/prices")
def api_product_prices(
    body: dict[str, Any] = Body(...),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """Latest retail `price` + `last_cost` per barcode (read-only) for the
    ترويج صنف «فحص الأسعار قبل الاعتماد» gate."""
    raw = body.get("barcodes") or []
    barcodes = list(dict.fromkeys(str(b).strip() for b in raw if str(b).strip()))[:2000]
    out: list[dict[str, Any]] = []
    for i in range(0, len(barcodes), 400):
        part = barcodes[i : i + 400]
        marks = ",".join("?" for _ in part)
        for r in hub().db.query(
            f"SELECT data_json FROM products WHERE barcode IN ({marks})", part
        ):
            row = json.loads(r["data_json"])
            out.append(
                {
                    "barcode": row.get("barcode"),
                    "price": row.get("price"),
                    "last_cost": row.get("last_cost"),
                    "stock_quantity": row.get("stock_quantity"),
                    "image_url": row.get("image_url"),
                    "pos_item_ean": row.get("pos_item_ean"),
                }
            )
    return out


def rank_suppliers(rows: list[dict[str, Any]], q: str) -> list[dict[str, Any]]:
    """Same order as the app's `rankSupplierOptions`: a number lists the exact
    supplier first, then numbers starting with it, then containing it (each
    ascending numerically), then name matches; text matches names (either
    keyboard layout), name-prefix first."""
    query = normalize_ar(q)
    if not query:
        return sorted(rows, key=lambda r: r["supplier_no"])
    ranked: list[tuple[int, int, dict[str, Any]]] = []
    if query.isdigit():
        digits = query.lstrip("0") or "0"
        exact = int(digits)
        for r in rows:
            no = r["supplier_no"]
            name = normalize_ar(r["name"])
            if no == exact:
                tier = 0
            elif str(no).startswith(digits):
                tier = 1
            elif digits in str(no):
                tier = 2
            elif query in name:
                tier = 3
            else:
                continue
            ranked.append((tier, no, r))
    else:
        variants = [query]
        alt = layout_alternate(q)
        if alt and normalize_ar(alt) not in variants:
            variants.append(normalize_ar(alt))
        for r in rows:
            name = normalize_ar(r["name"])
            hit = [v for v in variants if all(w in name for w in v.split(" "))]
            if not hit:
                continue
            tier = 0 if any(name.startswith(v) for v in hit) else 1
            ranked.append((tier, r["supplier_no"], r))
    ranked.sort(key=lambda t: (t[0], t[1]))
    return [t[2] for t in ranked]


@app.get("/api/suppliers")
def api_suppliers(
    q: str = Query(""),
    refresh: bool = Query(False),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """«المورد» picker: every Fujitsu supplier with its item count.
    `refresh=1` re-pulls `app_suppliers` from the cloud first."""
    h = hub()
    if refresh and h.cloud.online:
        try:
            h.mirror.pull_suppliers()
        except Exception as exc:
            print(f"[hub] supplier refresh failed: {exc}", flush=True)
    counts: dict[int, int] = {}
    for r in h.db.query(
        "SELECT supplier_nos FROM products WHERE supplier_nos IS NOT NULL"
    ):
        for part in str(r["supplier_nos"]).split(","):
            if part.isdigit():
                counts[int(part)] = counts.get(int(part), 0) + 1
    names = {
        int(r["id"]): str(r["name"] or "").strip()
        for r in h.db.query("SELECT id, name FROM suppliers")
    }
    rows = [
        {
            "supplier_no": no,
            "name": names.get(no) or f"مورد #{no}",
            "product_count": counts.get(no, 0),
        }
        for no in sorted(set(counts) | set(names))
    ]
    return rank_suppliers(rows, q)


@app.get("/api/products/by-supplier")
def api_products_by_supplier(
    supplier: int = Query(..., ge=0),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[str]:
    """Barcodes of every product linked to one supplier (read-only)."""
    return [
        str(r["barcode"])
        for r in hub().db.query(
            "SELECT barcode FROM products "
            "WHERE supplier_nos LIKE ? AND barcode IS NOT NULL",
            (f"%,{int(supplier)},%",),
        )
    ]


@app.get("/api/products/snapshot")
def api_products_snapshot(
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """Same columns the dashboard's ProductsLocalCache loads from Supabase."""
    out = []
    for r in hub().db.query("SELECT data_json FROM products ORDER BY name"):
        row = json.loads(r["data_json"])
        out.append({k: row.get(k) for k in PRODUCT_SNAPSHOT_KEYS})
    return out


@app.get("/api/orders")
def api_orders(
    since: Optional[str] = Query(None),
    limit: int = Query(200, ge=1, le=1000),
    q: Optional[str] = Query(None),
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    return hub().orders.list_orders(since=since, limit=limit, query=q)


@app.post("/api/orders")
def api_create_order(
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    out = h.orders.create_order(body, staff)
    h.trigger_sync()
    return out


@app.get("/api/orders/{order_id}")
def api_order(order_id: str, _staff: dict[str, Any] = Depends(require_staff)) -> dict[str, Any]:
    return hub().orders.get_order(order_id)


@app.patch("/api/orders/{order_id}")
def api_patch_order(
    order_id: str,
    body: dict[str, Any] = Body(...),
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    patch = body.get("patch") if isinstance(body.get("patch"), dict) else body
    data = h.orders.patch_order(order_id, dict(patch), staff=_staff)
    h.trigger_sync()
    return data


@app.post("/api/orders/{order_id}/echo")
def api_echo_order(
    order_id: str,
    body: dict[str, Any] = Body(...),
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    patch = body.get("patch") if isinstance(body.get("patch"), dict) else body
    return {"applied": hub().orders.echo_cloud_patch(order_id, dict(patch))}


@app.get("/api/orders/{order_id}/items")
def api_order_items(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> list[dict[str, Any]]:
    return hub().orders.order_items(order_id)


@app.post("/api/orders/{order_id}/items")
def api_add_order_item(
    order_id: str,
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    data = h.orders.add_order_item(order_id, body, staff)
    h.trigger_sync()
    return data


@app.patch("/api/order-items/{item_id}/prepared")
def api_item_prepared(
    item_id: str,
    body: dict[str, Any] = Body(...),
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    data = h.orders.set_item_prepared(item_id, bool(body.get("prepared")))
    h.trigger_sync()
    return data


@app.get("/api/orders/{order_id}/receipt")
def api_order_receipt(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> dict[str, Any]:
    return hub().orders.receipt(order_id)


@app.get("/api/orders/{order_id}/logs")
def api_order_logs(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> list[dict[str, Any]]:
    return hub().orders.action_logs(order_id)


@app.post("/api/order-action-logs")
def api_add_log(
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    row = h.orders.add_action_log(body, staff)
    h.trigger_sync()
    return row


@app.get("/api/orders/{order_id}/comparison")
def api_order_comparison(
    order_id: str,
    live: bool = Query(False),
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    """Finalized/net POS lines (voids excluded) next to the ordered lines.

    `live=1` re-reads sal_invoices_items from Fujitsu (read-only SELECT);
    otherwise the bridge's stored snapshot is returned.
    """
    h = hub()
    order = _order_any_age(h, order_id)
    stored = order_extras.order_invoice(h.db, order_id)
    receipt = order.get("pos_receipt_snapshot")
    comparison = (stored or {}).get("comparison") or (
        receipt.get("comparison") if isinstance(receipt, dict) else None
    )
    result: dict[str, Any] = {
        "order_id": order_id,
        "invoice_code": order.get("fujitsu_invoice_code"),
        "invoice_total": order.get("fujitsu_invoice_total"),
        "invoice_items": order.get("fujitsu_invoice_items") or [],
        "invoice_has_mismatch": order.get("invoice_has_mismatch"),
        "invoice_mismatch_count": order.get("invoice_mismatch_count"),
        "comparison": comparison,
        "order_items": h.orders.order_items(order_id),
        "source": "snapshot",
    }
    if live:
        try:
            fresh = h.bridge.live_invoice_compare(order)
        except Exception as exc:
            result["live_error"] = str(exc)[:300]
            fresh = None
        if fresh is not None:
            result.update(
                invoice_total=fresh["invoice_total"],
                invoice_items=fresh["items"],
                source="fujitsu_live",
            )
    return result


@app.get("/api/orders/{order_id}/system-receipt")
def api_order_system_receipt(
    order_id: str,
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    """Finalized cashier receipt (read-only SELECT on Fujitsu).

    Falls back to the cloud-cached `pos_receipt_snapshot` when the POS is
    unreachable.
    """
    h = hub()
    order = _order_any_age(h, order_id)
    code = str(order.get("fujitsu_invoice_code") or "").strip()
    if not code:
        return {"ready": False, "reason": "not_posted_yet"}
    cached = order.get("pos_receipt_snapshot")
    stored = order_extras.order_invoice(h.db, order_id)
    if stored and stored.get("invoice_code") == code and isinstance(stored.get("receipt"), dict):
        cached = stored["receipt"]
    usable = (
        isinstance(cached, dict)
        and cached.get("ready")
        and str(cached.get("invoice_code") or code).strip() == code
    )
    if usable and cached.get("finalized"):
        return {**cached, "source": "snapshot"}
    try:
        fresh = h.bridge.live_system_receipt(order)
    except Exception as exc:
        if usable:
            return {**cached, "source": "snapshot"}
        return {"ready": False, "reason": "pos_unreachable", "error": str(exc)[:300]}
    if fresh is not None:
        return {**fresh, "source": "fujitsu_live"}
    if h.bridge.fujitsu_online is False:
        if usable:
            return {**cached, "source": "snapshot"}
        return {"ready": False, "reason": "pos_unreachable"}
    return {"ready": False, "reason": "not_posted_yet"}


def _order_any_age(h: Hub, order_id: str) -> dict[str, Any]:
    """Mirrored order, pulling older report orders from the cloud once."""
    try:
        return h.orders.get_order(order_id)
    except OrderError as exc:
        if exc.status != 404 or not h.cloud.online:
            raise
        try:
            if not h.mirror.pull_order(order_id):
                raise exc
        except OrderError:
            raise
        except Exception:
            raise exc
        return h.orders.get_order(order_id)


@app.get("/api/orders/{order_id}/fujitsu-invoice")
def api_order_fujitsu_invoice(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> dict[str, Any]:
    h = hub()
    order = _order_any_age(h, order_id)
    return {"order": order, "invoice": order_extras.order_invoice(h.db, order_id)}


@app.post("/api/orders/{order_id}/fujitsu-invoice/refresh")
def api_refresh_fujitsu_invoice(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> dict[str, Any]:
    """Look up the order's closed POS invoice now (read-only on Fujitsu)."""
    h = hub()
    try:
        result = h.bridge.link_order_invoice(order_id)
    except Exception as exc:
        return {"linked": False, "reason": "error", "error": str(exc)[:300]}
    if h.cloud.online:
        try:
            h.mirror.pull_order(order_id)
        except Exception:
            pass
    out: dict[str, Any] = {
        "linked": bool(result.get("linked")),
        "reason": result.get("reason"),
        "invoice": result.get("record"),
    }
    try:
        order = h.orders.get_order(order_id)
        if result.get("linked"):
            order = {
                **order,
                **(result.get("patch") or {}),
                "fujitsu_invoice_code": result["record"]["invoice_code"],
            }
        out["order"] = order
    except OrderError:
        pass
    return out


@app.get("/api/orders/{order_id}/activity")
def api_order_activity(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> list[dict[str, Any]]:
    h = hub()
    if h.cloud.online:
        try:
            rows = h.cloud.call(
                lambda c: list(
                    c.table("order_activity_logs").select("*")
                    .eq("order_id", order_id).order("created_at")
                    .limit(500).execute().data or []
                )
            )
            with h.db.tx() as c:
                for r in rows:
                    order_extras.store_activity(c, r)
        except Exception:
            pass
    return order_extras.activity_logs(h.db, order_id)


@app.post("/api/order-activity-logs")
def api_add_activity(
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    row = order_extras.add_activity(h.db, body, staff)
    h.trigger_sync()
    return row


@app.get("/api/orders/{order_id}/alternatives")
def api_order_alternatives(
    order_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> list[dict[str, Any]]:
    return order_extras.order_alternatives(hub().db, order_id)


@app.post("/api/order-alternatives/{alternative_id}/resolve")
def api_resolve_alternative(
    alternative_id: str,
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    """Role-guarded substitute decision; preparers may only propose."""
    h = hub()
    if not order_extras.can_resolve_substitutes(h.db, staff):
        raise OrderError(
            403, "forbidden", "اعتماد البدائل أو رفضها من صلاحية المتلقي أو الأدمن فقط"
        )
    action = str(body.get("action") or "")
    if action == "accept":
        fn = "resolve_order_item_alternative"
        params = {
            "p_alternative_id": alternative_id,
            "p_product_id": body.get("product_id"),
            "p_kept_original_qty": body.get("kept_original_qty"),
            "p_substitute_qty": body.get("substitute_qty"),
        }
    elif action == "reject":
        fn = "reject_order_item_alternative"
        params = {"p_alternative_id": alternative_id}
    elif action == "remove":
        fn = "remove_order_item_with_alternative"
        params = {"p_alternative_id": alternative_id}
    else:
        raise OrderError(400, "invalid_action", "إجراء غير معروف")
    if not h.cloud.online:
        raise OrderError(503, "cloud_offline", "يلزم الاتصال بالسحابة لاعتماد البديل")
    data = h.cloud.call(lambda c: c.rpc(fn, params).execute().data)
    h.trigger_sync()
    return {"ok": True, "result": data}


@app.get("/api/preparer/orders")
def api_preparer_orders(
    since: Optional[str] = Query(None),
    until: Optional[str] = Query(None),
    limit: int = Query(500, ge=1, le=1000),
    staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """Only the signed-in preparer's own orders."""
    h = hub()
    rows = h.db.query("SELECT name FROM staff WHERE id = ?", (staff.get("sid"),))
    name = str((rows[0]["name"] if rows else staff.get("name")) or "")
    return order_extras.preparer_orders(
        h.db, name, since=since, until=until, limit=limit
    )


@app.get("/api/sync/status")
def api_sync_status(_staff: dict[str, Any] = Depends(require_staff)) -> dict[str, Any]:
    h = hub()
    return {
        **h.health(),
        "outbox": h.outbox.status(),
        "mirror_error": h.mirror.last_error,
        "fujitsu_error": h.bridge.fujitsu_error,
        "counts": {
            t: h.db.scalar(f"SELECT COUNT(*) FROM {t}")
            for t in ("customers", "products", "staff", "orders", "order_items", "order_action_logs")
        },
    }


@app.post("/api/sync/trigger")
def api_sync_trigger(_staff: dict[str, Any] = Depends(require_staff)) -> dict[str, Any]:
    h = hub()
    retried = h.outbox.retry_failed()
    h.cloud.probe()
    h.trigger_sync()
    return {"ok": True, "retried_failed": retried, "cloud_online": h.cloud.online}


# ------------------------------------------- «مشاريع مجلة العروض» (studio)
@app.get("/api/magazine/projects")
def api_magazine_projects(
    _staff: dict[str, Any] = Depends(require_staff),
) -> list[dict[str, Any]]:
    """Live projects, newest first (metadata only, no state_json)."""
    return hub().magazine.list_projects()


@app.get("/api/magazine/projects/{project_id}")
def api_magazine_project(
    project_id: str, _staff: dict[str, Any] = Depends(require_staff)
) -> dict[str, Any]:
    return hub().magazine.get_project(project_id)


@app.post("/api/magazine/projects")
def api_magazine_create(
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    out = h.magazine.save_project(body, staff)
    h.trigger_sync()
    return out


@app.put("/api/magazine/projects/{project_id}")
def api_magazine_update(
    project_id: str,
    body: dict[str, Any] = Body(...),
    staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    h = hub()
    out = h.magazine.save_project(body, staff, project_id)
    h.trigger_sync()
    return out


@app.patch("/api/magazine/projects/{project_id}/soft-delete")
def api_magazine_soft_delete(
    project_id: str, staff: dict[str, Any] = Depends(require_staff)
) -> dict[str, Any]:
    h = hub()
    out = h.magazine.soft_delete(project_id, staff)
    h.trigger_sync()
    return out


@app.post("/api/magazine/assets/upload")
async def api_magazine_asset_upload(
    request: Request,
    project_id: str = Query(...),
    name: str = Query(...),
    _staff: dict[str, Any] = Depends(require_staff),
) -> dict[str, Any]:
    """Raw image bytes; `name` is `<content-hash>.<ext>` so re-uploads dedupe."""
    h = hub()
    data = await request.body()
    out = h.magazine.save_asset(project_id, name, data)
    h.trigger_sync()
    return out


@app.get("/api/magazine/assets/{project_id}/{name}")
def api_magazine_asset(project_id: str, name: str) -> Any:
    h = hub()
    path = h.magazine.read_asset(project_id, name)
    if path is None:
        return JSONResponse({"error": "asset_not_found"}, status_code=404)
    return FileResponse(
        path,
        media_type=h.magazine.content_type(path.name),
        headers={"Cache-Control": "public, max-age=31536000, immutable"},
    )


@app.api_route("/api/{rest:path}", methods=["GET", "POST", "PATCH", "PUT", "DELETE"])
def api_not_found(rest: str) -> JSONResponse:
    return JSONResponse({"error": "not_found", "path": f"/api/{rest}"}, status_code=404)


# =========================================================== Flutter web SPA
def _web_dir() -> Path:
    return hub().s.web_dir


@app.get("/{full_path:path}", include_in_schema=False)
def spa(full_path: str) -> Any:
    root = _web_dir()
    index = root / "index.html"
    if not index.exists():
        return JSONResponse(
            {"error": "web_build_missing", "hint": "flutter build web", "dir": str(root)},
            status_code=503,
        )
    if full_path:
        candidate = (root / full_path).resolve()
        if root.resolve() in candidate.parents and candidate.is_file():
            headers = {}
            if candidate.name in ("flutter_service_worker.js", "version.json"):
                headers["Cache-Control"] = "no-cache"
            return FileResponse(candidate, headers=headers)
    return FileResponse(index, headers={"Cache-Control": "no-cache"})
