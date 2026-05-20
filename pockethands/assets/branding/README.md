# PocketHands branding source assets

These four PNGs are the **source** images for the app's launcher icon and
splash screen. They are NOT bundled into the app binary — they are
consumed at build-time by `flutter_launcher_icons` and
`flutter_native_splash`, which fan them out across the Android `mipmap-*`
folders + adaptive-icon XML and the iOS `AppIcon.appiconset` /
`LaunchImage.imageset` directories.

| File | Purpose |
|---|---|
| `icon.png` | 1024×1024 opaque launcher icon (brand teal + "PH" mark). Used by `flutter_launcher_icons` for both Android legacy mipmaps and iOS `AppIcon.appiconset`. |
| `icon_foreground.png` | 1024×1024 transparent foreground for Android 8+ adaptive icons. The mark is pre-shrunk into the 66/108 safe zone so the launcher's parallax mask doesn't clip it. |
| `splash.png` | 1024×1024 transparent centered "PH" mark in **dark teal** — for light-mode splash on a white background. |
| `splash_dark.png` | 1024×1024 transparent centered "PH" mark in **warm off-white** — for dark-mode splash on a near-black background. |

## Regenerating

The PNGs are deterministic; they can be rebuilt from `tool/generate_branding.py`:

```sh
# from pockethands/
python3 tool/generate_branding.py
dart run flutter_launcher_icons
dart run flutter_native_splash:create
```

Then commit any changed platform files under `android/` and `ios/`.

## Colors

| Token | Hex | Where |
|---|---|---|
| `BRAND_BG`   | `#0F4C5C` | Adaptive-icon background tile, dark-mode mark color |
| `BRAND_FG`   | `#FFF0DC` | Icon mark color (warm off-white) |
| Splash bg (light) | `#FFFFFF` | `flutter_native_splash.color` |
| Splash bg (dark)  | `#0C1014` | `flutter_native_splash.color_dark` |

Changing colors? Edit `tool/generate_branding.py` AND the
`flutter_launcher_icons` / `flutter_native_splash` blocks in `pubspec.yaml`,
then re-run the steps above.
