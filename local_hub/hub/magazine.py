"""«حفظ واستكمال مشاريع المجلة»: Magazine Studio projects on the hub.

Projects live in SQLite (`magazine_projects`, same columns as Supabase) and
are pushed to Supabase through `sync_outbox` (upsert of the latest local row,
so replays are idempotent). Images are files under `magazine_assets/` keyed
`<project_id>/<content-hash>.<ext>`, the same path the cloud keeps in the
public `magazines` bucket (`magazine_assets/<project_id>/<file>`).

Soft delete only: rows are never removed locally or in the cloud.
"""

from __future__ import annotations

import json
import re
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

from .cloud import Cloud
from .db import HubDB, utc_now_iso

CLOUD_TABLE = "magazine_projects"
CLOUD_BUCKET = "magazines"
CLOUD_PREFIX = "magazine_assets"
PULL_EVERY_SECONDS = 20.0
MAX_ASSET_BYTES = 15 * 1024 * 1024

_SAFE_ID = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_SAFE_FILE = re.compile(r"^[A-Za-z0-9_-]{1,80}\.(png|jpe?g|webp|gif)$")

LIST_COLUMNS = (
    "id, title, program_ids_json, program_labels_json, total_pages, "
    "saved_pages_count, last_active_page_index, thumbnail_url, created_by, "
    "updated_by, created_at, updated_at"
)

CONTENT_TYPES = {
    "png": "image/png",
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "webp": "image/webp",
    "gif": "image/gif",
}


class MagazineError(Exception):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


def _epoch(value: Any) -> float:
    text = str(value or "").strip()
    if not text:
        return 0.0
    try:
        dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return 0.0
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()


def _json_list(raw: Any) -> list[Any]:
    if isinstance(raw, list):
        return raw
    try:
        value = json.loads(raw or "[]")
    except (TypeError, ValueError):
        return []
    return value if isinstance(value, list) else []


def _int(raw: Any, default: int = 0) -> int:
    try:
        return int(raw)
    except (TypeError, ValueError):
        return default


def safe_project_id(raw: Any) -> str:
    text = str(raw or "").strip()
    if not _SAFE_ID.match(text):
        raise MagazineError(422, "invalid_project_id", "معرّف المشروع غير صالح")
    return text


def safe_asset_name(raw: Any) -> str:
    text = str(raw or "").strip().lower()
    if not _SAFE_FILE.match(text):
        raise MagazineError(422, "invalid_asset_name", "اسم ملف الصورة غير صالح")
    return text


