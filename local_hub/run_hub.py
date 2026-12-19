"""Start the Safeer Local Hub (run from anywhere; paths resolve to this folder)."""

from __future__ import annotations

import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
os.chdir(HERE)

from hub.app import lan_ipv4_addresses  # noqa: E402
from hub.config import load_settings  # noqa: E402


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # Arabic in the Windows console
    settings = load_settings()
    print("=" * 66)
    print(" Safeer Local Hub")
    print("=" * 66)
    print(f" DB      : {settings.db_path}")
    print(f" Web     : {settings.web_dir}")
    print(f" Bridge  : {settings.bridge_dir}")
    print(
        " POS loops (orders/promos/products): "
        f"{int(settings.run_orders_bridge)}/{int(settings.run_promo_sync)}/"
        f"{int(settings.run_product_sync)}"
        + ("   [DRY RUN — no Supabase / Fujitsu writes]" if settings.dry_run else "")
    )
    print("-" * 66)
    print(" افتح على أجهزة المحل والموبايلات:")
    ips = lan_ipv4_addresses()
    for ip in ips or ["<LAN-IP>"]:
        print(f"   http://{ip}:{settings.port}")
    print(f"   http://127.0.0.1:{settings.port}   (هذا الجهاز)")
    print("=" * 66, flush=True)

    import uvicorn

    uvicorn.run(
        "hub.app:app",
        host=settings.host,
        port=settings.port,
        log_level="warning",
        access_log=False,
    )


if __name__ == "__main__":
    main()
