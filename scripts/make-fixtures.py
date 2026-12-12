#!/usr/bin/env python3
"""Generate synthetic, license-clean image fixtures for Phase 1 parity checks.

Usage: python3 scripts/make-fixtures.py <outdir>

Writes gradient_64.png (64×64 diagonal gradient, 8-bit RGBA). Pure stdlib
(zlib + struct) so CI stays dependency-free; all pixels are synthetic.
"""
import struct
import sys
import zlib
from pathlib import Path


def png_chunk(tag: bytes, data: bytes) -> bytes:
    length = struct.pack(">I", len(data))
    crc = struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    return length + tag + data + crc


def write_png(path: Path, width: int, height: int, pixel) -> None:
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter type: None
        for x in range(width):
            raw += bytes(pixel(x, y))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)  # 8-bit RGBA
    png = b"\x89PNG\r\n\x1a\n"
    png += png_chunk(b"IHDR", ihdr)
    png += png_chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += png_chunk(b"IEND", b"")
    path.write_bytes(png)


def gradient(x: int, y: int) -> tuple[int, int, int, int]:
    """Diagonal ramp: brightness grows along x+y (0..252 on a 64×64 grid)."""
    value = (x + y) * 2
    return (value, value, value, 255)


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <outdir>", file=sys.stderr)
        return 2
    outdir = Path(sys.argv[1])
    outdir.mkdir(parents=True, exist_ok=True)

    target = outdir / "gradient_64.png"
    write_png(target, 64, 64, gradient)
    print(f"OK: wrote {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
