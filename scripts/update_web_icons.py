#!/usr/bin/env python3
"""Regenerates the web/PWA icons from assets/images/logo_source.*

Accepts logo_source.png / .webp / .jpg. Crops to the non-background content,
makes near-white pixels transparent, then writes square web icons.

Usage (from the repo root):  python scripts/update_web_icons.py
Requires Pillow and numpy (pip install pillow numpy).
"""

from __future__ import annotations

from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
IMAGES = ROOT / "assets" / "images"
WEB = ROOT / "web"
ICONS = WEB / "icons"

# Near-white background threshold (all RGB channels ≥ this → transparent).
WHITE_MIN = 245
# Extra padding around the detected content (fraction of the longer side).
PAD_RATIO = 0.06
# Maskable "safe zone" scale (logo inside ~80 % of the canvas).
MASKABLE_SCALE = 0.80


def resolve_source() -> Path:
    for name in (
        "logo_source.png",
        "logo_source.webp",
        "logo_source.jpg",
        "logo_source.jpeg",
    ):
        path = IMAGES / name
        if path.is_file():
            return path
    raise FileNotFoundError(
        f"No logo_source.(png|webp|jpg) under {IMAGES}"
    )


def content_badge(image: Image.Image) -> Image.Image:
    """Square RGBA crop of the logo with white background made transparent."""
    rgba = image.convert("RGBA")
    arr = np.asarray(rgba)
    rgb = arr[:, :, :3]
    alpha = arr[:, :, 3]

    # Treat near-white (and already-transparent) as background.
    white = (rgb.min(axis=2) >= WHITE_MIN) | (alpha < 8)
    content = ~white
    if not content.any():
        # Fallback: whole image as opaque square.
        side = max(rgba.size)
        canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
        ox = (side - rgba.width) // 2
        oy = (side - rgba.height) // 2
        canvas.paste(rgba, (ox, oy))
        return canvas

    ys, xs = np.where(content)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    pad = int(round(max(y1 - y0, x1 - x0) * PAD_RATIO))
    y0 = max(0, y0 - pad)
    x0 = max(0, x0 - pad)
    y1 = min(rgba.height, y1 + pad)
    x1 = min(rgba.width, x1 + pad)

    crop = rgba.crop((x0, y0, x1, y1))
    crop_arr = np.asarray(crop).copy()
    bg = crop_arr[:, :, :3].min(axis=2) >= WHITE_MIN
    crop_arr[bg, 3] = 0
    # Soften remaining near-white fringe.
    soft = (crop_arr[:, :, :3].min(axis=2) >= WHITE_MIN - 15) & (crop_arr[:, :, 3] > 0)
    crop_arr[soft, 3] = (crop_arr[soft, 3].astype(np.float32) * 0.35).astype(np.uint8)
    cropped = Image.fromarray(crop_arr, "RGBA")

    side = max(cropped.size)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    ox = (side - cropped.width) // 2
    oy = (side - cropped.height) // 2
    canvas.paste(cropped, (ox, oy), cropped)
    return canvas


def scaled(badge: Image.Image, size: int) -> Image.Image:
    return badge.resize((size, size), Image.LANCZOS)


def maskable(badge: Image.Image, size: int) -> Image.Image:
    """Logo inside the maskable safe zone on a transparent canvas."""
    inner = int(round(size * MASKABLE_SCALE))
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    offset = (size - inner) // 2
    canvas.paste(scaled(badge, inner), (offset, offset), scaled(badge, inner))
    return canvas


def main() -> None:
    source_path = resolve_source()
    source = Image.open(source_path)
    print(f"source: {source_path.relative_to(ROOT)} {source.size} {source.mode}")
    badge = content_badge(source)
    ICONS.mkdir(parents=True, exist_ok=True)

    # Avoid double-resize in maskable().
    def maskable_once(size: int) -> Image.Image:
        inner = int(round(size * MASKABLE_SCALE))
        canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        offset = (size - inner) // 2
        icon = scaled(badge, inner)
        canvas.paste(icon, (offset, offset), icon)
        return canvas

    outputs = {
        ICONS / "Icon-512.png": scaled(badge, 512),
        ICONS / "Icon-192.png": scaled(badge, 192),
        ICONS / "Icon-maskable-512.png": maskable_once(512),
        ICONS / "Icon-maskable-192.png": maskable_once(192),
        WEB / "favicon.png": scaled(badge, 64),
    }
    for path, image in outputs.items():
        image.save(path, optimize=True)
        print(f"wrote {path.relative_to(ROOT)} {image.size}")


if __name__ == "__main__":
    main()
