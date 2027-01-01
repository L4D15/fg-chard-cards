#!/usr/bin/env python3
"""Generate the power card's group-header rule: a plain white 1024px strip,
sized to the header's free width and tinted with the group's colour by
the card script (bitmap widgets take setColor). Wide because FG shrinks
a bitmap widget's icon to its size but does not stretch it. Pure stdlib,
no Pillow.
"""
import os
import struct
import zlib

OUT = os.path.join(os.path.dirname(__file__), "..", "graphics", "icons")


def png(w, h, rgba):
    raw = b"".join(b"\x00" + bytes(rgba) * w for _ in range(h))

    def chunk(tag, data):
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw))
            + chunk(b"IEND", b""))


def main():
    with open(os.path.join(OUT, "cc_rule.png"), "wb") as f:
        f.write(png(1024, 1, (255, 255, 255, 255)))
    print("wrote", os.path.abspath(OUT))


if __name__ == "__main__":
    main()
