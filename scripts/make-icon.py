#!/usr/bin/env python3
"""Render the micro_terminal app icon and install it as Resources/AppIcon.icns.

Design: a deep-ink squircle with a bold amber chevron and a pale block cursor (a
terminal prompt + cursor), a warm ambient glow, fine grain + scanlines, and a hairline
inner border. Run after changing the geometry or palette; then rebuild the bundle with
scripts/build-app.sh.

Usage: python3 scripts/make-icon.py
"""
import os
import random
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFilter

S = 1024
INSET = 100
RADIUS = 185
AMBER_TOP = (255, 208, 138)
AMBER_BOTTOM = (255, 138, 61)
CURSOR_TOP = (244, 248, 252)
CURSOR_BOTTOM = (198, 212, 226)
BG_TOP = (10, 14, 20)
BG_BOTTOM = (27, 34, 48)

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def vertical_gradient(size, top, bottom):
    g = Image.new("RGBA", size)
    d = ImageDraw.Draw(g)
    for y in range(size[1]):
        t = y / (size[1] - 1)
        r = int(top[0] + (bottom[0] - top[0]) * t)
        gg = int(top[1] + (bottom[1] - top[1]) * t)
        b = int(top[2] + (bottom[2] - top[2]) * t)
        d.line([(0, y), (size[0], y)], fill=(r, gg, b, 255))
    return g


def squircle_mask(size, inset, radius):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).rounded_rectangle([inset, inset, size[0] - inset, size[1] - inset],
                                        radius=radius, fill=255)
    return m


def polyline_mask(size, pts, width):
    m = Image.new("L", size, 0)
    d = ImageDraw.Draw(m)
    d.line(pts, fill=255, width=width, joint="curve")
    r = width // 2
    for (x, y) in (pts[0], pts[-1]):
        d.ellipse([x - r, y - r, x + r, y + r], fill=255)
    return m


def render():
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    mask = squircle_mask((S, S), INSET, RADIUS)
    img.paste(vertical_gradient((S, S), BG_TOP, BG_BOTTOM), (0, 0), mask)

    # warm ambient glow behind the glyph
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([190, 190, 834, 834], fill=(255, 140, 60, 46))
    glow = glow.filter(ImageFilter.GaussianBlur(120))
    img = Image.alpha_composite(img, Image.composite(glow, Image.new("RGBA", (S, S)), mask))

    # chevron + block cursor
    chevron = polyline_mask((S, S), [(270, 330), (540, 512), (270, 694)], 100)
    cursor_m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(cursor_m).rounded_rectangle([600, 400, 750, 624], radius=30, fill=255)
    glyph = Image.new("L", (S, S), 0)
    glyph.paste(chevron, (0, 0), chevron)
    glyph.paste(cursor_m, (0, 0), cursor_m)

    glow_layer = Image.new("RGBA", (S, S), (255, 170, 90, 0))
    glow_layer.putalpha(glyph.filter(ImageFilter.GaussianBlur(26)).point(lambda v: int(v * 0.55)))
    img = Image.alpha_composite(img, Image.composite(glow_layer, Image.new("RGBA", (S, S)), mask))

    img.paste(vertical_gradient((S, S), AMBER_TOP, AMBER_BOTTOM), (0, 0), chevron)
    img.paste(vertical_gradient((S, S), CURSOR_TOP, CURSOR_BOTTOM), (0, 0), cursor_m)

    # fine grain + scanlines
    random.seed(7)
    noise = Image.effect_noise((S, S), 22).convert("L")
    grain = Image.new("RGBA", (S, S), (255, 255, 255, 0))
    grain.putalpha(noise.point(lambda v: int(v * 0.05)))
    img = Image.alpha_composite(img, grain)

    scan = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sd = ImageDraw.Draw(scan)
    for y in range(INSET, S - INSET, 4):
        sd.line([(INSET, y), (S - INSET, y)], fill=(0, 0, 0, 8))
    img = Image.alpha_composite(img, Image.composite(scan, Image.new("RGBA", (S, S)), mask))

    # hairline inner border
    border = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(border).rounded_rectangle([INSET, INSET, S - INSET, S - INSET],
                                             radius=RADIUS, outline=(255, 255, 255, 22), width=3)
    img = Image.alpha_composite(img, border)

    final = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    final.paste(img, (0, 0), mask)
    return final


def main():
    final = render()
    with tempfile.TemporaryDirectory() as tmp:
        iconset = os.path.join(tmp, "AppIcon.iconset")
        os.makedirs(iconset)
        for base in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = base * scale
                name = f"icon_{base}x{base}{'@2x' if scale == 2 else ''}.png"
                final.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
        out = os.path.join(REPO, "Resources", "AppIcon.icns")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
        print("wrote", out)


if __name__ == "__main__":
    main()
