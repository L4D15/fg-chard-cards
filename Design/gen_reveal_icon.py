"""The "reveal" action icon: a white eye on a chamfered square, in the style
of FG's own action buttons (button_action_*), which have none for it: its
visibility icon is a 24x10 "VSBL" label.

    python3 Design/gen_reveal_icon.py
"""
import os
from PIL import Image, ImageDraw

S, K = 40, 8
OUT = os.path.join(os.path.dirname(__file__), "..", "graphics", "icons", "cc_action_reveal.png")
TOP, BOTTOM = (46, 96, 140), (18, 44, 78)


def main():
    n = S * K
    base = Image.new("RGBA", (n, n))
    for y in range(n):
        t = y / (n - 1)
        row = tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM))
        base.paste(row + (255,), (0, y, n, y + 1))
    mask = Image.new("L", (n, n), 0)
    a, b, c = 1 * K, 39 * K - 1, 4 * K
    ImageDraw.Draw(mask).polygon(
        [(a + c, a), (b - c, a), (b, a + c), (b, b - c), (b - c, b), (a + c, b), (a, b - c), (a, a + c)], fill=255)
    # The eye: where two discs overlap, with the iris cut out of it.
    lens = Image.new("L", (n, n), 0)
    r, d = 17 * K, 9 * K
    upper, lower = Image.new("L", (n, n), 0), Image.new("L", (n, n), 0)
    m = n // 2
    ImageDraw.Draw(upper).ellipse((m - r, m - d - 0, m + r, m - d + 2 * r), fill=255)
    ImageDraw.Draw(lower).ellipse((m - r, m + d - 2 * r, m + r, m + d), fill=255)
    lens = Image.composite(upper, lens, lower)
    draw = ImageDraw.Draw(lens)
    draw.ellipse((m - 6 * K, m - 6 * K, m + 6 * K, m + 6 * K), fill=0)
    draw.ellipse((m - 3 * K, m - 3 * K, m + 3 * K, m + 3 * K), fill=255)
    base.paste((255, 255, 255, 255), (0, 0), lens)
    out = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    out.paste(base, (0, 0), mask)
    out.resize((S, S), Image.LANCZOS).save(OUT)


if __name__ == "__main__":
    main()
