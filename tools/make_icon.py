"""Draw the app icon: a red download arrow over a tray, on a black tile.

Writes assets/app_icon.png (256 px, the Tk window icon) and assets/app_icon.ico
(16 to 256 px, the desktop shortcut and taskbar icon). Standard library only,
so it runs from any Python 3.11+:

    python tools/make_icon.py

The generated files are committed; run this again only to change the design.
"""

from __future__ import annotations

import struct
import zlib
from pathlib import Path

# Same tokens as the GUI's THEME (red and black convention).
TILE = (0x1A, 0x1A, 0x1A)
BORDER = (0x2E, 0x2E, 0x2E)
RED = (0xD3, 0x2F, 0x2F)

ICO_SIZES = (16, 24, 32, 48, 64, 128, 256)
SUPERSAMPLE = 4

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"

Colour = tuple[int, int, int]


def _in_rounded_rect(x: float, y: float, inset: float, radius: float) -> bool:
    lo, hi = inset, 1.0 - inset
    if not (lo <= x <= hi and lo <= y <= hi):
        return False
    cx = min(max(x, lo + radius), hi - radius)
    cy = min(max(y, lo + radius), hi - radius)
    return (x - cx) ** 2 + (y - cy) ** 2 <= radius**2


def _in_arrow(x: float, y: float) -> bool:
    # Shaft.
    if 0.43 <= x <= 0.57 and 0.18 <= y <= 0.50:
        return True
    # Head: a triangle pointing down, apex at (0.5, 0.68).
    if 0.46 <= y <= 0.68:
        half_width = 0.22 * (0.68 - y) / 0.22
        return abs(x - 0.5) <= half_width
    return False


def _in_tray(x: float, y: float) -> bool:
    bottom = 0.72 <= y <= 0.82 and 0.22 <= x <= 0.78
    sides = 0.60 <= y <= 0.82 and (0.22 <= x <= 0.31 or 0.69 <= x <= 0.78)
    return bottom or sides


def _sample(x: float, y: float) -> tuple[Colour, bool]:
    """Colour at a point in the unit square, and whether it is opaque."""
    if not _in_rounded_rect(x, y, 0.02, 0.20):
        return (0, 0, 0), False
    if _in_arrow(x, y) or _in_tray(x, y):
        return RED, True
    if not _in_rounded_rect(x, y, 0.05, 0.17):
        return BORDER, True
    return TILE, True


def render(size: int) -> bytes:
    """RGBA rows for a `size` x `size` icon, anti-aliased by supersampling."""
    n = SUPERSAMPLE
    rows = bytearray()
    for py in range(size):
        rows.append(0)  # PNG filter type: none
        for px in range(size):
            r = g = b = a = 0
            for sy in range(n):
                for sx in range(n):
                    colour, opaque = _sample(
                        (px + (sx + 0.5) / n) / size, (py + (sy + 0.5) / n) / size
                    )
                    if opaque:
                        r += colour[0]
                        g += colour[1]
                        b += colour[2]
                        a += 1
            if a:
                rows += bytes((r // a, g // a, b // a, 255 * a // (n * n)))
            else:
                rows += b"\0\0\0\0"
    return bytes(rows)


def png(size: int) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)  # 8-bit RGBA
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(render(size), 9))
        + chunk(b"IEND", b"")
    )


def ico(images: dict[int, bytes]) -> bytes:
    """An .ico holding PNG-compressed images (supported since Windows Vista)."""
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = len(header) + 16 * len(images)
    entries, blobs = b"", b""
    for size, data in images.items():
        dim = 0 if size >= 256 else size  # 0 means 256 in an ICONDIRENTRY
        entries += struct.pack(
            "<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset + len(blobs)
        )
        blobs += data
    return header + entries + blobs


def main() -> None:
    ASSETS.mkdir(exist_ok=True)
    images = {size: png(size) for size in ICO_SIZES}
    (ASSETS / "app_icon.png").write_bytes(images[256])
    (ASSETS / "app_icon.ico").write_bytes(ico(images))
    print(f"Wrote {ASSETS / 'app_icon.png'} and {ASSETS / 'app_icon.ico'}")


if __name__ == "__main__":
    main()
