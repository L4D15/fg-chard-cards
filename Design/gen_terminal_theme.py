"""Generate the "terminal" card theme ("Dark Terminal").

An old green-phosphor CRT: near-black cards with a thin phosphor border
that glows into the card and out over the inter-card gap, amber for the
accents (effect cards, roll titles, links on hover), VT323 for the big
display text (names, headers, totals, banners) and IBM Plex Mono for
everything read at length. Writes graphics/themes/terminal/: the frame and
icon PNGs and theme.xml with every themed name suffixed "__terminal".

No scanlines: a framedef's centre is stretched, so a line pattern there
would smear at any non-integer scale. The glow lives in the 1:1 border
bands instead.

The card frames keep parchment's geometry (256x256, 5px transparent
inset, ~4px radius, 10px offsets); the speech bubble, the pills and the
portrait cover reuse the parchment art's alpha as a mask, so their shapes
and slices stay identical.

Run from the repo root:  python3 Design/gen_terminal_theme.py
"""

import re
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

REPO = Path(__file__).resolve().parent.parent
SRC_XML = REPO / "graphics/themes/parchment/theme.xml"
THEME = "terminal"
OUT_DIR = REPO / f"graphics/themes/{THEME}"

# ----- Palette. Keep in step with the "terminal" colour table in
# scripts/manager_chatcards_theme.lua where they overlap.
PHOSPHOR = (51, 255, 102)       # #33FF66, the glow itself
BORDER = (42, 154, 72)          # #2A9A48, card outline
BORDER_DIM = (30, 107, 52)      # #1E6B34, speech inset / system card
AMBER = (255, 176, 0)           # #FFB000
AMBER_BORDER = (176, 120, 16)   # #B07810
CARD_FILL = (8, 16, 10)         # #08100A
SYSTEM_FILL = (12, 26, 15)      # #0C1A0F
EFFECT_FILL = (20, 15, 5)       # #140F05
SPEAK_FILL = (3, 8, 5)          # #030805
TAG_NEUTRAL = (15, 42, 23)      # #0F2A17
TAG_POSITIVE = (51, 224, 102)   # #33E066
TAG_NEGATIVE = (255, 95, 86)    # #FF5F56

# ----- Fonts: (file, face name, size, colour). VT323's capitals are ~0.8
# of Noto's at the same size, IBM Plex Mono's run ~1.2x wider: sizes are
# scaled to keep the cards' line heights and widths close to parchment.
VT = ("graphics/fonts/VT323-Regular.ttf", "VT323 CC Regular")
MONO = ("graphics/fonts/ChatCardsMono-Regular.ttf", "ChatCards Mono Regular")
MONO_B = ("graphics/fonts/ChatCardsMono-Bold.ttf", "ChatCards Mono Bold")
MONO_I = ("graphics/fonts/ChatCardsMono-Italic.ttf", "ChatCards Mono Italic")
FONTS = {
    "cc_name": (*VT, 24, "#66FF88"),
    "cc_headertitle": (*VT, 19, "#E0A030"),
    "cc_body": (*MONO, 13, "#8CF5A6"),
    "cc_bodybold": (*MONO_B, 13, "#8CF5A6"),
    "cc_chip": (*MONO_B, 9, "#8CF5A6"),
    "cc_total": (*VT, 36, "#B8FFC8"),
    "cc_outcome": (*MONO_B, 11, "#E0A030"),
    "cc_die": (*MONO_B, 11, "#D8FFE0"),
    "cc_story": (*MONO_I, 13, "#8CF5A6"),
    "cc_bannertext": (*VT, 19, "#8CF5A6"),
    "cc_effectlogic": (*MONO_I, 12, "#E0A030"),
    "cc_foldtoggle": (*MONO_I, 12, "#2FA84F"),
    # Sits on FG's own chat box, not on a card.
    "cc_notice": (*MONO_I, 12, "#4F9F68"),
}

SIZE = 256
INSET = 5
RADIUS = 4
SS = 4  # supersampling for the rounded corners


def shape_mask(size, inset, radius):
    big = Image.new("L", (size * SS, size * SS), 0)
    ImageDraw.Draw(big).rounded_rectangle(
        [inset * SS, inset * SS, (size - inset) * SS - 1, (size - inset) * SS - 1],
        radius=radius * SS, fill=255,
    )
    return big.resize((size, size), Image.LANCZOS)


def erode(mask, px):
    # Pad first: MinFilter replicates the image's border pixels, so a shape
    # touching the edge would otherwise never erode from that side.
    w, h = mask.size
    padded = Image.new("L", (w + 2 * px, h + 2 * px), 0)
    padded.paste(mask, (px, px))
    for _ in range(px):
        padded = padded.filter(ImageFilter.MinFilter(3))
    return padded.crop((px, px, px + w, px + h))


