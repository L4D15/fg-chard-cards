#!/usr/bin/env python3
"""Adds Pathfinder 2E's action symbols to the cards' fonts, in place.

PF2 writes them as the characters U+0081 (free action), U+008D, U+008F, U+0090
(one, two and three actions) and U+009D (reaction). The shapes are drawn here,
on each font's cap height, so every card and theme shows them like any letter.
Running it again redraws them. Needs fontTools.

The fonts carry names of their own, file names included: they are modified
versions, Plex is a reserved font name, and FG draws CoreRPG's font instead of
ours when both files are called the same.
"""
import math
from pathlib import Path

from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

FONTS = Path(__file__).resolve().parent.parent / "graphics" / "fonts"
RENAME = {"Noto Sans": "Noto Sans CC", "VT323": "VT323 CC", "IBM Plex Mono": "ChatCards Mono"}

# Units: 1 = half the symbol's height, y from -1 to 1, clockwise outlines.


def diamond(cx, r):
    return [(cx - r, 0), (cx, r), (cx + r, 0), (cx, -r)]


def chevron(x):
    """Right-pointing, its tip at x."""
    return [(x - 1.4, .6), (x - 1, 1), (x, 0), (x - 1, -1), (x - 1.4, -.6), (x - .8, 0)]


def actions(count):
    return [diamond(.42, .42)] + [chevron(2.05 + 1.1 * i) for i in range(count)]


def reaction():
    """A hook turning back to the left, thickening towards its arrowhead."""
    outer, inner = [], []
    steps = 24
    for i in range(steps + 1):
        t = i / steps
        a = math.radians(155 - 235 * t)
        w = .05 + .4 * t
        outer.append((1.05 + math.cos(a), .15 + .85 * math.sin(a)))
        inner.append((1.05 + (1 - w) * math.cos(a), .15 + (.85 - w * .9) * math.sin(a)))
    head = [(1.1, -1), (.15, -.5), (1.1, 0)]
    return [outer + head + inner[::-1]]


SYMBOLS = {
    0x81: [diamond(1, 1), diamond(1, .7)[::-1], diamond(1, .36)],
    0x8D: actions(1),
    0x8F: actions(2),
    0x90: actions(3),
    0x9D: reaction(),
}


def add_symbols(font):
    cap = font["OS/2"].sCapHeight
    scale = cap * .54
    bearing = cap * .08
    order = font.getGlyphOrder()
    for code, contours in SYMBOLS.items():
        name = "uni%04X" % code
        pen = TTGlyphPen(None)
        width = max(x for c in contours for x, _ in c) * scale
        for contour in contours:
            points = [(round(bearing + x * scale), round(cap / 2 + y * scale)) for x, y in contour]
            pen.moveTo(points[0])
            for point in points[1:]:
                pen.lineTo(point)
            pen.closePath()
        if name not in order:
            order = order + [name]
            font.setGlyphOrder(order)
        glyph = pen.glyph()
        font["glyf"][name] = glyph
        glyph.recalcBounds(font["glyf"])
        font["hmtx"][name] = (round(width + 2 * bearing), glyph.xMin)
        for table in font["cmap"].tables:
            if table.isUnicode():
                table.cmap[code] = name


def rename(font):
    for record in font["name"].names:
        if record.nameID not in (1, 3, 4, 6, 16):
            continue
        text = record.toUnicode()
        for old, new in RENAME.items():
            if record.nameID == 6:
                old, new = old.replace(" ", ""), new.replace(" ", "")
            if new not in text:
                text = text.replace(old, new)
        record.string = text


for path in sorted(FONTS.glob("*.ttf")):
    font = TTFont(path)
    add_symbols(font)
    rename(font)
    # Per-glyph device tables and the signature no longer match.
    for tag in ("hdmx", "LTSH", "VDMX", "DSIG"):
        if tag in font:
            del font[tag]
    font.save(path)
    print(path.name, "-", font["name"].getDebugName(4))
