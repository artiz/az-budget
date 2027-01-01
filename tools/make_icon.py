#!/usr/bin/env python3
"""Draw the launcher icon: the wallet with "AZ", black and red on paper,
in the azsw.dev palette, with small corner radii.

    python3 tools/make_icon.py      # needs Pillow

Writes app/assets/icon/icon.png (1024), app/distribution/play-icon-512.png
(the Play Store listing icon, uploaded by hand), the
legacy app/android/.../mipmap-*/ic_launcher.png and the adaptive icon's
ic_launcher_foreground.png / ic_launcher_background.png (108 dp canvas,
the wallet inside the 66 dp safe zone). The "AZ" is set in Jost Black from
app/assets/fonts, the font of the app.
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"
RES = APP / "android/app/src/main/res"
FONT = APP / "assets/fonts/Jost-Black.ttf"

PAPER = (0xF4, 0xEF, 0xE2, 255)
INK = (0x15, 0x12, 0x0F, 255)
RED = (0xC9, 0x2D, 0x17, 255)
CLASP = (0x2E, 0x28, 0x23, 255)  # a step lighter than the ink, as the old clasp

# Drawn on a 1024 grid, then scaled: the same geometry as the old icon
# (card 143..880 x 246..777), only the radii and colours change.
S = 4  # supersampling for clean edges


def wallet(size: int, scale: float, offset: tuple[float, float], background: tuple | None) -> Image.Image:
    """The wallet at [scale] of the 1024 grid, moved by [offset] (in grid units)."""
    big = size * S
    img = Image.new("RGBA", (big, big), background or (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    k = big / 1024 * scale
    ox, oy = offset

    def box(x0, y0, x1, y1):
        return [(x0 + ox) * k, (y0 + oy) * k, (x1 + ox) * k, (y1 + oy) * k]

    r_card = 22 * k  # was ~80: "sharp rounds"
    # Body, then the red flap over its top part (rounded on top only): a
    # band of 64, a third of the old flap's 191, so the black body carries
    # the icon; "AZ" and the clasp stay centred on the body (310..777).
    d.rounded_rectangle(box(143, 246, 880, 777), radius=r_card, fill=INK)
    d.rounded_rectangle(box(143, 246, 880, 310), radius=r_card, fill=RED, corners=(True, True, False, False))
    # Clasp: a dark tile with the red dot.
    d.rounded_rectangle(box(667, 468, 858, 628), radius=8 * k, fill=CLASP)
    cx, cy, rr = 762.5 + ox, 548 + oy, 28
    d.ellipse([(cx - rr) * k, (cy - rr) * k, (cx + rr) * k, (cy + rr) * k], fill=RED)
    # "AZ" in Jost Black, red on the black body, in the old letters' box
    # (215..512 x 465..630), centred on it.
    font = ImageFont.truetype(str(FONT), int(236 * k))
    text = "AZ"
    l, t, r, b = d.textbbox((0, 0), text, font=font)
    bx0, by0, bx1, by1 = box(207, 462, 520, 632)
    x = bx0 + (bx1 - bx0 - (r - l)) / 2 - l
    y = by0 + (by1 - by0 - (b - t)) / 2 - t
    d.text((x, y), text, font=font, fill=RED)
    return img.resize((size, size), Image.LANCZOS)


def main() -> None:
    # The full icon: wallet on paper (store, legacy launcher).
    full = wallet(1024, 1.0, (0, 0), PAPER)
    full.save(APP / "assets/icon/icon.png")
    # The Play Store listing icon is uploaded by hand (Play Console → Store
    # presence → Main store listing): 512 x 512, 32-bit PNG.
    full.resize((512, 512), Image.LANCZOS).save(APP / "distribution/play-icon-512.png")
    legacy = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    adaptive = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
    for density, px in legacy.items():
        full.resize((px, px), Image.LANCZOS).save(RES / f"mipmap-{density}/ic_launcher.png")
    # Adaptive: the old foreground spans 110..322 of 432 (49 %), centred;
    # 0.66 of the 1024 grid gives the same. Its corners stay inside the
    # 66 dp safe circle (half-diagonal 130 of 132 px at 432).
    fg_scale = 0.66
    shift = (1024 / fg_scale - 1024) / 2  # centre the scaled grid on the canvas
    for density, px in adaptive.items():
        wallet(px, fg_scale, (shift, shift), None).save(RES / f"mipmap-{density}/ic_launcher_foreground.png")
        Image.new("RGBA", (px, px), PAPER).save(RES / f"mipmap-{density}/ic_launcher_background.png")


if __name__ == "__main__":
    main()
