#!/usr/bin/env python3
"""Generate the parchment card button (cc_card_button): a small, nearly
square-cornered cream tile with a gold outline and a darker bottom edge,
so a card's action reads as a button rather than as one of the tag pills
(which are fully rounded). 24x24, sliced 6px on each side by its
framedef, so the drawn button stretches to any label at 24px tall.

Usage: any python with Pillow. Writes graphics/frames/cc_card_button.png.
The dark and terminal themes derive theirs from it: rerun
Design/gen_dark_theme.py and Design/gen_terminal_theme.py afterwards.
"""
from pathlib import Path

from PIL import Image, ImageDraw

REPO = Path(__file__).resolve().parent.parent
OUT = REPO / "graphics/frames/cc_card_button.png"

SIZE = 24
RADIUS = 2
FILL = (247, 241, 225, 255)     # #F7F1E1, the cream text panels
BORDER = (180, 157, 93, 255)    # #B49D5D, the card's gold detailing
SHADE = (138, 115, 64, 255)     # #8A7340, bottom edge: raised, pressable


def main():
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # Bottom edge first, one row lower than the face, then the face over it.
    d.rounded_rectangle([0, 1, SIZE - 1, SIZE - 1], radius=RADIUS, fill=SHADE)
    d.rounded_rectangle([0, 0, SIZE - 1, SIZE - 2], radius=RADIUS, fill=FILL, outline=BORDER)
    img.save(OUT)
    print("wrote", OUT.relative_to(REPO))


if __name__ == "__main__":
    main()
