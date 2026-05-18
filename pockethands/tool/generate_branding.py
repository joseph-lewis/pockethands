#!/usr/bin/env python3
"""
Regenerate the PocketHands branding source images.

Produces (deterministic, reproducible):
  - assets/branding/icon.png          (1024x1024, opaque)
  - assets/branding/icon_foreground.png (1024x1024, transparent BG, just the
                                         "PH" mark — for Android adaptive
                                         icons)
  - assets/branding/splash.png        (1024x1024, transparent BG, same "PH"
                                         mark — centered on splash bg color)
  - assets/branding/splash_dark.png   (same mark, tinted for dark mode)

Run from the `pockethands/` directory:

    python3 tool/generate_branding.py

Then run the Flutter tooling to fan these out across platforms:

    flutter pub run flutter_launcher_icons
    flutter pub run flutter_native_splash:create

This script is offline / deterministic; no network calls. It is NOT part of
the app build — the generated PNGs are committed.
"""
from __future__ import annotations

import os
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "branding"
OUT.mkdir(parents=True, exist_ok=True)

SIZE = 1024

# OpenHands-ish deep teal. Matches the PRD's "dark UI, brand color is teal"
# vibe without copying any trademarked palette.
BRAND_BG = (15, 76, 92, 255)        # #0F4C5C  deep teal
BRAND_FG = (255, 240, 220, 255)     # #FFF0DC  warm off-white
SPLASH_BG_LIGHT = (255, 255, 255, 255)
SPLASH_BG_DARK = (12, 16, 20, 255)  # #0C1014  near-black


def _load_font(size: int) -> ImageFont.FreeTypeFont:
    """Try a few macOS / Linux system fonts; fall back to Pillow default."""
    candidates = [
        "/System/Library/Fonts/HelveticaNeue.ttc",
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    ]
    for p in candidates:
        if os.path.exists(p):
            try:
                return ImageFont.truetype(p, size=size, index=0)
            except OSError:
                continue
    return ImageFont.load_default()


def _draw_mark(img: Image.Image, fg: tuple[int, int, int, int]) -> None:
    """Draw the 'PH' wordmark centered on `img`."""
    draw = ImageDraw.Draw(img)
    font = _load_font(int(SIZE * 0.46))
    text = "PH"
    # Pillow >=10 uses textbbox.
    bbox = draw.textbbox((0, 0), text, font=font, stroke_width=0)
    w = bbox[2] - bbox[0]
    h = bbox[3] - bbox[1]
    # Anchor compensation: bbox top-left isn't 0,0.
    x = (SIZE - w) // 2 - bbox[0]
    y = (SIZE - h) // 2 - bbox[1]
    draw.text((x, y), text, font=font, fill=fg)

    # Tiny underline accent, like an open-palm baseline.
    bar_w = int(SIZE * 0.32)
    bar_h = int(SIZE * 0.035)
    bar_x = (SIZE - bar_w) // 2
    bar_y = y + h + int(SIZE * 0.04)
    draw.rounded_rectangle(
        (bar_x, bar_y, bar_x + bar_w, bar_y + bar_h),
        radius=bar_h // 2,
        fill=fg,
    )


def build_icon() -> None:
    """Opaque 1024x1024 launcher icon: brand bg + PH mark."""
    img = Image.new("RGBA", (SIZE, SIZE), BRAND_BG)
    _draw_mark(img, BRAND_FG)
    img.save(OUT / "icon.png", format="PNG", optimize=True)


def build_icon_foreground() -> None:
    """Transparent foreground for Android adaptive icons.

    Android adaptive icons expect the foreground to be a 108x108dp drawable
    where only the inner ~66x66dp is the 'safe zone'. We scale our mark
    down to ~61% so it sits inside that safe zone after the launcher's
    parallax/mask is applied.
    """
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    # Render mark on a scratch then paste centered & scaled.
    scratch = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(scratch, BRAND_FG)
    scale = 0.61
    scaled = scratch.resize(
        (int(SIZE * scale), int(SIZE * scale)),
        resample=Image.LANCZOS,
    )
    off = ((SIZE - scaled.width) // 2, (SIZE - scaled.height) // 2)
    img.paste(scaled, off, scaled)
    img.save(OUT / "icon_foreground.png", format="PNG", optimize=True)


def build_splash() -> None:
    """Transparent splash mark, for both light + dark modes.

    flutter_native_splash composites this on top of `color` / `color_dark`
    backgrounds, so the PNG itself must be transparent.
    """
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(img, BRAND_BG)  # dark mark on light bg
    img.save(OUT / "splash.png", format="PNG", optimize=True)

    img_dark = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(img_dark, BRAND_FG)  # light mark on dark bg
    img_dark.save(OUT / "splash_dark.png", format="PNG", optimize=True)


def main() -> None:
    build_icon()
    build_icon_foreground()
    build_splash()
    print(f"Wrote branding PNGs to {OUT}")


if __name__ == "__main__":
    main()
