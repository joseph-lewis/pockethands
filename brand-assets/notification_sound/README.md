# GoCode notification sound — "rising bubble"

The custom global notification sound for the GoCode app. A deep
"blop blop blop" that continuously rises in pitch like a single air
bubble ascending to the surface of a fish tank.

- **Duration:** ~0.52s
- **Format master:** 48 kHz, mono, low-passed at 2.2 kHz (warm, never shrill)
- **Origin:** 100% synthesized locally (sox + ffmpeg + afconvert) — no
  third-party audio, no license encumbrance. Fully ours.

## Files

| File | Purpose |
|---|---|
| `gocode_notify.wav` | Lossless master (source of all other formats) |
| `gocode_notify.mp3` | Preview / source-of-truth compressed copy |
| `gocode_notify.ogg` | **Android** delivery format → `android/app/src/main/res/raw/gocode_notify.ogg` |
| `gocode_notify.caf` | **iOS** delivery format (IMA4 ADPCM) → bundled in `ios/Runner/` |
| `_synthesis_recipe.sh` | Reproduces all of the above from scratch |

## Where the delivery copies live in the app

- Android: `pockethands/android/app/src/main/res/raw/gocode_notify.ogg`
  (referenced as `gocode_notify` — no extension, lowercase only)
- iOS: `pockethands/ios/Runner/gocode_notify.caf`
  (must be added to the Xcode "Copy Bundle Resources" build phase)

## Wiring

The code that makes this the **global default** for every user is tracked
in the queued Ralph PRD: `docs/POCKETHANDS_NOTIFICATION_SOUND_PRD_2026-06-05.md`.
That covers the Android notification channel `sound:`, the iOS foreground
presentation, and the server-side FCM payload `sound` field for the
background (app-closed) path.

## Regenerating

```bash
cd brand-assets/notification_sound
./_synthesis_recipe.sh
```
