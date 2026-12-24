"""Hub settings from `local_hub/.env` (all paths relative to `local_hub/`)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

HUB_ROOT = Path(__file__).resolve().parent.parent


def _load_env() -> None:
    env_file = HUB_ROOT / ".env"
    if not env_file.exists():
        return
    try:
        from dotenv import load_dotenv

        load_dotenv(env_file, override=False)
    except ImportError:
        for raw in env_file.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            os.environ.setdefault(key.strip(), value.strip())


def _flag(name: str, default: bool) -> bool:
    raw = os.environ.get(name, "").strip().lower()
    if not raw:
        return default
    return raw in ("1", "true", "yes", "on")


def _float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, "") or default)
    except ValueError:
        return default


def _path(name: str, default: str) -> Path:
    raw = os.environ.get(name, "").strip() or default
    p = Path(raw)
    return p if p.is_absolute() else (HUB_ROOT / p).resolve()


@dataclass(frozen=True)
class Settings:
    host: str
    port: int
    db_path: Path
    web_dir: Path
    bridge_dir: Path
    supabase_url: str
    supabase_key: str
    run_orders_bridge: bool
    run_promo_sync: bool
    run_product_sync: bool
    dry_run: bool
    pull_interval: float
    orders_history_days: int
    products_refresh_minutes: float
    customers_refresh_minutes: float
    session_secret: str
    magazine_assets_dir: Path


def load_settings() -> Settings:
    _load_env()
    dry_run = _flag("HUB_DRY_RUN", False)
    return Settings(
        host=os.environ.get("HUB_HOST", "0.0.0.0").strip() or "0.0.0.0",
        port=int(_float("HUB_PORT", 8000)),
        db_path=_path("HUB_DB_PATH", "safeer_local_hub.db"),
        web_dir=_path("HUB_WEB_DIR", "../build/web"),
        bridge_dir=_path("HUB_BRIDGE_DIR", ".."),
        supabase_url=os.environ.get("SUPABASE_URL", "").strip(),
        supabase_key=os.environ.get("SUPABASE_SERVICE_KEY", "").strip(),
        run_orders_bridge=_flag("HUB_RUN_ORDERS_BRIDGE", True) and not dry_run,
        run_promo_sync=_flag("HUB_RUN_PROMO_SYNC", True) and not dry_run,
        run_product_sync=_flag("HUB_RUN_PRODUCT_SYNC", True) and not dry_run,
        dry_run=dry_run,
        pull_interval=max(1.0, _float("HUB_PULL_INTERVAL", 2.5)),
        orders_history_days=int(_float("HUB_ORDERS_HISTORY_DAYS", 14)),
        products_refresh_minutes=max(1.0, _float("HUB_PRODUCTS_REFRESH_MINUTES", 10)),
        customers_refresh_minutes=max(
            1.0, _float("HUB_CUSTOMERS_REFRESH_MINUTES", 30)
        ),
        session_secret=os.environ.get("HUB_SESSION_SECRET", "").strip(),
        magazine_assets_dir=_path("HUB_MAGAZINE_ASSETS_DIR", "magazine_assets"),
    )
