"""Supabase access for the hub + online/offline detection with backoff."""

from __future__ import annotations

import importlib
import sys
import threading
import time
from pathlib import Path
from typing import Any, Callable, Optional, TypeVar

import httpx

from .config import Settings

_T = TypeVar("_T")

_NETWORK_TOKENS = (
    "timed out",
    "timeout",
    "connecterror",
    "connecttimeout",
    "readtimeout",
    "name or service not known",
    "getaddrinfo",
    "nodename nor servname",
    "temporary failure in name resolution",
    "network is unreachable",
    "connection refused",
    "connection reset",
    "connection aborted",
    "remoteprotocolerror",
    "server disconnected",
    "10035",
    "10051",
    "10060",
    "10061",
    "11001",
)


def is_network_error(exc: BaseException) -> bool:
    if isinstance(exc, (httpx.TransportError, TimeoutError, ConnectionError, OSError)):
        return True
    text = f"{type(exc).__name__} {exc}".lower()
    return any(tok in text for tok in _NETWORK_TOKENS)


def import_bridge_module(bridge_dir: Path, name: str) -> Any:
    """Import one existing bridge script (sync_*.py) from [bridge_dir]."""
    path = str(bridge_dir)
    if path not in sys.path:
        sys.path.insert(0, path)
    return importlib.import_module(name)


class Cloud:
    """Thread-safe-enough Supabase wrapper: one client per thread."""

    def __init__(self, settings: Settings) -> None:
        url, key = settings.supabase_url, settings.supabase_key
        if not url or not key:
            bridge = import_bridge_module(settings.bridge_dir, "sync_orders_to_fujitsu")
            url = url or str(getattr(bridge, "SUPABASE_URL", ""))
            key = key or str(getattr(bridge, "SUPABASE_KEY", ""))
        if not url or not key:
            raise RuntimeError(
                "Supabase URL / service key missing (set them in local_hub/.env)"
            )
        self.url = url.rstrip("/")
        self._key = key
        self._tls = threading.local()
        self._lock = threading.Lock()
        self.online = False
        self.last_ok_at: Optional[float] = None
        self.last_error: Optional[str] = None
        self._backoff_until = 0.0
        self._backoff = 0.0

    # ----------------------------------------------------------- clients
    def client(self) -> Any:
        c = getattr(self._tls, "client", None)
        if c is None:
            from supabase import create_client
            from supabase.lib.client_options import SyncClientOptions

            http = httpx.Client(
                http2=False, timeout=httpx.Timeout(20.0, connect=4.0)
            )
            c = create_client(
                self.url, self._key, options=SyncClientOptions(httpx_client=http)
            )
            self._tls.client = c
        return c

    def _reset_client(self) -> None:
        c = getattr(self._tls, "client", None)
        self._tls.client = None
        try:
            opts = getattr(c, "options", None)
            http = getattr(opts, "httpx_client", None) if opts else None
            if http is not None:
                http.close()
        except Exception:
            pass

    # ------------------------------------------------------------ health
    def probe(self) -> bool:
        """Cheap reachability check (no data)."""
        try:
            r = httpx.get(
                f"{self.url}/rest/v1/",
                headers={"apikey": self._key},
                timeout=httpx.Timeout(4.0, connect=3.0),
            )
            ok = r.status_code < 500
        except Exception as exc:
            self._mark_offline(exc)
            return False
        if ok:
            self._mark_online()
        else:
            self._mark_offline(RuntimeError(f"HTTP {r.status_code}"))
        return ok

    def in_backoff(self) -> bool:
        return time.monotonic() < self._backoff_until

    def _mark_online(self) -> None:
        with self._lock:
            self.online = True
            self.last_ok_at = time.time()
            self.last_error = None
            self._backoff = 0.0
            self._backoff_until = 0.0

    def _mark_offline(self, exc: BaseException) -> None:
        with self._lock:
            self.online = False
            self.last_error = str(exc)[:300]
            self._backoff = min(30.0, max(2.0, self._backoff * 2 or 2.0))
            self._backoff_until = time.monotonic() + self._backoff

    def call(self, fn: Callable[[Any], _T]) -> _T:
        """Run [fn(client)]; network failures flip the hub to offline."""
        try:
            out = fn(self.client())
        except Exception as exc:
            if is_network_error(exc):
                self._reset_client()
                self._mark_offline(exc)
            raise
        self._mark_online()
        return out

    # ----------------------------------------------------------- storage
    def storage_upload(
        self, bucket: str, path: str, data: bytes, content_type: str
    ) -> None:
        """Upserts one object into a Storage bucket (service key)."""
        try:
            r = httpx.post(
                f"{self.url}/storage/v1/object/{bucket}/{path}",
                headers={
                    "apikey": self._key,
                    "Authorization": f"Bearer {self._key}",
                    "Content-Type": content_type,
                    "x-upsert": "true",
                },
                content=data,
                timeout=httpx.Timeout(60.0, connect=4.0),
            )
        except Exception as exc:
            if is_network_error(exc):
                self._mark_offline(exc)
            raise
        if r.status_code >= 400:
            raise RuntimeError(f"storage upload HTTP {r.status_code}: {r.text[:200]}")
        self._mark_online()

    def storage_download_public(self, bucket: str, path: str) -> Optional[bytes]:
        try:
            r = httpx.get(
                f"{self.url}/storage/v1/object/public/{bucket}/{path}",
                timeout=httpx.Timeout(30.0, connect=4.0),
            )
        except Exception as exc:
            if is_network_error(exc):
                self._mark_offline(exc)
            raise
        if r.status_code == 404 or r.status_code == 400:
            return None
        if r.status_code >= 400:
            raise RuntimeError(f"storage download HTTP {r.status_code}")
        self._mark_online()
        return r.content

    def select_all(
        self,
        table: str,
        columns: str = "*",
        *,
        build: Optional[Callable[[Any], Any]] = None,
        page_size: int = 1000,
        order: str = "id",
    ) -> list[dict[str, Any]]:
        """Paginated SELECT (PostgREST caps responses at 1000 rows)."""
        out: list[dict[str, Any]] = []
        start = 0
        while True:
            def _run(c: Any, start: int = start) -> list[dict[str, Any]]:
                q = c.table(table).select(columns)
                if build is not None:
                    q = build(q)
                q = q.order(order).range(start, start + page_size - 1)
                return list(q.execute().data or [])

            batch = self.call(_run)
            out.extend(batch)
            if len(batch) < page_size:
                return out
            start += page_size
