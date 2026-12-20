"""
Bridge: Supabase promo_programs → Fujitsu retail ترويج صنف (prom_type=3).

Safety:
  * SQL Server: SELECT + validated INSERT / UPDATE only (no DELETE/DROP/TRUNCATE/ALTER).
  * Supabase: UPDATE / UPSERT on products offer fields + queue status (no DELETE/TRUNCATE).

Actions:
  create  → INSERT pos_promotion (prom_post=0 غير مستخدم) + pos_promotion_items
  approve → UPDATE prom_post=1 + sync discount_price / offer dates to public.products

Run:
  python sync_promos_to_fujitsu.py --once
  python sync_promos_to_fujitsu.py          # loop every 5s
"""

from __future__ import annotations

import argparse
import time
import traceback
from datetime import datetime
from typing import Any, Optional

import pyodbc
from supabase import Client, create_client

SUPABASE_URL = "https://jugdxfhmjakmzjvfltjv.supabase.co"
SUPABASE_KEY = (
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9."
    "eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp1Z2R4ZmhtamFrbXpqdmZsdGp2Iiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc5MDg1ODQ4MiwiZXhwIjoyMTA2NDM0NDgyfQ."
    "mYevkOHQRX0dYIl73LMm8XI37yd5_i5paUU23uhpUVE"
)
SQL_SERVER = "40.40.40.2"
SQL_DATABASE = "retail"
SQL_USER = "sa"
SQL_PASSWORD = "retipr"
CONNECTION_STRING = (
    "DRIVER={ODBC Driver 18 for SQL Server};"
    f"SERVER={SQL_SERVER};DATABASE={SQL_DATABASE};"
    f"UID={SQL_USER};PWD={SQL_PASSWORD};TrustServerCertificate=yes;"
)

PROM_TYPE_ITEM = 3  # ترويج صنف
POLL_SECONDS = 5
DEFAULT_USER_ID = 24

supabase: Client = create_client(SUPABASE_URL, SUPABASE_KEY)


def log(msg: str) -> None:
    print(f"[{datetime.now().strftime('%H:%M:%S')}] {msg}", flush=True)


def connect_sql():
    return pyodbc.connect(CONNECTION_STRING, autocommit=False)


def _pad_barcode(barcode: str) -> str:
    return (barcode or "").strip().ljust(20)[:20]


def _pad_itemean(ean: str) -> str:
    return (ean or "").strip().ljust(13)[:13]


def _parse_dt(value: Any) -> datetime:
    if isinstance(value, datetime):
        return value.replace(tzinfo=None)
    text = str(value or "").replace("Z", "+00:00")
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is not None:
        dt = dt.replace(tzinfo=None)
    return dt


def refresh_next_prom_id(cur) -> int:
    cur.execute(
        "SELECT ISNULL(MAX(CAST(prom_id AS INT)), 0) + 1 "
        "FROM pos_promotion WITH (NOLOCK)"
    )
    nxt = int(cur.fetchone()[0])
    try:
        supabase.table("app_settings").upsert(
            {
                "key": "fujitsu_promo_meta",
                "value": {
                    "next_prom_id": nxt,
                    "last_synced_at": datetime.utcnow().isoformat() + "Z",
                },
                "updated_at": datetime.utcnow().isoformat() + "Z",
            },
            on_conflict="key",
        ).execute()
    except Exception as exc:
        log(f"⚠️ app_settings fujitsu_promo_meta upsert failed: {exc}")
    return nxt


def _lookup_cost(cur, barcode: str, unit: int) -> float:
    try:
        cur.execute(
            """
            SELECT TOP 1 costprice
            FROM del_item_units WITH (NOLOCK)
            WHERE LTRIM(RTRIM(CAST(barcode AS NVARCHAR(50)))) = ?
              AND unit = ?
            """,
            (barcode.strip(), int(unit or 0)),
        )
        row = cur.fetchone()
        if row and row[0] is not None:
            return float(row[0])
    except Exception:
        pass
    return 0.0


def _lookup_department_unit_ean(cur, barcode: str) -> tuple[int, int, str]:
    cur.execute(
        """
        SELECT TOP 1
          ISNULL(Department, 0),
          ISNULL(Unit, 1001),
          LTRIM(RTRIM(CAST(ItemEan AS NVARCHAR(50))))
        FROM v_hd_items WITH (NOLOCK)
        WHERE LTRIM(RTRIM(CAST(Barcode AS NVARCHAR(50)))) = ?
        """,
        (barcode.strip(),),
    )
    row = cur.fetchone()
    if not row:
        return 0, 1001, ""
    return int(row[0] or 0), int(row[1] or 1001), str(row[2] or "").strip()


