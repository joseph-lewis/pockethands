#!/usr/bin/env python3
"""
Regenerate the GoCode branding source images.

Produces (deterministic, reproducible):
  - assets/branding/icon.png            (1024x1024, opaque)
  - assets/branding/icon_foreground.png (1024x1024, transparent BG, just the
                                         GoCode ">_" mark — for Android
                                         adaptive icons)
  - assets/branding/splash.png          (1024x1024, transparent BG, same ">_"
                                         mark — composited on the light splash
                                         bg by flutter_native_splash)
  - assets/branding/splash_dark.png     (same mark, tinted for dark mode)

The mark is a stylised terminal prompt: a bold rounded ">" go-chevron (the
"Go") followed by a blinking-cursor block (the "Code"). It mirrors the SVG
master at assets/branding/gocode_logo.svg. No "PH"/wordmark glyphs are drawn.

Run from the `pockethands/` directory:

    python3 tool/generate_branding.py

Then run the Flutter tooling to fan these out across platforms:

    dart run flutter_launcher_icons
    dart run flutter_native_splash:create

This script is offline / deterministic; no network calls and no SVG
rasterisation (the mark is drawn directly with Pillow primitives, so it works
in sandboxes without `cairosvg`). It is NOT part of the app build — the
generated PNGs are committed.
"""
from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "branding"
OUT.mkdir(parents=True, exist_ok=True)

SIZE = 1024

# GoCode palette (§5.1 of the rebrand PRD) — indigo-navy "night terminal"
# background with a mint-green "go" chevron + cool off-white cursor. This
# deliberately moves away from the old teal "PH" mark.
GOCODE_BG = (11, 16, 32, 255)         # #0B1020  deep indigo-navy
GOCODE_BG_2 = (20, 27, 51, 255)       # #141B33  gradient companion (tile)
GOCODE_ACCENT = (61, 220, 151, 255)   # #3DDC97  mint-green ">" chevron
GOCODE_FG = (232, 238, 247, 255)      # #E8EEF7  cool off-white cursor block
GOCODE_ACCENT_2 = (91, 140, 255, 255)  # #5B8CFF  secondary highlight

SPLASH_BG_DARK = (11, 16, 32, 255)    # #0B1020  near-black, matches icon bg


def _diag_gradient_tile() -> Image.Image:
    """Opaque rounded-square tile with a top-left→bottom-right gradient.

    Mirrors the SVG `linearGradient` from GOCODE_BG → GOCODE_BG_2. Drawn
    per-pixel-row diagonally so it stays deterministic and dependency-free.
    """
    base = Image.new("RGBA", (SIZE, SIZE), GOCODE_BG)
    grad = Image.new("RGBA", (SIZE, SIZE))
    px = grad.load()
    r0, g0, b0, _ = GOCODE_BG
    r1, g1, b1, _ = GOCODE_BG_2
    denom = (SIZE - 1) * 2
    for y in range(SIZE):
        for x in range(SIZE):
            t = (x + y) / denom  # 0 at top-left, 1 at bottom-right
            px[x, y] = (
                int(r0 + (r1 - r0) * t),
                int(g0 + (g1 - g0) * t),
                int(b0 + (b1 - b0) * t),
                255,
            )
    base.alpha_composite(grad)
    # Rounded-square mask (rx≈224 at 1024, matching the SVG tile).
    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, SIZE - 1, SIZE - 1), radius=224, fill=255
    )
    out = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    out.paste(base, (0, 0), mask)
    return out


def _draw_mark(
    img: Image.Image,
    chevron_fill: tuple[int, int, int, int],
    cursor_fill: tuple[int, int, int, int],
) -> None:
    """Draw the GoCode ">_" mark centered on `img`.

    A bold rounded ">" chevron (two thick rounded segments) plus a rounded
    cursor block to its lower-right. Geometry matches gocode_logo.svg.
    """
    draw = ImageDraw.Draw(img)

    # ">" chevron: M360 332 L556 512 L360 692, stroke-width 84, round caps.
    chevron = [(360, 332), (556, 512), (360, 692)]
    draw.line(chevron, fill=chevron_fill, width=84, joint="curve")
    # Pillow's `line` doesn't round the end caps, so cap them with circles.
    cap_r = 42  # = stroke-width / 2
    for cx, cy in (chevron[0], chevron[-1]):
        draw.ellipse(
            (cx - cap_r, cy - cap_r, cx + cap_r, cy + cap_r), fill=chevron_fill
        )

    # cursor block (the "code"): rect x600 y600 w150 h84 rx20.
    draw.rounded_rectangle((600, 600, 750, 684), radius=20, fill=cursor_fill)


def build_icon() -> None:
    """Opaque 1024x1024 launcher icon: gradient tile + ">_" mark."""
    img = _diag_gradient_tile()
    _draw_mark(img, GOCODE_ACCENT, GOCODE_FG)
    img.save(OUT / "icon.png", format="PNG", optimize=True)


def build_icon_foreground() -> None:
    """Transparent foreground for Android adaptive icons.

    Android adaptive icons expect the foreground to be a 108x108dp drawable
    where only the inner ~66x66dp is the 'safe zone'. We scale the mark down
    to ~61% so it sits inside that safe zone after the launcher's
    parallax/mask is applied.
    """
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    scratch = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(scratch, GOCODE_ACCENT, GOCODE_FG)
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
    backgrounds, so the PNG itself must be transparent. On the light (white)
    splash we draw the mark in the dark indigo bg tone for contrast; on the
    dark splash we draw it in mint/off-white.
    """
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(img, GOCODE_BG, GOCODE_BG)  # dark mark on light bg
    img.save(OUT / "splash.png", format="PNG", optimize=True)

    img_dark = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    _draw_mark(img_dark, GOCODE_ACCENT, GOCODE_FG)  # mint+off-white on dark bg
    img_dark.save(OUT / "splash_dark.png", format="PNG", optimize=True)


def main() -> None:
    build_icon()
    build_icon_foreground()
    build_splash()
    print(f"Wrote GoCode branding PNGs to {OUT}")


if __name__ == "__main__":
    main()
