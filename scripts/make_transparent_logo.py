"""Strip white/near-white backgrounds from Safeer logos → transparent PNG.

Flood-fills from corners so only the outer plate is cleared; interior emblem
art is preserved, then soft-edged.
"""

from __future__ import annotations

from collections import deque
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "assets" / "images" / "logo_source.webp"
OUT = ROOT / "assets" / "images" / "logo_transparent.png"


def _is_bg(r: int, g: int, b: int) -> bool:
    if r >= 245 and g >= 245 and b >= 245:
        return True
    if r >= 235 and g >= 235 and b >= 230 and abs(r - g) < 12 and abs(g - b) < 12:
        return True
    return False


def strip_background(im: Image.Image) -> Image.Image:
    rgba = im.convert("RGBA")
    w, h = rgba.size
    px = rgba.load()
    visited = [[False] * h for _ in range(w)]
    q: deque[tuple[int, int]] = deque()

    for x, y in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]:
        r, g, b, a = px[x, y]
        if _is_bg(r, g, b):
            q.append((x, y))
            visited[x][y] = True

    while q:
        x, y = q.popleft()
        r, g, b, a = px[x, y]
        px[x, y] = (r, g, b, 0)
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if nx < 0 or ny < 0 or nx >= w or ny >= h or visited[nx][ny]:
                continue
            nr, ng, nb, na = px[nx, ny]
            if _is_bg(nr, ng, nb):
                visited[nx][ny] = True
                q.append((nx, ny))

    # Soften near-white fringe still attached to the emblem.
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if a == 0:
                continue
            if r >= 228 and g >= 228 and b >= 220:
                brightness = (r + g + b) / 3.0
                alpha = int(max(0, min(255, (255 - brightness) * 10)))
                px[x, y] = (r, g, b, alpha)

    bbox = rgba.getbbox()
    if bbox:
        pad = 6
        cropped = rgba.crop(
            (
                max(0, bbox[0] - pad),
                max(0, bbox[1] - pad),
                min(w, bbox[2] + pad),
                min(h, bbox[3] + pad),
            )
        )
    else:
        cropped = rgba

    side = max(cropped.width, cropped.height)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(
        cropped,
        ((side - cropped.width) // 2, (side - cropped.height) // 2),
        cropped,
    )
    return canvas.filter(ImageFilter.SMOOTH)


def main() -> None:
    src = Image.open(SRC)
    print(f"source: {SRC.name} {src.size} {src.mode}")
    result = strip_background(src).resize((1024, 1024), Image.Resampling.LANCZOS)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    result.save(OUT, "PNG")
    w, h = result.size
    for p in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w // 2, 0)]:
        print("corner", p, result.getpixel(p))
    print(f"wrote {OUT} {result.size}")


if __name__ == "__main__":
    main()
