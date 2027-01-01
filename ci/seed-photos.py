#!/usr/bin/env python3
"""Write a handful of simple PNG photos so a gallery app has something to show.

Usage: python3 seed-photos.py /tmp/seed
Stdlib only: the GitHub runner has no ImageMagick.
"""
import os
import struct
import sys
import zlib

COLOURS = [
    (14, 165, 233), (249, 115, 22), (34, 197, 94), (245, 158, 11), (99, 102, 241),
    (236, 72, 153), (20, 184, 166), (239, 68, 68), (132, 204, 22),
]
W, H = 720, 1280


def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))


def main(outdir):
    os.makedirs(outdir, exist_ok=True)
    for idx, (r, g, b) in enumerate(COLOURS, 1):
        rows = []
        for y in range(H):
            t = y / (H - 1)
            f = 0.35 + 0.65 * t
            if int(t * 6) % 2 == 1:
                f = min(1.0, f + 0.18)
            pixel = bytes((min(255, int(r * f)), min(255, int(g * f)), min(255, int(b * f))))
            rows.append(b"\x00" + pixel * W)
        raw = b"".join(rows)
        png = (b"\x89PNG\r\n\x1a\n"
               + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
               + chunk(b"IDAT", zlib.compress(raw, 6))
               + chunk(b"IEND", b""))
        path = os.path.join(outdir, "photo%d.png" % idx)
        with open(path, "wb") as fh:
            fh.write(png)
    print("wrote %d files to %s" % (len(COLOURS), outdir))


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/tmp/seed")
