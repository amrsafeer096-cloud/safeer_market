#!/usr/bin/env python3
"""Regenerates the web/PWA icons from assets/images/logo_source.*

Accepts logo_source.png / .webp / .jpg. Crops to the logo content, centers it
on a solid white (#FFFFFF) square — never transparent — and writes RGB PNGs.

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

WHITE = (255, 255, 255)
# Near-white used only to detect content bounds (not removed from output).
WHITE_DETECT = 245
# Extra padding around the detected content (fraction of the longer side).
PAD_RATIO = 0.08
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


def flatten_on_white(image: Image.Image) -> Image.Image:
    """Composite any alpha onto a solid white RGB canvas."""
    rgba = image.convert("RGBA")
    bg = Image.new("RGBA", rgba.size, (*WHITE, 255))
    return Image.alpha_composite(bg, rgba).convert("RGB")


def content_badge(image: Image.Image) -> Image.Image:
    """Square RGB crop of the logo centered on solid white."""
    flat = flatten_on_white(image)
    arr = np.asarray(flat)
    # Content = not near-white (for cropping only).
    content = arr.min(axis=2) < WHITE_DETECT
    if not content.any():
        side = max(flat.size)
        canvas = Image.new("RGB", (side, side), WHITE)
        ox = (side - flat.width) // 2
        oy = (side - flat.height) // 2
        canvas.paste(flat, (ox, oy))
        return canvas

    ys, xs = np.where(content)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    pad = int(round(max(y1 - y0, x1 - x0) * PAD_RATIO))
    y0 = max(0, y0 - pad)
    x0 = max(0, x0 - pad)
    y1 = min(flat.height, y1 + pad)
    x1 = min(flat.width, x1 + pad)

    crop = flat.crop((x0, y0, x1, y1))
    side = max(crop.size)
    canvas = Image.new("RGB", (side, side), WHITE)
    ox = (side - crop.width) // 2
    oy = (side - crop.height) // 2
    canvas.paste(crop, (ox, oy))
    return canvas


def scaled(badge: Image.Image, size: int) -> Image.Image:
    return badge.resize((size, size), Image.LANCZOS).convert("RGB")


def maskable(badge: Image.Image, size: int) -> Image.Image:
    """Logo inside the maskable safe zone on a solid white square."""
    inner = int(round(size * MASKABLE_SCALE))
    canvas = Image.new("RGB", (size, size), WHITE)
    icon = scaled(badge, inner)
    offset = (size - inner) // 2
    canvas.paste(icon, (offset, offset))
    return canvas


def main() -> None:
    source_path = resolve_source()
    source = Image.open(source_path)
    print(f"source: {source_path.relative_to(ROOT)} {source.size} {source.mode}")
    badge = content_badge(source)
    ICONS.mkdir(parents=True, exist_ok=True)

    outputs = {
        ICONS / "Icon-512.png": scaled(badge, 512),
        ICONS / "Icon-192.png": scaled(badge, 192),
        ICONS / "Icon-maskable-512.png": maskable(badge, 512),
        ICONS / "Icon-maskable-192.png": maskable(badge, 192),
        WEB / "favicon.png": scaled(badge, 64),
    }
    for path, image in outputs.items():
        # Force opaque RGB PNG (no alpha channel).
        image.convert("RGB").save(path, optimize=True)
        print(f"wrote {path.relative_to(ROOT)} {image.size} mode={image.mode}")


if __name__ == "__main__":
    main()
