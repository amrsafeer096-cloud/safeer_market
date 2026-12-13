"""Build a solid oval Safeer medallion PNG for the splash / 3D spin.

Outside the oval ring: fully transparent (no white rectangular plate).
Inside the oval ring: fully opaque warm ivory face (#FFFDF8) with the
emblem art recolored to metallic gold tones so waves never show through.
"""

from __future__ import annotations

from collections import deque
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "assets" / "images" / "logo_source.webp"
OUT = ROOT / "assets" / "images" / "logo_transparent.png"

IVORY = (255, 253, 248, 255)
GOLD_HI = (255, 245, 184, 255)  # #FFF5B8
GOLD = (212, 175, 55, 255)  # #D4AF37
GOLD_DEEP = (140, 98, 9, 255)  # #8C6209
GOLD_ANTIQUE = (122, 82, 6, 255)  # #7A5206


def _is_exterior_white(r: int, g: int, b: int) -> bool:
    """True for the baked-in white plate outside the emblem."""
    if r >= 248 and g >= 248 and b >= 248:
        return True
    if r >= 240 and g >= 240 and b >= 235 and abs(r - g) < 10 and abs(g - b) < 12:
        return True
    return False


def _flood_exterior_mask(rgba: Image.Image) -> Image.Image:
    """Alpha mask: 0 = exterior (outside oval), 255 = keep (inside emblem)."""
    w, h = rgba.size
    px = rgba.load()
    exterior = [[False] * h for _ in range(w)]
    q: deque[tuple[int, int]] = deque()

    for x, y in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]:
        r, g, b, _ = px[x, y]
        if _is_exterior_white(r, g, b):
            exterior[x][y] = True
            q.append((x, y))

    while q:
        x, y = q.popleft()
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if nx < 0 or ny < 0 or nx >= w or ny >= h or exterior[nx][ny]:
                continue
            nr, ng, nb, _ = px[nx, ny]
            if _is_exterior_white(nr, ng, nb):
                exterior[nx][ny] = True
                q.append((nx, ny))

    mask = Image.new("L", (w, h), 255)
    mp = mask.load()
    for y in range(h):
        for x in range(w):
            if exterior[x][y]:
                mp[x, y] = 0
    return mask


def _to_gold(r: int, g: int, b: int) -> tuple[int, int, int, int]:
    """Map source ink / rim / accent pixels onto a metallic gold grade."""
    lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
    # Near-white / light-gray medallion face → solid ivory.
    if lum >= 0.82 and abs(r - g) < 28 and abs(g - b) < 28:
        return IVORY
    # Soft pinkish rim fringe from source → warm gold highlight.
    if r > 180 and g > 140 and b > 130 and r >= g:
        t = max(0.0, min(1.0, (lum - 0.55) / 0.35))
        return _lerp(GOLD, GOLD_HI, t)
    # Dark navy lettering / swooshes → deep → rich gold by luminance.
    if lum < 0.55:
        t = max(0.0, min(1.0, lum / 0.55))
        return _lerp(GOLD_ANTIQUE, GOLD, t * 0.65 + 0.2)
    # Mid tones (gray fill inside oval) → ivory with a whisper of gold.
    if abs(r - g) < 20 and abs(g - b) < 20:
        return IVORY
    # Remaining accent (red marks etc.) → rich gold.
    return GOLD


def _lerp(
    a: tuple[int, int, int, int], b: tuple[int, int, int, int], t: float
) -> tuple[int, int, int, int]:
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(4))  # type: ignore[return-value]


def _content_bbox(mask: Image.Image) -> tuple[int, int, int, int]:
    return mask.getbbox() or (0, 0, mask.width, mask.height)


def build_medallion(src: Image.Image) -> Image.Image:
    rgba = src.convert("RGBA")
    keep = _flood_exterior_mask(rgba)
    # Slight blur so the oval edge is soft, not jagged.
    keep_soft = keep.filter(ImageFilter.GaussianBlur(radius=1.2))

    w, h = rgba.size
    sp = rgba.load()
    kp = keep_soft.load()
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    op = out.load()

    for y in range(h):
        for x in range(w):
            a = kp[x, y]
            if a < 8:
                continue
            r, g, b, _ = sp[x, y]
            gr, gg, gb, ga = _to_gold(r, g, b)
            # Force full opacity inside the oval — never hollow.
            op[x, y] = (gr, gg, gb, min(255, int(a) if a < 250 else 255))

    bbox = _content_bbox(keep)
    pad = 8
    cropped = out.crop(
        (
            max(0, bbox[0] - pad),
            max(0, bbox[1] - pad),
            min(w, bbox[2] + pad),
            min(h, bbox[3] + pad),
        )
    )

    # Ensure a continuous opaque ivory plate under any residual holes.
    cw, ch = cropped.size
    plate = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
    # Approximate horizontal oval covering the emblem.
    oval = Image.new("L", (cw, ch), 0)
    ImageDraw.Draw(oval).ellipse(
        (2, 2, cw - 3, ch - 3),
        fill=255,
    )
    oval = oval.filter(ImageFilter.GaussianBlur(radius=0.8))
    ivory = Image.new("RGBA", (cw, ch), IVORY)
    plate = Image.composite(ivory, plate, oval)
    # Composite gold art on top of ivory plate; exterior stays transparent.
    art_alpha = cropped.split()[-1]
    # Intersect art alpha with oval so corners stay clear.
    combined = Image.new("L", (cw, ch), 0)
    ca = combined.load()
    aa = art_alpha.load()
    oa = oval.load()
    for y in range(ch):
        for x in range(cw):
            ca[x, y] = min(aa[x, y], oa[x, y])

    gold_on_ivory = Image.composite(cropped, plate, art_alpha)
    final = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
    final.paste(gold_on_ivory, (0, 0))
    final.putalpha(combined)

    # Normalize to a crisp horizontal oval canvas (~1.65:1 target feel).
    # Keep natural emblem aspect; pad only vertically/horizontally with
    # transparent pixels if needed so Flutter ClipOval fits tightly.
    target_aspect = 1.65
    fw, fh = final.size
    aspect = fw / max(1, fh)
    if aspect < target_aspect:
        new_w = int(round(fh * target_aspect))
        canvas = Image.new("RGBA", (new_w, fh), (0, 0, 0, 0))
        canvas.paste(final, ((new_w - fw) // 2, 0), final)
        final = canvas
    elif aspect > target_aspect * 1.08:
        new_h = int(round(fw / target_aspect))
        canvas = Image.new("RGBA", (fw, new_h), (0, 0, 0, 0))
        canvas.paste(final, (0, (new_h - fh) // 2), final)
        final = canvas

    # Export at a sharp size for splash (horizontal).
    out_w = 1024
    out_h = int(round(out_w / (final.width / final.height)))
    return final.resize((out_w, out_h), Image.Resampling.LANCZOS)


def main() -> None:
    src = Image.open(SRC)
    print(f"source: {SRC.name} {src.size} {src.mode}")
    result = build_medallion(src)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    result.save(OUT, "PNG")
    w, h = result.size
    for p in [
        (0, 0),
        (w - 1, 0),
        (0, h - 1),
        (w - 1, h - 1),
        (w // 2, h // 2),
        (w // 2, h // 4),
    ]:
        print("sample", p, result.getpixel(p))
    print(f"wrote {OUT} {result.size} aspect={w / h:.3f}")


if __name__ == "__main__":
    main()
