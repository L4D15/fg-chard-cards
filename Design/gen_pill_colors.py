#!/usr/bin/env python3
"""Recolour the parchment pills (cc_tag_*) through their alpha: the shape
stays the hand-made one. The dark theme draws the same green and red; its
neutral pill is gen_dark_theme.py's, and the terminal's are its own.

Usage: any python with Pillow. Rewrites graphics/frames/cc_tag_*.png.
"""
from pathlib import Path

from PIL import Image, ImageChops

from gen_terminal_theme import erode, solid

FRAMES = Path(__file__).resolve().parent.parent / "graphics/frames"

# Fill and outline. White reads at 4.9:1 on the green (3.3:1 before); the
# neutral one is darker than the system card, which it used to match.
PILLS = {
    "cc_tag_positive.png": ((66, 128, 10), None),
    "cc_tag_neutral.png": ((196, 187, 160), (158, 147, 115)),
}


def pill(alpha, fill, border):
    out = solid(alpha.size, fill, alpha)
    if border:
        out.alpha_composite(solid(alpha.size, border, ImageChops.subtract(alpha, erode(alpha, 1))))
    # The outline must not thicken the edge: a second run gives the same art.
    out.putalpha(alpha)
    return out


if __name__ == "__main__":
    for name, (fill, border) in PILLS.items():
        path = FRAMES / name
        pill(Image.open(path).convert("RGBA").getchannel("A"), fill, border).save(path)
        print("wrote", name)
