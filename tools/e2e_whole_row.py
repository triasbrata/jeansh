#!/usr/bin/env python3
"""The middle of the lowest row of text that is whole.

Usage: e2e_whole_row.py SCREEN LO CLIP

SCREEN is a raw `adb exec-out screencap` dump. Between rows LO and CLIP, the
line a text field's page is cut off at, the runs of rows holding text are
found, and the middle of the lowest one ending clear of CLIP is printed. A
row the cut runs through ends at CLIP, and a field scrolls such a row into
view when it is tapped.
"""
import sys

from e2e_band_shift import load


def whole_row(rows, lo, clip):
    runs, start = [], None
    for y in range(lo, clip + 1):
        ink = y < clip and max(rows[y]) - min(rows[y]) > 60
        if ink and start is None:
            start = y
        elif not ink and start is not None:
            runs.append((start, y))
            start = None
    for top, end in reversed(runs):
        # Shorter than a line of text is an underline or a sliver of one.
        if end - top >= 10 and end <= clip - 3:
            return (top + end) // 2
    return None


if __name__ == '__main__':
    found = whole_row(load(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]))
    if found is None:
        sys.exit('no whole row of text')
    print(found)