def solid(size, rgb, alpha_mask):
    im = Image.new("RGBA", size, (*rgb, 0))
    im.putalpha(alpha_mask)
    return im


def scaled(mask, factor):
    return mask.point(lambda v: round(v * factor))


def phosphor_frame(fill, border, glow):
    """A card: outer glow in the transparent inset, a 1px outline, and an
    inner glow fading over the next 4px, all inside the 10px bands."""
    body = shape_mask(SIZE, INSET, RADIUS)
    out = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    halo = scaled(body.filter(ImageFilter.GaussianBlur(2.5)), 0.35)
    out.alpha_composite(solid(out.size, glow, halo))
    out.alpha_composite(solid(out.size, fill, body))
    inner = erode(body, 1)
    out.alpha_composite(solid(out.size, border, ImageChops.subtract(body, inner)))
    for k, strength in enumerate((0.28, 0.14, 0.07, 0.03), start=1):
        ring = ImageChops.subtract(erode(body, k), erode(body, k + 1))
        out.alpha_composite(solid(out.size, glow, scaled(ring, strength)))
    return out


def masked(src_rel, fill, border=None):
    """Recolour a parchment PNG through its alpha, with an optional 1px
    outline along the shape's edge."""
    alpha = Image.open(REPO / src_rel).convert("RGBA").getchannel("A")
    out = solid(alpha.size, fill, alpha)
    if border:
        edge = ImageChops.subtract(alpha, erode(alpha, 1))
        out.alpha_composite(solid(alpha.size, border, edge))
    return out


def speech_bubble():
    """The speech bubble sits flush on the card body's left, right and
    bottom edges (see chatcard_speech), so on those sides it must BE the
    card's border: the same bright outline, inner glow and 4px bottom
    corners, and square top corners where it meets the card's sides
    mid-height. Only its top edge and tail, which cross the card, get the
    dim outline. Same 64x64 size, body from row 5 and tail as parchment's,
    so the framedef's slices still fit."""
    src = Image.open(REPO / "graphics/frames/cc_speak_area.png").convert("RGBA").getchannel("A")
    w, h = src.size
    top = 5
    big = Image.new("L", (w * SS, h * SS), 0)
    d = ImageDraw.Draw(big)
    d.rounded_rectangle([0, top * SS, w * SS - 1, h * SS - 1], radius=RADIUS * SS, fill=255)
    d.rectangle([0, top * SS, w * SS - 1, (top + RADIUS + 1) * SS], fill=255)
    body = big.resize((w, h), Image.LANCZOS)
    tail = src.crop((0, 0, w, top + 1))
    mask = body.copy()
    mask.paste(ImageChops.lighter(body.crop((0, 0, w, top + 1)), tail), (0, 0))

    out = solid(mask.size, SPEAK_FILL, mask)
    edge = ImageChops.subtract(mask, erode(mask, 1))
    # Rows down to the top edge are the divider and tail.
    crossing = Image.new("L", mask.size, 0)
    crossing.paste(255, (0, 0, w, top + 1))
    out.alpha_composite(solid(mask.size, BORDER_DIM, ImageChops.multiply(edge, crossing)))
    sides = ImageChops.invert(crossing)
    out.alpha_composite(solid(mask.size, BORDER, ImageChops.multiply(edge, sides)))
    # The card's inner glow, continued along the sides and bottom only.
    # Eroded as if the body ran on above the image, so no ring forms along
    # the top edge; the tail rows are then cut away.
    sides_body = body.copy()
    sides_body.paste(255, (0, 0, w, top + 1))
    below_top = Image.new("L", mask.size, 0)
    below_top.paste(255, (0, top + 1, w, h))
    for k, strength in enumerate((0.28, 0.14, 0.07, 0.03), start=1):
        ring = ImageChops.subtract(erode(sides_body, k), erode(sides_body, k + 1))
        ring = ImageChops.multiply(ring, below_top)
        out.alpha_composite(solid(mask.size, PHOSPHOR, scaled(ring, strength)))
    return out