class MagazineStore:
    def __init__(self, db: HubDB, cloud: Cloud, assets_dir: Path) -> None:
        self.db = db
        self.cloud = cloud
        self.assets_dir = assets_dir
        self.assets_dir.mkdir(parents=True, exist_ok=True)
        self._last_pull = 0.0
        self.last_error: Optional[str] = None

    # ------------------------------------------------------------- shape
    @staticmethod
    def _summary(row: dict[str, Any]) -> dict[str, Any]:
        return {
            "id": row["id"],
            "title": row.get("title") or "",
            "program_ids": _json_list(row.get("program_ids_json")),
            "program_labels": _json_list(row.get("program_labels_json")),
            "total_pages": _int(row.get("total_pages")),
            "saved_pages_count": _int(row.get("saved_pages_count")),
            "last_active_page_index": _int(row.get("last_active_page_index")),
            "thumbnail_url": row.get("thumbnail_url"),
            "created_by": row.get("created_by"),
            "updated_by": row.get("updated_by"),
            "created_at": row.get("created_at"),
            "updated_at": row.get("updated_at"),
        }

    def _full(self, row: dict[str, Any]) -> dict[str, Any]:
        try:
            state = json.loads(row.get("state_json") or "{}")
        except ValueError:
            state = {}
        return {**self._summary(row), "state_json": state}

    def _local(self, project_id: str) -> Optional[dict[str, Any]]:
        rows = self.db.query(
            "SELECT * FROM magazine_projects WHERE id = ?", (project_id,)
        )
        return rows[0] if rows else None

    def _cloud_row(self, row: dict[str, Any]) -> dict[str, Any]:
        try:
            state = json.loads(row.get("state_json") or "{}")
        except ValueError:
            state = {}
        return {
            "id": row["id"],
            "title": row.get("title") or "مجلة عروض",
            "program_ids": _json_list(row.get("program_ids_json")),
            "program_labels": _json_list(row.get("program_labels_json")),
            "state_json": state,
            "total_pages": _int(row.get("total_pages")),
            "saved_pages_count": _int(row.get("saved_pages_count")),
            "last_active_page_index": _int(row.get("last_active_page_index")),
            "thumbnail_url": row.get("thumbnail_url"),
            "created_by": row.get("created_by"),
            "updated_by": row.get("updated_by"),
            "created_at": row.get("created_at"),
            "updated_at": row.get("updated_at"),
            "is_deleted": bool(row.get("is_deleted")),
            "deleted_at": row.get("deleted_at"),
        }

    # ------------------------------------------------------------- reads
    def list_projects(self) -> list[dict[str, Any]]:
        self.pull_if_due()
        rows = self.db.query(
            f"SELECT {LIST_COLUMNS} FROM magazine_projects "
            "WHERE COALESCE(is_deleted, 0) = 0 ORDER BY updated_at DESC"
        )
        return [self._summary(r) for r in rows]

    def get_project(self, project_id: str) -> dict[str, Any]:
        project_id = safe_project_id(project_id)
        row = self._local(project_id)
        if row is None and self.cloud.online:
            self._pull_one(project_id)
            row = self._local(project_id)
        if row is None or _int(row.get("is_deleted")) == 1:
            raise MagazineError(404, "project_not_found", "المشروع غير موجود")
        return self._full(row)

    # ------------------------------------------------------------ writes
    def save_project(
        self,
        body: dict[str, Any],
        staff: dict[str, Any],
        project_id: Optional[str] = None,
    ) -> dict[str, Any]:
        project_id = safe_project_id(project_id or body.get("id") or uuid.uuid4())
        state = body.get("state_json")
        if not isinstance(state, dict):
            state = {}
        actor = str(body.get("updated_by") or staff.get("name") or "").strip() or None
        now = utc_now_iso()
        existing = self._local(project_id)
        title = str(body.get("title") or "").strip() or (
            existing.get("title") if existing else None
        ) or "مجلة عروض"
        values = {
            "title": title,
            "program_ids_json": json.dumps(
                [str(p) for p in body.get("program_ids") or []], ensure_ascii=False
            ),
            "program_labels_json": json.dumps(
                [str(p) for p in body.get("program_labels") or []], ensure_ascii=False
            ),
            "state_json": json.dumps(state, ensure_ascii=False),
            "total_pages": _int(body.get("total_pages")),
            "saved_pages_count": _int(body.get("saved_pages_count")),
            "last_active_page_index": _int(body.get("last_active_page_index")),
            "thumbnail_url": body.get("thumbnail_url"),
            "updated_by": actor,
            "updated_at": now,
            "cloud_synced": 0,
        }
        with self.db.tx() as c:
            if existing is None:
                c.execute(
                    "INSERT INTO magazine_projects(id, title, program_ids_json, "
                    "program_labels_json, state_json, total_pages, "
                    "saved_pages_count, last_active_page_index, thumbnail_url, "
                    "created_by, updated_by, created_at, updated_at, is_deleted, "
                    "deleted_at, cloud_synced) "
                    "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, NULL, 0)",
                    (
                        project_id,
                        values["title"],
                        values["program_ids_json"],
                        values["program_labels_json"],
                        values["state_json"],
                        values["total_pages"],
                        values["saved_pages_count"],
                        values["last_active_page_index"],
                        values["thumbnail_url"],
                        str(body.get("created_by") or actor or "") or None,
                        actor,
                        now,
                        now,
                    ),
                )
            else:
                # Partial PUT (e.g. «تعديل الاسم»): only overwrite what was sent.
                sent = {
                    "title": "title",
                    "program_ids_json": "program_ids",
                    "program_labels_json": "program_labels",
                    "state_json": "state_json",
                    "total_pages": "total_pages",
                    "saved_pages_count": "saved_pages_count",
                    "last_active_page_index": "last_active_page_index",
                    "thumbnail_url": "thumbnail_url",
                }
                for column, key in sent.items():
                    if key not in body:
                        values.pop(column)
                sets = ", ".join(f"{k} = ?" for k in values)
                c.execute(
                    f"UPDATE magazine_projects SET {sets} WHERE id = ?",
                    (*values.values(), project_id),
                )
            self._enqueue_upsert(c, project_id)
        row = self._local(project_id)
        assert row is not None
        return self._summary(row)

    def soft_delete(self, project_id: str, staff: dict[str, Any]) -> dict[str, Any]:
        project_id = safe_project_id(project_id)
        if self._local(project_id) is None:
            raise MagazineError(404, "project_not_found", "المشروع غير موجود")
        now = utc_now_iso()
        actor = str(staff.get("name") or "").strip() or None
        with self.db.tx() as c:
            c.execute(
                "UPDATE magazine_projects SET is_deleted = 1, deleted_at = ?, "
                "updated_at = ?, updated_by = COALESCE(?, updated_by), "
                "cloud_synced = 0 WHERE id = ?",
                (now, now, actor, project_id),
            )
            self._enqueue_upsert(c, project_id)
        return {"ok": True, "id": project_id, "deleted_at": now}

    def _enqueue_upsert(self, c: Any, project_id: str) -> None:
        record = f"magazine:{project_id}"
        # One pending push per project is enough: it sends the latest row.
        pending = c.execute(
            "SELECT 1 FROM sync_outbox WHERE record_id = ? AND status = 'pending' "
            "AND entity = 'magazine_projects' LIMIT 1",
            (record,),
        ).fetchone()
        if pending is None:
            self.db.enqueue(
                c,
                entity="magazine_projects",
                action="upsert",
                record_id=record,
                payload={"id": project_id},
            )

    # ------------------------------------------------------------ assets
    def asset_path(self, project_id: str, name: str) -> Path:
        return self.assets_dir / safe_project_id(project_id) / safe_asset_name(name)

    def save_asset(self, project_id: str, name: str, data: bytes) -> dict[str, Any]:
        if not data:
            raise MagazineError(422, "empty_asset", "الصورة فارغة")
        if len(data) > MAX_ASSET_BYTES:
            raise MagazineError(413, "asset_too_large", "الصورة أكبر من المسموح")
        path = self.asset_path(project_id, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        if not path.exists():
            tmp = path.with_suffix(path.suffix + ".part")
            tmp.write_bytes(data)
            tmp.replace(path)
        record = f"magazine_asset:{project_id}/{path.name}"
        with self.db.tx() as c:
            seen = c.execute(
                "SELECT 1 FROM sync_outbox WHERE record_id = ? LIMIT 1", (record,)
            ).fetchone()
            if seen is None:
                self.db.enqueue(
                    c,
                    entity="magazine_assets",
                    action="upload",
                    record_id=record,
                    payload={"project_id": project_id, "name": path.name},
                )
        return {"ref": f"asset:{project_id}/{path.name}", "bytes": len(data)}

    def read_asset(self, project_id: str, name: str) -> Optional[Path]:
        path = self.asset_path(project_id, name)
        if path.exists():
            return path
        if not self.cloud.online:
            return None
        try:
            data = self.cloud.storage_download_public(
                CLOUD_BUCKET, f"{CLOUD_PREFIX}/{project_id}/{path.name}"
            )
        except Exception as exc:
            self.last_error = f"asset download: {exc}"[:300]
            return None
        if not data:
            return None
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    @staticmethod
    def content_type(name: str) -> str:
        return CONTENT_TYPES.get(name.rsplit(".", 1)[-1].lower(), "application/octet-stream")

    # ------------------------------------------------------- outbox push
    def push_project(self, project_id: str) -> None:
        row = self._local(project_id)
        if row is None:
            return
        payload = self._cloud_row(row)
        stamp = row.get("updated_at")
        self.cloud.call(
            lambda c: c.table(CLOUD_TABLE).upsert(payload, on_conflict="id").execute()
        )
        with self.db.tx() as c:
            c.execute(
                "UPDATE magazine_projects SET cloud_synced = 1 "
                "WHERE id = ? AND updated_at = ?",
                (project_id, stamp),
            )

    def push_asset(self, project_id: str, name: str) -> None:
        path = self.asset_path(project_id, name)
        if not path.exists():
            return
        self.cloud.storage_upload(
            CLOUD_BUCKET,
            f"{CLOUD_PREFIX}/{project_id}/{path.name}",
            path.read_bytes(),
            self.content_type(path.name),
        )

    # --------------------------------------------------------- cloud pull
    def pull_if_due(self) -> None:
        if not self.cloud.online:
            return
        now = time.monotonic()
        if now - self._last_pull < PULL_EVERY_SECONDS:
            return
        self._last_pull = now
        try:
            self.pull()
        except Exception as exc:
            self.last_error = f"pull: {exc}"[:300]

    def pull(self) -> int:
        """Brings cloud-only / newer cloud projects into SQLite (never over
        unsynced local edits)."""
        remote = self.cloud.call(
            lambda c: list(
                c.table(CLOUD_TABLE)
                .select("id, updated_at")
                .order("updated_at", desc=True)
                .limit(500)
                .execute()
                .data
                or []
            )
        )
        pending = self.db.pending_record_ids()
        local = {
            r["id"]: r
            for r in self.db.query(
                "SELECT id, updated_at, cloud_synced FROM magazine_projects"
            )
        }
        pulled = 0
        for r in remote:
            pid = str(r.get("id") or "")
            if not pid or f"magazine:{pid}" in pending:
                continue
            mine = local.get(pid)
            if mine is not None and (
                _int(mine.get("cloud_synced")) == 0
                or _epoch(mine.get("updated_at")) >= _epoch(r.get("updated_at"))
            ):
                continue
            if self._pull_one(pid):
                pulled += 1
        return pulled

    def _pull_one(self, project_id: str) -> bool:
        rows = self.cloud.call(
            lambda c: list(
                c.table(CLOUD_TABLE).select("*").eq("id", project_id).limit(1).execute().data
                or []
            )
        )
        if not rows:
            return False
        r = rows[0]
        values = (
            str(r.get("title") or "مجلة عروض"),
            json.dumps(r.get("program_ids") or [], ensure_ascii=False),
            json.dumps(r.get("program_labels") or [], ensure_ascii=False),
            json.dumps(r.get("state_json") or {}, ensure_ascii=False),
            _int(r.get("total_pages")),
            _int(r.get("saved_pages_count")),
            _int(r.get("last_active_page_index")),
            r.get("thumbnail_url"),
            r.get("created_by"),
            r.get("updated_by"),
            r.get("created_at") or utc_now_iso(),
            r.get("updated_at") or utc_now_iso(),
            1 if r.get("is_deleted") else 0,
            r.get("deleted_at"),
        )
        with self.db.tx() as c:
            c.execute(
                "INSERT INTO magazine_projects(title, program_ids_json, "
                "program_labels_json, state_json, total_pages, saved_pages_count, "
                "last_active_page_index, thumbnail_url, created_by, updated_by, "
                "created_at, updated_at, is_deleted, deleted_at, cloud_synced, id) "
                "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?) "
                "ON CONFLICT(id) DO UPDATE SET title = excluded.title, "
                "program_ids_json = excluded.program_ids_json, "
                "program_labels_json = excluded.program_labels_json, "
                "state_json = excluded.state_json, "
                "total_pages = excluded.total_pages, "
                "saved_pages_count = excluded.saved_pages_count, "
                "last_active_page_index = excluded.last_active_page_index, "
                "thumbnail_url = excluded.thumbnail_url, "
                "updated_by = excluded.updated_by, "
                "updated_at = excluded.updated_at, "
                "is_deleted = excluded.is_deleted, "
                "deleted_at = excluded.deleted_at, cloud_synced = 1",
                (*values, project_id),
            )
        return True
