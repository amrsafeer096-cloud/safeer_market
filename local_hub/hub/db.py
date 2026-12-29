"""SQLite mirror + outbox (WAL). One connection per thread, one writer lock."""

from __future__ import annotations

import json
import sqlite3
import threading
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Iterator, Optional

SCHEMA = """
CREATE TABLE IF NOT EXISTS customers (
  rowid INTEGER PRIMARY KEY AUTOINCREMENT,
  key TEXT NOT NULL UNIQUE,              -- 'pos:<id>' | 'app:<uuid>'
  source TEXT NOT NULL,                  -- 'pos' | 'app'
  pos_customer_id INTEGER,
  user_id TEXT,
  full_name TEXT,
  phone TEXT, phone2 TEXT, phone3 TEXT, phone4 TEXT, phone5 TEXT,
  notes TEXT,
  address TEXT,
  street TEXT,
  zone TEXT,
  fujitsu_zone_id TEXT,
  fujitsu_customer_no INTEGER,
  last_seen TEXT,
  phone_digits TEXT,
  search_text TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS customers_phone_idx ON customers(phone_digits);
CREATE INDEX IF NOT EXISTS customers_pos_idx ON customers(pos_customer_id);

CREATE TABLE IF NOT EXISTS products (
  rowid INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  barcode TEXT,
  item_code TEXT,
  name TEXT,
  normalized_name TEXT,
  price REAL,
  discount_price REAL,
  offer_price REAL,
  is_offer INTEGER,
  last_cost REAL,
  stock_quantity INTEGER,
  is_active INTEGER,
  category TEXT,
  subcategory TEXT,
  category_id TEXT,
  unit TEXT,
  pieces INTEGER,
  is_weight_based INTEGER,
  image_url TEXT,
  updated_at TEXT,
  search_text TEXT NOT NULL DEFAULT '',
  data_json TEXT
);
CREATE INDEX IF NOT EXISTS products_barcode_idx ON products(barcode);

-- Fujitsu suppliers (Supabase app_suppliers; id = sys_supplier.supplierno).
CREATE TABLE IF NOT EXISTS suppliers (
  id INTEGER PRIMARY KEY,
  name TEXT,
  updated_at TEXT
);

CREATE TABLE IF NOT EXISTS staff (
  id TEXT PRIMARY KEY,
  name TEXT,
  username TEXT,
  username_lower TEXT,
  password_hash TEXT,
  role TEXT,
  phone TEXT,
  profile_id TEXT,
  permissions_json TEXT,
  permissions_set INTEGER,
  is_active INTEGER,
  profile_disabled INTEGER,
  updated_at TEXT
);
CREATE INDEX IF NOT EXISTS staff_username_idx ON staff(username_lower);

CREATE TABLE IF NOT EXISTS orders (
  id TEXT PRIMARY KEY,                   -- Supabase orders.id (UUID), never deduped
  created_at TEXT,
  status TEXT,
  customer_name TEXT,
  customer_phone TEXT,
  total_amount REAL,
  pos_receipt_number TEXT,
  fujitsu_order_id TEXT,
  origin TEXT NOT NULL DEFAULT 'cloud',  -- 'cloud' | 'hub'
  cloud_synced INTEGER NOT NULL DEFAULT 1,
  pos_state TEXT,                        -- NULL | 'pending' | 'pushed' | 'failed'
  pos_error TEXT,
  item_count INTEGER NOT NULL DEFAULT 0,
  local_updated_at TEXT,
  search_text TEXT NOT NULL DEFAULT '',
  data_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS orders_created_idx ON orders(created_at);
CREATE INDEX IF NOT EXISTS orders_status_idx ON orders(status);

CREATE TABLE IF NOT EXISTS order_items (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL,
  product_id TEXT,
  quantity INTEGER,
  price_at_time REAL,
  weight_in_grams REAL,
  notes TEXT,
  is_prepared INTEGER,
  created_at TEXT,
  data_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS order_items_order_idx ON order_items(order_id);

CREATE TABLE IF NOT EXISTS order_action_logs (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL,
  created_at TEXT,
  data_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS order_action_logs_order_idx
  ON order_action_logs(order_id);

-- «سجل حركات الطلب» (mirror of public.order_activity_logs).
CREATE TABLE IF NOT EXISTS order_activity_logs (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL,
  action_type TEXT NOT NULL,
  item_name TEXT,
  details TEXT,
  actor_name TEXT,
  actor_role TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS order_activity_logs_order_idx
  ON order_activity_logs(order_id, created_at);

-- Closed POS invoice + comparison (mirror of public.order_fujitsu_invoices).
CREATE TABLE IF NOT EXISTS order_fujitsu_invoices (
  order_id TEXT PRIMARY KEY,
  invoice_code TEXT NOT NULL,
  closed_at TEXT,
  customer_no INTEGER,
  salesdoc TEXT,
  total REAL,
  paid REAL,
  match_status TEXT,
  mismatch_count INTEGER NOT NULL DEFAULT 0,
  match_method TEXT,
  updated_at TEXT,
  data_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS order_fujitsu_invoices_code_idx
  ON order_fujitsu_invoices(invoice_code);

-- Substitute requests (mirror of public.order_item_alternatives).
CREATE TABLE IF NOT EXISTS order_item_alternatives (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL,
  original_order_item_id TEXT,
  status TEXT,
  created_at TEXT,
  available_original_qty REAL NOT NULL DEFAULT 0,
  proposed_substitute_qty REAL,
  data_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS order_item_alternatives_order_idx
  ON order_item_alternatives(order_id);

CREATE TABLE IF NOT EXISTS sync_outbox (
  mutation_id TEXT PRIMARY KEY,
  entity TEXT NOT NULL,
  action TEXT NOT NULL,
  record_id TEXT,
  payload_json TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed
  retry_count INTEGER NOT NULL DEFAULT 0,
  last_error TEXT,
  next_attempt_at REAL NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT
);
CREATE INDEX IF NOT EXISTS sync_outbox_pending_idx
  ON sync_outbox(status, created_at);
CREATE INDEX IF NOT EXISTS sync_outbox_record_idx
  ON sync_outbox(record_id, status);

-- «مشاريع مجلة العروض» (mirror of Supabase public.magazine_projects).
-- Soft delete only; cloud_synced = 0 until the outbox pushed the latest row.
CREATE TABLE IF NOT EXISTS magazine_projects (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  program_ids_json TEXT NOT NULL DEFAULT '[]',
  program_labels_json TEXT NOT NULL DEFAULT '[]',
  state_json TEXT NOT NULL DEFAULT '{}',
  total_pages INTEGER NOT NULL DEFAULT 0,
  saved_pages_count INTEGER NOT NULL DEFAULT 0,
  last_active_page_index INTEGER NOT NULL DEFAULT 0,
  thumbnail_url TEXT,
  created_by TEXT,
  updated_by TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0,
  deleted_at TEXT,
  cloud_synced INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS magazine_projects_live_idx
  ON magazine_projects(is_deleted, updated_at);

CREATE TABLE IF NOT EXISTS sync_state (
  key TEXT PRIMARY KEY,
  value TEXT
);
"""