def badge(label, size=84):
    """An avatar badge (the GM's "GM", the unknown sender's "?"):
    parchment's tile becomes a dark phosphor screen, the label lit in VT323
    with the cards' soft glow around it.
    Drawn at 44px flush in the card's top-left corner (the avatar frame's
    box), so its shape is the card's own at that corner: 4px radius and a
    1px outline in the card's border colour, lying on the card's border
    along the top and left. Authored at 3x (132px)."""
    k = 3
    n = 44 * k
    big = Image.new("L", (n * SS, n * SS), 0)
    ImageDraw.Draw(big).rounded_rectangle([0, 0, n * SS - 1, n * SS - 1], radius=RADIUS * k * SS, fill=255)
    alpha = big.resize((n, n), Image.LANCZOS)
    out = solid(alpha.size, TAG_NEUTRAL, alpha)
    edge = ImageChops.subtract(alpha, erode(alpha, k))
    out.alpha_composite(solid(alpha.size, BORDER, edge))

    font = ImageFont.truetype(str(REPO / VT[0]), size)
    text = Image.new("L", alpha.size, 0)
    d = ImageDraw.Draw(text)
    l, t, r, b = d.textbbox((0, 0), label, font=font)
    d.text(((n - (r - l)) / 2 - l, (n - (b - t)) / 2 - t), label, font=font, fill=255)
    glow = text.filter(ImageFilter.GaussianBlur(6))
    out.alpha_composite(solid(alpha.size, PHOSPHOR, scaled(glow, 0.55)))
    out.alpha_composite(solid(alpha.size, PHOSPHOR, text))
    return out


def build_images():
    return {
        "graphics/frames/cc_card.png": phosphor_frame(CARD_FILL, BORDER, PHOSPHOR),
        "graphics/frames/cc_system_card.png": phosphor_frame(SYSTEM_FILL, BORDER_DIM, PHOSPHOR),
        "graphics/frames/cc_effect_card.png": phosphor_frame(EFFECT_FILL, AMBER_BORDER, AMBER),
        # Daggerheart's hope, in full amber.
        "graphics/frames/cc_card_hope.png": phosphor_frame((58, 42, 6), AMBER, AMBER),
        "graphics/frames/cc_speak_area.png": speech_bubble(),
        "graphics/frames/cc_tag_neutral.png": masked("graphics/frames/cc_tag_neutral.png", TAG_NEUTRAL, BORDER),
        # Square-cornered tile, outlined in full phosphor: a button, not a pill.
        "graphics/frames/cc_card_button.png": masked("graphics/frames/cc_card_button.png", TAG_NEUTRAL, PHOSPHOR),
        "graphics/frames/cc_tag_positive.png": masked("graphics/frames/cc_tag_positive.png", TAG_POSITIVE),
        "graphics/frames/cc_tag_negative.png": masked("graphics/frames/cc_tag_negative.png", TAG_NEGATIVE),
        # Opaque in the card's fill outside the avatar's rounded window.
        "graphics/icons/cc_portrait_cover.png": masked("graphics/icons/cc_portrait_cover.png", CARD_FILL),
        "graphics/icons/cc_portrait_gm.png": badge("GM"),
        "graphics/icons/cc_portrait_unknown.png": badge("?", 116),  # a lone narrow glyph: larger to weigh like "GM"
    }


def font_block(match):
    name = match.group(1)
    file, face, size, color = FONTS[name]
    return (
        f'<font name="{name}">\n'
        f'\t\t<ttf file="{file}" name="{face}" size="{size}" />\n'
        f'\t\t<color value="{color}" />\n'
        f"\t</font>"
    )


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    moved = {}
    for rel, im in build_images().items():
        dst = OUT_DIR / Path(rel).name
        im.save(dst)
        moved[rel] = dst.relative_to(REPO).as_posix()

    # iso-8859-1 declared, UTF-8 punctuation in comments: keep the bytes.
    xml = SRC_XML.read_text(encoding="latin-1")
    xml = re.sub(r"<root>\n\t<!--.*?-->\n", "<root>\n", xml, count=1, flags=re.S)
    fonts_seen = set(re.findall(r'<font name="(cc_[a-z0-9_]+)">', xml))
    if fonts_seen != set(FONTS):
        raise SystemExit(f"FONTS out of step with parchment: {sorted(fonts_seen ^ set(FONTS))}")
    xml = re.sub(r'<font name="(cc_[a-z0-9_]+)">.*?</font>', font_block, xml, flags=re.S)
    xml = re.sub(r'name="(cc_[a-z0-9_]+)"', rf'name="\1__{THEME}"', xml)
    for old, new in moved.items():
        xml = xml.replace(f'file="{old}"', f'file="{new}"')
    header = (
        f"\t<!-- GENERATED by Design/gen_terminal_theme.py from the parchment\n"
        f"\t     theme (\"Dark Terminal\"): edit the generator, not this file.\n"
        f"\t     Fonts: VT323 and IBM Plex Mono, SIL OFL (graphics/fonts/OFL-*.txt). -->\n"
    )
    xml = xml.replace("<root>\n", "<root>\n" + header, 1)
    (OUT_DIR / "theme.xml").write_text(xml, encoding="latin-1")
    print(f"wrote {OUT_DIR.relative_to(REPO)}: {len(moved)} images + theme.xml")


if __name__ == "__main__":
    main()