def allocate_prom_id(cur) -> int:
    """Allocate next prom_id under a serializable lock (no identity column)."""
    cur.execute("SELECT MAX(CAST(prom_id AS INT)) FROM pos_promotion WITH (UPDLOCK, HOLDLOCK)")
    current = cur.fetchone()[0]
    return int(current or 0) + 1


def mark_queue(job_id: int, status: str, error: Optional[str] = None) -> None:
    patch: dict[str, Any] = {
        "status": status,
        "processed_at": datetime.utcnow().isoformat() + "Z",
    }
    if error:
        patch["last_error"] = error[:2000]
    if status == "processing":
        patch.pop("processed_at", None)
    supabase.table("fujitsu_promo_queue").update(patch).eq("id", job_id).execute()


def bump_attempts(job_id: int, attempts: int) -> None:
    supabase.table("fujitsu_promo_queue").update(
        {"attempts": attempts + 1, "status": "processing"}
    ).eq("id", job_id).execute()


def update_program(program_id: str, **fields: Any) -> None:
    fields["updated_at"] = datetime.utcnow().isoformat() + "Z"
    supabase.table("promo_programs").update(fields).eq("id", program_id).execute()


def fetch_program(program_id: str) -> Optional[dict]:
    res = (
        supabase.table("promo_programs")
        .select("*")
        .eq("id", program_id)
        .limit(1)
        .execute()
    )
    rows = res.data or []
    return rows[0] if rows else None


def fetch_items(program_id: str) -> list[dict]:
    res = (
        supabase.table("promo_program_items")
        .select("*")
        .eq("program_id", program_id)
        .order("line_no")
        .execute()
    )
    return list(res.data or [])


def create_in_fujitsu(program: dict, items: list[dict]) -> int:
    if not items:
        raise RuntimeError("لا يمكن حفظ برنامج بدون أصناف")

    start_at = _parse_dt(program["start_at"])
    end_at = _parse_dt(program["end_at"])
    desc = (program.get("description") or "").strip()
    if not desc:
        raise RuntimeError("وصف البرنامج مطلوب")

    conn = connect_sql()
    cur = conn.cursor()
    try:
        prom_id = allocate_prom_id(cur)
        # Guard against rare race: ensure PK free.
        cur.execute(
            "SELECT 1 FROM pos_promotion WITH (NOLOCK) WHERE prom_id=? AND prom_type=?",
            (prom_id, PROM_TYPE_ITEM),
        )
        if cur.fetchone():
            prom_id = allocate_prom_id(cur)

        now = datetime.now()
        cur.execute(
            """
            INSERT INTO pos_promotion (
              prom_id, prom_type, prom_sdate, prom_edate,
              prom_post, send_status, transdate, prom_status,
              last_modified_time, a_name, customer_categories,
              prom_create_date, userid
            ) VALUES (
              ?, ?, ?, ?,
              0, 1, ?, 0,
              ?, ?, '0',
              ?, ?
            )
            """,
            (
                prom_id,
                PROM_TYPE_ITEM,
                start_at,
                end_at,
                start_at.date(),
                now,
                desc[:100],
                now,
                DEFAULT_USER_ID,
            ),
        )

        for item in items:
            barcode = str(item.get("barcode") or "").strip()
            if not barcode:
                continue
            retail = float(item.get("retail_price") or 0)
            offer = float(item.get("offer_price") or 0)
            if retail <= 0 or offer <= 0 or offer >= retail:
                raise RuntimeError(
                    f"سعر عرض غير صالح للصنف {barcode}: retail={retail} offer={offer}"
                )

            unit = int(item.get("unit_code") or 0)
            dept = int(item.get("department") or 0)
            ean = str(item.get("item_ean") or "").strip()
            if not unit or not ean or not dept:
                d2, u2, e2 = _lookup_department_unit_ean(cur, barcode)
                dept = dept or d2
                unit = unit or u2
                ean = ean or e2

            cost = item.get("cost_price")
            try:
                cost_f = float(cost) if cost is not None else _lookup_cost(cur, barcode, unit)
            except (TypeError, ValueError):
                cost_f = _lookup_cost(cur, barcode, unit)

            line_no = int(item.get("line_no") or 1)
            cur.execute(
                """
                INSERT INTO pos_promotion_items (
                  prom_id, prom_type, barcode, prom_price,
                  qty_std_price, qty_disc_price, department, itemean, unit,
                  sales_price, userid, transid, transdate, postflag,
                  line_no, offer_no, promid, prom_fl, last_modified_time,
                  customer_categories, transno, sdate, edate,
                  costprice, retailprice, Reserved1, Reserved10
                ) VALUES (
                  ?, ?, ?, ?,
                  0, 1, ?, ?, ?,
                  ?, ?, 0, ?, 0,
                  ?, 0, 0, 0, ?,
                  '0', ?, ?, ?,
                  ?, ?, 'SafeerApp', 0
                )
                """,
                (
                    prom_id,
                    PROM_TYPE_ITEM,
                    _pad_barcode(barcode),
                    round(offer, 3),
                    dept,
                    _pad_itemean(ean),
                    unit,
                    round(retail, 3),
                    DEFAULT_USER_ID,
                    start_at.date(),
                    line_no,
                    now,
                    line_no,
                    start_at,
                    end_at,
                    round(cost_f, 3),
                    round(retail, 3),
                ),
            )

        conn.commit()
        refresh_next_prom_id(cur)
        conn.commit()
        log(f"✅ created Fujitsu ترويج صنف #{prom_id} ({len(items)} items, غير مستخدم)")
        return prom_id
    except Exception:
        conn.rollback()
        raise
    finally:
        cur.close()
        conn.close()


