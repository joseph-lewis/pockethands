---
tags: [project-doc, pockethands, gocode-notify, macos, notifications, code-signing]
date: 2026-06-20
status: complete
---
# GoCode Notify — macOS Signed Helper (Real Native "Allow" Dialog)

## Summary

GoCode's `@trygocode/notify` npm package now ships a **Developer-ID-signed macOS
app bundle** (`GoCodeNotifier.app`, bundle id `com.gocode.notify.helper`, Team
`88DC7KFY7M`) that does the one thing a plain `npx`/`osascript`/`osacompile`
helper could never do: **pop the real native macOS "GoCode Would Like to Send You
Notifications · Allow / Don't Allow" authorization modal**, and post first-class
`UserNotifications` banners attributed to a properly-authorized signed app.

Before this, `gocode-notify permissions` could only open System Settings and ask
the user to hunt for the toggle — macOS does not let an unsigned helper call
`UNUserNotificationCenter.requestAuthorization`, so the modal never appeared.

## What Changed

- **New Swift helper** `native/macos/GoCodeNotifier/main.swift` — a tiny faceless
  (`LSUIElement`) app with three subcommands:
  - `request-permission [--timeout N]` → calls `requestAuthorization`, pops the
    native Allow modal the first time, emits a JSON status line.
  - `notify --title T --body B [--sound 0|1] [--click-app A --click-path P]` →
    posts one banner (now checks real auth status before claiming success).
  - `status` → reports the current `UNAuthorizationStatus` as JSON.
- **Build+sign script** `native/macos/build_and_sign.sh` — compiles a universal
  (arm64 + x86_64) binary, assembles the `.app`, converts the GoCode icon, and
  `codesign`s with the Developer ID identity, hardened runtime, and entitlements
  (`com.apple.security.app-sandbox = false`, needed to `open -a <IDE>` on click).
- **New TS bridge** `src/mac_helper.ts` — installs the signed bundle to a stable
  location, launches it via LaunchServices, reads its JSON result, and caches the
  auth status.
- **Wiring** in `src/desktop_notify.ts`:
  - `requestDesktopPermission` now pops the real signed dialog first; only falls
    back to the open-Settings + priming-banner nudge if the helper is unavailable
    or the user previously denied.
  - `notifyMac` posts via the signed helper **only when the cached auth status is
    `authorized`** (a cheap file read on the hot path), else falls back to the
    legacy `osacompile` applet.
- **Packaging**: `package.json` `files[]` ships `assets/` (the signed `.app`);
  version bumped `0.5.0 → 0.6.0`. Signature verified to survive `npm pack`.
- **Tests**: +15 (505 → 520), including 14 new `mac_helper` tests and signed-path
  `desktop_notify` tests. Suite stays fast (4.6s) via the auth-status cache.

## Architecture / Design Decisions

### The two HARD macOS rules (both confirmed empirically, 2026-06-20)

1. **Launch via LaunchServices (`open`), NEVER exec the inner binary.**
   Running `…/GoCodeNotifier.app/Contents/MacOS/GoCodeNotifier` directly bypasses
   LaunchServices and macOS **auto-denies** the authorization request — and that
   denial *sticks*. We must launch with `open -n <app> --args …`.

2. **Run from a STABLE location, NEVER `/tmp`.** Launching the bundle from `/tmp`
   yields `"Notifications are not allowed for this application"`. So on first use
   we copy the signed bundle from the package's `assets/` to
   `~/.gocode/desktop/GoCodeNotifier.app` (stable, user-owned) and run it there.
   `cp -R` preserves the embedded code signature, so it stays Developer-ID valid.

### Result-file IPC (and the `open --env` gotcha)

`open` discards the launched app's stdout, so the helper writes its JSON result
to a temp file passed via `GOCODE_RESULT_FILE`; the Node side polls that file.
**Critical:** a LaunchServices launch does NOT inherit the caller's environment —
the env passed to the `open` *subprocess* is `open`'s own env, not the launched
app's. The supported mechanism is the **`open --env NAME=VALUE`** flag (per
`open(1)`). `runHelper` uses `--env` as the load-bearing path (subprocess env kept
as a belt-and-braces fallback). This was the #1 Sentinel finding and is the single
most important correctness detail in the feature.

