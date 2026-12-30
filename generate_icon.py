#!/usr/bin/env python3
"""Generate the 掌舵 app icon: a ship's wheel on a teal gradient.

Pure geometry, no fonts and no macOS-only paths, so it runs on Windows too.
Writes iCTRLApp/Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png as an
RGB PNG with no alpha channel (the App Store asset check rejects alpha).

Adjust the constants below to retune the mark.
"""

import math
import os

from PIL import Image, ImageDraw

SIZE = 1024
SS = 4                      # supersampling factor
N = SIZE * SS
CX = CY = N / 2.0

# background
BG_TOP = (15, 74, 92)
BG_BOTTOM = (22, 138, 155)
BG_GLOW = (40, 180, 200)

# mark
WHEEL_TOP = (255, 255, 255)
WHEEL_BOTTOM = (228, 251, 254)
RING_RGB = (255, 255, 255)
RING_WIDTH = 4 * SS
RING_RADII = (238, 292)

LINE_WIDTH = 34             # spoke and rim thickness, in design px
R_TIP = 432                 # spoke end radius
R_RIM = 352                 # rim radius
R_HUB = 60                  # hub radius
SPOKES = 8


def vgrad(size, top, bottom):
    img = Image.new("RGB", (size, size))
    draw = ImageDraw.Draw(img)
    for y in range(size):
        t = y / (size - 1)
        draw.line([(0, y), (size, y)],
                  fill=tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return img


def wheel_mask():
    mask = Image.new("L", (N, N), 0)
    draw = ImageDraw.Draw(mask)
    lw = LINE_WIDTH * SS
    r_tip, r_rim, r_hub = R_TIP * SS, R_RIM * SS, R_HUB * SS
    for i in range(SPOKES):
        a = math.radians(i * 360.0 / SPOKES - 90)
        x1, y1 = CX + math.cos(a) * r_hub, CY + math.sin(a) * r_hub
        x2, y2 = CX + math.cos(a) * r_tip, CY + math.sin(a) * r_tip
        draw.line([x1, y1, x2, y2], fill=255, width=lw)
        for x, y in ((x1, y1), (x2, y2)):
            draw.ellipse([x - lw / 2, y - lw / 2, x + lw / 2, y + lw / 2], fill=255)
    draw.ellipse([CX - r_rim, CY - r_rim, CX + r_rim, CY + r_rim], outline=255, width=lw)
    draw.ellipse([CX - r_hub, CY - r_hub, CX + r_hub, CY + r_hub], fill=255)
    return mask


def main():
    img = vgrad(N, BG_TOP, BG_BOTTOM)

    glow = Image.new("L", (N, N), 0)
    gdraw = ImageDraw.Draw(glow)
    for k in range(24, 0, -1):
        r = N * 0.62 * k / 24.0
        gdraw.ellipse([CX - r, CY - r, CX + r, CY + r], fill=int(30 * (1 - k / 24.0) ** 1.5))
    img = Image.composite(Image.new("RGB", (N, N), BG_GLOW), img, glow)

    draw = ImageDraw.Draw(img)
    for r in RING_RADII:
        rr = r * SS
        draw.ellipse([CX - rr, CY - rr, CX + rr, CY + rr], outline=RING_RGB, width=RING_WIDTH)

    img.paste(vgrad(N, WHEEL_TOP, WHEEL_BOTTOM), (0, 0), wheel_mask())

    out = img.resize((SIZE, SIZE), Image.LANCZOS).convert("RGB")
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "iCTRLApp", "Assets.xcassets", "AppIcon.appiconset",
                        "icon_1024x1024.png")
    out.save(path, "PNG", optimize=True)
    print("wrote %s (%d B, %dx%d RGB)" % (path, os.path.getsize(path), SIZE, SIZE))


if __name__ == "__main__":
    main()