FTS_SCHEMA = """
CREATE VIRTUAL TABLE IF NOT EXISTS customers_fts
  USING fts5(search_text, tokenize='trigram');
CREATE VIRTUAL TABLE IF NOT EXISTS products_fts
  USING fts5(search_text, tokenize='trigram');
"""


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class HubDB:
    def __init__(self, path: Path) -> None:
        self.path = path
        self._tls = threading.local()
        self.write_lock = threading.RLock()
        self.has_fts = False
        path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    # ------------------------------------------------------------------ conn
    def conn(self) -> sqlite3.Connection:
        c = getattr(self._tls, "conn", None)
        if c is None:
            c = sqlite3.connect(
                str(self.path), timeout=15, check_same_thread=False
            )
            c.row_factory = sqlite3.Row
            c.execute("PRAGMA journal_mode=WAL;")
            c.execute("PRAGMA synchronous=NORMAL;")
            c.execute("PRAGMA foreign_keys=OFF;")
            c.execute("PRAGMA busy_timeout=15000;")
            self._tls.conn = c
        return c

    @contextmanager
    def tx(self) -> Iterator[sqlite3.Connection]:
        """Serialized write transaction (atomic, rolls back on error)."""
        with self.write_lock:
            c = self.conn()
            c.execute("BEGIN IMMEDIATE")
            try:
                yield c
            except BaseException:
                c.execute("ROLLBACK")
                raise
            else:
                c.execute("COMMIT")

    def _init_schema(self) -> None:
        c = self.conn()
        c.executescript(SCHEMA)
        self._add_missing_columns(
            c,
            "customers",
            {
                "is_deleted": "INTEGER NOT NULL DEFAULT 0",
                "deleted_at": "TEXT",
                "deleted_by": "TEXT",
            },
        )
        # «المورد» filter: ",11,23," so `LIKE '%,11,%'` matches one supplier.
        self._add_missing_columns(c, "products", {"supplier_nos": "TEXT"})
        self._add_missing_columns(
            c,
            "orders",
            {
                "daily_order_number": "INTEGER",
                "items_updated_by": "TEXT",
                "cancelled_preparer_name": "TEXT",
            },
        )
        self._add_missing_columns(c, "order_items", {"added_by": "TEXT"})
        try:
            c.executescript(FTS_SCHEMA)
            self.has_fts = True
        except sqlite3.OperationalError:
            self.has_fts = False
        c.commit()

    @staticmethod
    def _add_missing_columns(
        c: sqlite3.Connection, table: str, columns: dict[str, str]
    ) -> None:
        have = {str(r[1]) for r in c.execute(f"PRAGMA table_info({table})")}
        for name, decl in columns.items():
            if name not in have:
                c.execute(f"ALTER TABLE {table} ADD COLUMN {name} {decl}")

    def query(self, sql: str, params: Iterable[Any] = ()) -> list[dict[str, Any]]:
        cur = self.conn().execute(sql, tuple(params))
        return [dict(r) for r in cur.fetchall()]

    def scalar(self, sql: str, params: Iterable[Any] = ()) -> Any:
        row = self.conn().execute(sql, tuple(params)).fetchone()
        return None if row is None else row[0]

    # ------------------------------------------------------------ sync_state
    def get_state(self, key: str, default: Optional[str] = None) -> Optional[str]:
        v = self.scalar("SELECT value FROM sync_state WHERE key = ?", (key,))
        return default if v is None else str(v)

    def set_state(self, key: str, value: Any) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO sync_state(key, value) VALUES(?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, None if value is None else str(value)),
            )

    # --------------------------------------------------------------- outbox
    def enqueue(
        self,
        c: sqlite3.Connection,
        *,
        entity: str,
        action: str,
        record_id: Optional[str],
        payload: dict[str, Any],
    ) -> str:
        """Queue one idempotent cloud mutation inside the caller's tx."""
        mutation_id = str(uuid.uuid4())
        c.execute(
            "INSERT INTO sync_outbox(mutation_id, entity, action, record_id, "
            "payload_json, status, created_at, next_attempt_at) "
            "VALUES(?, ?, ?, ?, ?, 'pending', ?, 0)",
            (
                mutation_id,
                entity,
                action,
                record_id,
                json.dumps(payload, ensure_ascii=False, default=str),
                utc_now_iso(),
            ),
        )
        return mutation_id

    def pending_record_ids(self) -> set[str]:
        """Rows the cloud pull must not overwrite (unsynced local edits)."""
        rows = self.conn().execute(
            "SELECT DISTINCT record_id FROM sync_outbox "
            "WHERE status IN ('pending', 'failed') AND record_id IS NOT NULL"
        ).fetchall()
        return {str(r[0]) for r in rows}

    def pending_outbox_count(self) -> int:
        return int(
            self.scalar(
                "SELECT COUNT(*) FROM sync_outbox "
                "WHERE status IN ('pending', 'failed')"
            )
            or 0
        )


def monotonic_ms() -> int:
    return int(time.monotonic() * 1000)