### Pre-signed at build time (zero end-user toolchain)

The bundle is signed by the maintainer (`build_and_sign.sh`) and committed to
`assets/`, so end-users need **no Xcode, no Developer ID, no compile step**. The
one-line `npx` install is unchanged.

### Distinct bundle id

The signed helper uses `com.gocode.notify.helper`, distinct from the legacy
applet's `com.gocode.notify.desktop`, so it owns its own row in System Settings →
Notifications and a poisoned/denied decision on the old shared id can't block it.

### Hot-path performance

Fire-and-forget banners read a cached auth status (`~/.gocode/desktop/.auth-status`),
never a live `open`+poll round-trip (~1s+). The cache is written by the
permission/status flow; a `notify` run (status `posted`) deliberately does NOT
overwrite the cached auth status. This kept the test suite at 4.6s (an early
version that did a live status query per banner blew the suite up to 86s).

## Key Files

- `tools/gocode-notify/native/macos/GoCodeNotifier/main.swift` — Swift helper
- `tools/gocode-notify/native/macos/build_and_sign.sh` — build + Developer-ID sign
- `tools/gocode-notify/native/macos/GoCodeNotifier/{Info.plist,GoCodeNotifier.entitlements}`
- `tools/gocode-notify/src/mac_helper.ts` — install/run/cache bridge
- `tools/gocode-notify/src/desktop_notify.ts` — `notifyMac` + `requestDesktopPermission` wiring
- `tools/gocode-notify/assets/GoCodeNotifier.app` — the committed PRE-SIGNED bundle
- `tools/gocode-notify/test/mac_helper.test.ts` — 14 unit tests

## Testing / Verification

- `tsc` clean; `npm test` → **520 pass / 0 fail / 4.6s**.
- `codesign --verify --strict` on the bundle: valid, Developer ID identity,
  universal (x86_64 + arm64).
- `npm pack` round-trip: the `.app` (incl. `_CodeSignature`) ships intact and the
  signature still validates after extract; exec bit preserved.
- **EMPIRICALLY PROVEN:** the signed `.app` launched via `open` from a stable
  location popped the real native Allow dialog (user clicked Allow).
- Sentinel re-review: `pass_with_warnings`; all HIGH/MEDIUM findings fixed, 2
  low findings fixed (ENOENT vs other-errno in the poller), 2 dismissed as false
  positives (the catch DOES log the real error), 1 security note won't-fixed
  (macOS `os.tmpdir()` is per-user 0700, not shared `/tmp`).

## Banner display: background delivery + the ncprefs gotcha

Two things matter for a banner to actually POP (not just land in history):

1. **Use BACKGROUND delivery.** The `notify` path posts via `center.add()` then
   exits ~150ms later. The system then shows the banner with default routing per
   the user's settings. Do NOT keep the helper alive + `NSApp.activate()` to force
   FOREGROUND delivery — that routes through `willPresent`, and for a transient
   accessory helper the banner gets suppressed straight to Notification Center
   history (the `presented:false` symptom). This is counter-intuitive but matches
   the real-world `Roar` CLI's documented behavior and Apple's docs.

2. **The app needs an `ncprefs` record with a banner alert-style.** macOS has TWO
   stores: the authorization grant (TCC/`usernotificationsd`) AND the display
   prefs (`com.apple.ncprefs` → `apps[]` with a per-app `flags` int encoding
   Banners/Alerts/None + lock-screen + sound). An app can be `authorized` yet have
   NO ncprefs record, in which case macOS shows it in Notification Center but does
   NOT pop a banner. **Re-signing the same bundle id repeatedly with DIFFERENT
   signatures (Dev-ID timestamped → untimestamped → ad-hoc) churns the code
   identity and wedges `usernoted` so it never commits the ncprefs record.**
   `killall usernoted` + re-`request-permission` does NOT fix it — a full
   logout/restart is required, after which the first authorized post creates the
   ncprefs record with banner style and pops normally. **Lesson: sign ONCE with
   the final timestamped Developer-ID signature; don't churn the signature.**

