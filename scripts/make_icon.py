"""Draws Contour's app icon: topographic contour lines on OLED black, one amber route across them.

Usage: python3 scripts/make_icon.py Contour/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png
Needs Pillow. Rendered at 4x and downsampled for clean anti-aliased hairlines. No transparency (App Store rule).
"""
import math
import sys

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 4
S = SIZE * SCALE


def ring(cx, cy, r, wobble, phase, n=720):
    pts = []
    for i in range(n + 1):
        a = 2 * math.pi * i / n
        rr = r * (1
                  + wobble * 0.55 * math.sin(2 * a + phase)
                  + wobble * 0.30 * math.sin(3 * a + 1.7 * phase)
                  + wobble * 0.15 * math.sin(5 * a + 0.4 + phase))
        pts.append((cx + rr * math.cos(a), cy + rr * math.sin(a) * 0.86))
    return pts


def main(out):
    img = Image.new("RGB", (S, S), (0, 0, 0))
    d = ImageDraw.Draw(img)
    cx, cy = S * 0.58, S * 0.44
    rings = 11
    for k in range(rings):
        t = k / (rings - 1)
        r = S * (0.06 + 0.62 * t)
        shade = int(255 * (0.92 - 0.62 * t))
        width = int(SCALE * (5.0 if k in (0, 4, 8) else 2.6))
        d.line(ring(cx, cy, r, 0.10 + 0.05 * t, 0.6 + 1.3 * t), fill=(shade, shade, shade), width=width, joint="curve")
    # Summit: a solid visit dot.
    dot = S * 0.022
    d.ellipse([cx - dot, cy - dot, cx + dot, cy + dot], fill=(255, 255, 255))
    # One route in transit amber, crossing the contours.
    route = []
    for i in range(200):
        x = S * (0.06 + 0.88 * i / 199)
        y = S * (0.86 - 0.52 * (i / 199) ** 1.3) + S * 0.035 * math.sin(i / 18)
        route.append((x, y))
    d.line(route, fill=(245, 158, 11), width=int(SCALE * 9), joint="curve")
    img = img.resize((SIZE, SIZE), Image.LANCZOS)
    img.save(out, "PNG")


if __name__ == "__main__":
    main(sys.argv[1])
