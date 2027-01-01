#!/usr/bin/env python3
"""Find an element in a uiautomator dump and print the centre of its bounds.

Usage:
  python3 ci/ui_find.py ui.xml "login screen preview"      -> "x y" of the first text/desc match
  python3 ci/ui_find.py ui.xml --list                      -> every text/content-desc on screen
  python3 ci/ui_find.py ui.xml --class EditText --index 0  -> centre of the Nth view of that class
  python3 ci/ui_find.py ui.xml --class EditText --index 0 --text -> the Nth view's text (empty if none)

Matching is a case-insensitive substring on text or content-desc, so a
button labelled "Login screen preview" is found by "login screen".
"""
import re
import sys

BOUNDS = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")
NODE = re.compile(r"<node\b[^>]*>")
ATTR = re.compile(r'([\w-]+)="([^"]*)"')


def parse(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            data = fh.read()
    except OSError:
        return []
    return [dict(ATTR.findall(tag)) for tag in NODE.findall(data)]


def centre(attrs):
    m = BOUNDS.search(attrs.get("bounds", ""))
    if not m:
        return None
    x1, y1, x2, y2 = (int(v) for v in m.groups())
    if x2 <= x1 or y2 <= y1:
        return None
    return (x1 + x2) // 2, (y1 + y2) // 2


def labels(nodes):
    seen = []
    for n in nodes:
        label = (n.get("text") or "").strip() or (n.get("content-desc") or "").strip()
        if label and label not in seen:
            seen.append(label)
    return seen


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    nodes = parse(sys.argv[1])
    args = sys.argv[2:]

    if args[0] == "--list":
        for label in labels(nodes):
            print(label)
        return 0

    if args[0] == "--class":
        wanted = args[1].lower()
        index = 0
        if "--index" in args:
            index = int(args[args.index("--index") + 1])
        hits = []
        for n in nodes:
            if n.get("class", "").lower().endswith(wanted):
                spot = centre(n)
                if spot:
                    hits.append((spot, (n.get("text") or "").strip()))
        if index < len(hits):
            if "--text" in args:
                print(hits[index][1])
            else:
                print("%d %d" % hits[index][0])
            return 0
        return 1

    needle = args[0].lower()
    for n in nodes:
        text = (n.get("text") or "").strip()
        desc = (n.get("content-desc") or "").strip()
        if needle in text.lower() or needle in desc.lower():
            spot = centre(n)
            if spot:
                print("%d %d" % spot)
                return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
