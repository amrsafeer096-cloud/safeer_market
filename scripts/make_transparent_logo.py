"""Build an art-only Safeer logo PNG for the splash medallion.

Exterior white plate → fully transparent.
Interior near-white face → fully transparent (Flutter draws the solid
ivory/white oval underneath).
Emblem ink / swooshes / accents → kept opaque so they render clearly on top.
"""

from __future__ import annotations

from collections import deque
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "assets" / "images" / "logo_source.webp"
OUT = ROOT / "assets" / "images" / "logo_transparent.png"


def _is_whiteish(r: int, g: int, b: int) -> bool:
    if r >= 245 and g >= 245 and b >= 245:
        return True
    if r >= 228 and g >= 228 and b >= 220 and abs(r - g) < 18 and abs(g - b) < 18:
        return True
    return False


def _is_soft_face(r: int, g: int, b: int) -> bool:
    """Light gray / pale pink plate inside the oval — not emblem ink."""
    lum = (r + g + b) / 3.0
    if lum < 200:
        return False
    if abs(r - g) < 22 and abs(g - b) < 22:
        return True
    # Soft pinkish fringe from the source plate.
    if r > 200 and g > 160 and b > 150 and r >= g >= b - 5 and lum > 190:
        return True
    return False


def strip_to_art(im: Image.Image) -> Image.Image:
    rgba = im.convert("RGBA")
    w, h = rgba.size
    px = rgba.load()

    # Flood exterior white from corners.
    exterior = [[False] * h for _ in range(w)]
    q: deque[tuple[int, int]] = deque()
    for x, y in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]:
        r, g, b, _ = px[x, y]
        if _is_whiteish(r, g, b):
            exterior[x][y] = True
            q.append((x, y))
    while q:
        x, y = q.popleft()
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if nx < 0 or ny < 0 or nx >= w or ny >= h or exterior[nx][ny]:
                continue
            nr, ng, nb, _ = px[nx, ny]
            if _is_whiteish(nr, ng, nb):
                exterior[nx][ny] = True
                q.append((nx, ny))

    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    op = out.load()
    for y in range(h):
        for x in range(w):
            if exterior[x][y]:
                continue
            r, g, b, _ = px[x, y]
            if _is_whiteish(r, g, b) or _is_soft_face(r, g, b):
                continue
            op[x, y] = (r, g, b, 255)

    bbox = out.getbbox()
    if not bbox:
        return out

    pad = 10
    cropped = out.crop(
        (
            max(0, bbox[0] - pad),
            max(0, bbox[1] - pad),
            min(w, bbox[2] + pad),
            min(h, bbox[3] + pad),
        )
    )

    # Soft edge anti-alias.
    cropped = cropped.filter(ImageFilter.SMOOTH)

    # Horizontal canvas ~1.65:1 for the oval medallion.
    target_aspect = 1.65
    cw, ch = cropped.size
    aspect = cw / max(1, ch)
    if aspect < target_aspect:
        new_w = int(round(ch * target_aspect))
        canvas = Image.new("RGBA", (new_w, ch), (0, 0, 0, 0))
        canvas.paste(cropped, ((new_w - cw) // 2, 0), cropped)
        cropped = canvas
    elif aspect > target_aspect * 1.1:
        new_h = int(round(cw / target_aspect))
        canvas = Image.new("RGBA", (cw, new_h), (0, 0, 0, 0))
        canvas.paste(cropped, (0, (new_h - ch) // 2), cropped)
        cropped = canvas

    out_w = 1024
    out_h = int(round(out_w / (cropped.width / cropped.height)))
    return cropped.resize((out_w, out_h), Image.Resampling.LANCZOS)


def main() -> None:
    src = Image.open(SRC)
    print(f"source: {SRC.name} {src.size} {src.mode}")
    result = strip_to_art(src)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    result.save(OUT, "PNG")
    w, h = result.size
    for p in [(0, 0), (w // 2, h // 2), (w // 2, h // 3), (w // 3, h // 2)]:
        print("sample", p, result.getpixel(p))
    # Opaque ink coverage
    ink = sum(1 for y in range(0, h, 2) for x in range(0, w, 2) if result.getpixel((x, y))[3] > 200)
    print(f"wrote {OUT} {result.size} aspect={w / h:.3f} ink_samples={ink}")


if __name__ == "__main__":
    main()
