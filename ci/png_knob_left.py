#!/usr/bin/env python3
"""Find the UnatSwitch cream knob's left edge inside its accessibility bounds."""
import statistics
import struct
import subprocess
import sys


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(2)

if len(sys.argv) != 6:
    fail("usage: png_knob_left.py IMAGE X1 Y1 X2 Y2")
path = sys.argv[1]
try:
    x1, y1, x2, y2 = map(int, sys.argv[2:])
except ValueError:
    fail("bounds must be integers")
try:
    with open(path, "rb") as image:
        signature = image.read(8)
        header = image.read(8)
except OSError as exc:
    fail(str(exc))
if signature != b"\x89PNG\r\n\x1a\n" or len(header) != 8 or header[:4] != b"\x00\x00\x00\r" or header[4:] != b"IHDR":
    fail("not a valid PNG")
with open(path, "rb") as image:
    image.seek(16)
    width, height = struct.unpack(">II", image.read(8))
if not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
    fail("toggle bounds fall outside screenshot")
proc = subprocess.run(
    ["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
)
if proc.returncode or len(proc.stdout) != width * height * 3:
    fail("ffmpeg could not decode screenshot as RGB")
pixels = proc.stdout
roi_width = x2 - x1
roi_height = y2 - y1
# The cream knob is a wide, bright, low-saturation shape. Use several center
# scanlines to avoid antialiasing and shadows at its top and bottom edges.
scan_top = y1 + roi_height * 35 // 100
scan_bottom = y1 + roi_height * 65 // 100
min_run = max(6, roi_width * 20 // 100)
max_run = roi_width * 65 // 100
candidates = []
for y in range(scan_top, max(scan_top + 1, scan_bottom)):
    row_offset = y * width * 3
    runs = []
    start = None
    for x in range(x1, x2):
        idx = row_offset + x * 3
        r, g, b = pixels[idx], pixels[idx + 1], pixels[idx + 2]
        cream = r >= 205 and g >= 185 and b >= 150 and r - b >= 5 and r - g <= 65
        if cream:
            if start is None:
                start = x
        elif start is not None:
            length = x - start
            if min_run <= length <= max_run:
                runs.append((start, length))
            start = None
    if start is not None:
        length = x2 - start
        if min_run <= length <= max_run:
            runs.append((start, length))
    for left, run_width in runs:
        candidates.append((left, run_width, y))
if not candidates:
    fail("no cream knob-sized run found inside toggle bounds")
# Group scanline runs with the same left boundary. The knob should be present
# on most central scanlines; frame edges are too narrow to pass min_run.
groups = []
for left, run_width, y in candidates:
    placed = False
    for group in groups:
        if abs(left - statistics.median(group[0])) <= 3:
            group[0].append(left)
            group[1].append(run_width)
            group[2].append(y)
            placed = True
            break
    if not placed:
        groups.append(([left], [run_width], [y]))
credible = [group for group in groups if len(group[0]) >= max(3, (scan_bottom - scan_top) // 5)]
if len(credible) != 1:
    fail("knob edge was ambiguous: found %d sustained cream runs" % len(credible))
lefts, widths, ys = credible[0]
print(statistics.median(lefts))