def approve_in_fujitsu(program: dict, items: list[dict]) -> int:
    prom_id = program.get("fujitsu_prom_id")
    if not prom_id:
        raise RuntimeError("لا يوجد رقم برنامج فوجيتسو للاعتماد")

    start_at = _parse_dt(program["start_at"])
    end_at = _parse_dt(program["end_at"])
    conn = connect_sql()
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT prom_post, prom_status
            FROM pos_promotion WITH (UPDLOCK, ROWLOCK)
            WHERE prom_id = ? AND prom_type = ?
            """,
            (int(prom_id), PROM_TYPE_ITEM),
        )
        row = cur.fetchone()
        if not row:
            raise RuntimeError(f"البرنامج #{prom_id} غير موجود في فوجيتسو")

        # Exact اعتماد/تنشيط mapping observed in retail:
        # غير مستخدم → معتمد: prom_post 0 → 1, prom_status stays 0.
        cur.execute(
            """
            UPDATE pos_promotion
            SET prom_post = 1,
                prom_status = 0,
                send_status = 1,
                prom_sdate = ?,
                prom_edate = ?,
                last_modified_time = ?
            WHERE prom_id = ? AND prom_type = ?
            """,
            (start_at, end_at, datetime.now(), int(prom_id), PROM_TYPE_ITEM),
        )
        # Align item window with header (required for active sync / POS).
        cur.execute(
            """
            UPDATE pos_promotion_items
            SET sdate = ?,
                edate = ?,
                postflag = 0,
                last_modified_time = ?
            WHERE prom_id = ? AND prom_type = ?
            """,
            (start_at, end_at, datetime.now(), int(prom_id), PROM_TYPE_ITEM),
        )
        conn.commit()
        log(f"✅ approved/activated Fujitsu ترويج صنف #{prom_id}")
        return int(prom_id)
    except Exception:
        conn.rollback()
        raise
    finally:
        cur.close()
        conn.close()


def sync_offers_to_supabase(program: dict, items: list[dict]) -> int:
    """Push active offer fields onto public.products (UPSERT-style UPDATE)."""
    start_iso = program.get("start_at")
    end_iso = program.get("end_at")
    updated = 0
    for item in items:
        barcode = str(item.get("barcode") or "").strip()
        offer = item.get("offer_price")
        if not barcode or offer is None:
            continue
        patch = {
            "discount_price": float(offer),
            "offer_start_date": start_iso,
            "offer_end_date": end_iso,
        }
        # Optional alias columns (migration 20261213120000); ignore if missing.
        try:
            supabase.table("products").update(
                {**patch, "offer_price": float(offer), "is_offer": True}
            ).eq("barcode", barcode).execute()
        except Exception:
            supabase.table("products").update(patch).eq("barcode", barcode).execute()
        updated += 1
    return updated


def process_job(job: dict) -> None:
    job_id = int(job["id"])
    program_id = job["program_id"]
    action = job["action"]
    attempts = int(job.get("attempts") or 0)
    bump_attempts(job_id, attempts)

    program = fetch_program(program_id)
    if not program:
        mark_queue(job_id, "failed", "program not found")
        return

    items = fetch_items(program_id)
    try:
        if action == "create":
            # Drafts never reach Fujitsu: the program is written only by an
            # authorised "approve" job (gated in enqueue_fujitsu_promo).
            mark_queue(job_id, "done", "skipped: drafts are not sent to Fujitsu")
            log(f"⏭️ job {job_id} create skipped (draft stays in Supabase)")
            return

        if action == "approve":
            if program.get("status") == "draft":
                mark_queue(job_id, "failed", "program is still a draft")
                return
            if not items:
                raise RuntimeError("البرنامج لا يحتوي أصنافاً")
            if not program.get("fujitsu_prom_id"):
                # Create first if approve clicked before bridge finished create.
                prom_id = create_in_fujitsu(program, items)
                update_program(program_id, fujitsu_prom_id=prom_id)
                program["fujitsu_prom_id"] = prom_id
            approve_in_fujitsu(program, items)
            n = sync_offers_to_supabase(program, items)
            update_program(
                program_id,
                status="approved",
                approved_at=datetime.utcnow().isoformat() + "Z",
                last_error=None,
            )
            mark_queue(job_id, "done")
            log(f"🛒 synced {n} product offer row(s) to Supabase")
            return

        mark_queue(job_id, "failed", f"unknown action {action}")
    except Exception as exc:
        err = str(exc)
        log(f"❌ job {job_id} {action} failed: {err}")
        traceback.print_exc()
        mark_queue(job_id, "failed", err)
        update_program(program_id, status="failed", last_error=err[:2000])


def process_pending(limit: int = 10) -> int:
    try:
        res = (
            supabase.table("fujitsu_promo_queue")
            .select("*")
            .eq("status", "pending")
            .order("id")
            .limit(limit)
            .execute()
        )
    except Exception as exc:
        msg = str(exc)
        if "fujitsu_promo_queue" in msg or "does not exist" in msg:
            log(
                "⚠️ fujitsu_promo_queue missing — apply migration "
                "20261213180000_promo_programs.sql"
            )
            return 0
        raise

    jobs = list(res.data or [])
    if not jobs:
        return 0
    log(f"📬 processing {len(jobs)} promo queue job(s)")
    for job in jobs:
        process_job(job)
    return len(jobs)


_POS_WRITER_LOCK_PORT = 47812  # same port the Local Hub holds for promos
_pos_writer_lock_socket = None


def _acquire_pos_writer_lock() -> bool:
    """Single promo writer per machine (shared with local_hub)."""
    global _pos_writer_lock_socket
    import socket

    if _pos_writer_lock_socket is not None:
        return True
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(("127.0.0.1", _POS_WRITER_LOCK_PORT))
        sock.listen(1)
    except OSError:
        sock.close()
        return False
    _pos_writer_lock_socket = sock
    return True


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Safeer: bridge promo_programs → Fujitsu ترويج صنف"
    )
    parser.add_argument("--once", action="store_true")
    parser.add_argument(
        "--refresh-meta-only",
        action="store_true",
        help="Only refresh next_prom_id into app_settings then exit",
    )
    args = parser.parse_args()

    if not args.refresh_meta_only and not _acquire_pos_writer_lock():
        print(
            "⛔ مزامنة العروض تعمل بالفعل على هذا الجهاز "
            "(local_hub أو نسخة أخرى) — خروج لمنع التكرار."
        )
        return

    # Refresh preview id on start.
    try:
        conn = connect_sql()
        cur = conn.cursor()
        nxt = refresh_next_prom_id(cur)
        conn.commit()
        cur.close()
        conn.close()
        log(f"🔢 next Fujitsu prom_id preview = {nxt}")
    except Exception as exc:
        log(f"⚠️ could not refresh next prom_id: {exc}")

    if args.refresh_meta_only:
        return

    log("🚀 sync_promos_to_fujitsu started (INSERT/UPDATE only)")
    if args.once:
        process_pending()
        return

    while True:
        try:
            process_pending()
        except Exception:
            traceback.print_exc()
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    main()