## Known Limitations

- **Signed-banner click-through doesn't route.** The helper exits ~0.4s after
  posting, so its in-process click delegate is gone before a user clicks; a click
  relaunches the app with no args (a no-op `status` run). The signed path's value
  is the real Allow dialog + correct "GoCode" attribution. Reliable click-to-open
  remains the legacy applet's job (via `click-target.tsv`). Documented in
  `notifyMac`.
- **Not notarized.** The bundle is Developer-ID-signed but not yet notarized, so
  `spctl --assess` reports "rejected (Unnotarized Developer ID)". `codesign`
  validation passes. Notarization is an optional `NOTARIZE=1` path in the build
  script for a future hardening pass.

## Phone ↔ Computer sync & turning notifications off

Desktop banners cover the **same events** as the phone push, with **word-for-word
identical copy** (a test-pinned port of the server's `_decorated_title` + the
Flutter client in `notify_copy.ts`, enforced by `notify_copy.test.ts`):

| Event | Title | Emoji |
|---|---|---|
| Agent asks a question (`awaiting_input`) | "Agent needs you" | ❓ |
| Agent finished (`finished`) | "Agent finished" | ✅ |
| Agent hit an error (`error`) | "Agent hit an error" | ❌ |
| Autopilot/Ralph waiting (`ralph_waiting`) | needs you | ❓ |
| Autopilot halted (`loop_halted`) | "Autopilot halted — needs you" | ⚠️ |
| Autopilot finished (`loop_completed`) | "Autopilot finished" | ✅ |

**Two independent ways to turn the COMPUTER banner off:**

1. **Server-synced GoCode setting** (`settings.desktop.enabled`) — flip it from the
   phone app, the in-app settings, or the terminal, and it silences the computer
   banner **without** touching the phone push. `on_stop.ts` reads the SAME
   server-synced `NotifySettings` the phone push uses, so a toggle anywhere
   propagates everywhere. The server schema (`notify_settings_schema.py`,
   `desktop.enabled` / `desktop.sound`) was deployed in image `e3d9abf-patches-v80`
   (2026-06-20). `desktop.sound:false` keeps the banner but drops the sound.
2. **OS-level** — System Settings → Notifications → **GoCode** → toggle
   "Allow Notifications" off (or set the alert style to None). This is the
   standard macOS per-app control and is fully independent of the phone.

The phone toggle and the computer's macOS toggle are independent device-level
controls; the GoCode `desktop.enabled` setting is the cross-device switch.

## Verified live (2026-06-20, macOS 26.4)

- Native "GoCode would like to send notifications" Allow dialog popped; after
  Allow, a branded top-right banner appeared **with sound** — NO Mac restart
  needed. A fresh `npx @trygocode/notify` install gets the same signed bundle.
- `@trygocode/notify@0.6.0` published to npm; the Developer-ID signature was
  verified intact on a fresh download from the registry (TeamID 88DC7KFY7M).
- Earlier "banner only in history / needs restart" symptoms were artifacts of dev
  testing (repeated re-signing with different identities → ad-hoc test sigs), NOT
  something a real one-time install hits. The `defaults export com.apple.ncprefs`
  "0 entries" signal was a STALE on-disk cache on macOS 26.4 and is unreliable —
  the only ground truth is whether a banner visibly pops.

## Dependencies / Side Effects

- If you edit `main.swift`, you MUST re-run `native/macos/build_and_sign.sh` and
  commit the regenerated `assets/GoCodeNotifier.app` — the bundle is shipped, not
  built on install.
- `HELPER_BUNDLE_ID` in `mac_helper.ts`, the `CFBundleIdentifier` in `Info.plist`,
  and `BUNDLE_ID` in `build_and_sign.sh` MUST stay in sync.
- The ES-module import cycle between `mac_helper.ts` and `desktop_notify.ts` is
  safe today (all cross-refs are inside function bodies); do not add top-level
  initialization that depends on the other module.

