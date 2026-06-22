---
tags: [project-doc, openhandapp, gocode, notifications, desktop, cli]
date: 2026-06-18
status: complete
---
# GoCode Notify — Branded Desktop Notifications

## Summary

Added **branded native desktop notifications** to the `@trygocode/notify` NPX
package (v0.4.0). Every event that already pings the user's phone via FCM
(agent finished a turn, errored, went idle, loop completed/halted, auto-push)
now ALSO raises a real, **GoCode-branded** OS banner on the computer the user
is working on — macOS, Windows, and Linux. It is **ON by default** when the
package is installed and is governed by the **same server-synced settings** as
the phone push, so a toggle in the GoCode app or the terminal flips the computer
banner everywhere.

Crucially this was done with **zero new npm dependencies** (OS-native tools
only), so the existing one-line install (`npx @trygocode/notify@latest setup`)
is completely unchanged.

## What Changed

### NPX package (`tools/gocode-notify/`)
- **New module `src/desktop_notify.ts`** — `notifyDesktop({title, body, kind,
  sound})` raises ONE branded banner per platform. Best-effort + total: never
  throws, never rejects, 5s self-timeout, always resolves (same non-blocking
  contract as the phone `send`).
- **`src/on_stop.ts`** — the end-of-turn dispatcher now fires the desktop banner
  in PARALLEL with the phone send (plain-send path) and mirrors the push
  notification on the auto-push path (only when the push actually notified —
  not on no-op outcomes). Gated on `settings.desktop.enabled !== false`.
  New injectable `notifyDesktopImpl` + `DesktopResult` on `OnStopResult`. New
  exported `kindLabel()` helper for the banner body.
- **`src/settings.ts`** — new `DesktopSettings` interface, `desktop` block in
  `DEFAULT_NOTIFY_SETTINGS` (`enabled:true, sound:true`), and `desktop.enabled` /
  `desktop.sound` in `KEY_SPECS` so `gocode-notify config set desktop.enabled
  false` validates.
- **`src/cli.ts`** — `gocode-notify test --desktop` fires a branded local banner
  for install verification (interactive: non-zero exit on failure).
- **`assets/gocode-icon.{png,ico}`** — bundled GoCode brand icon (from
  `brand-assets/favicon_and_web_icon_files/`) used to brand the banners; added
  to `package.json` `files[]`.
- Version bumped `0.3.4 → 0.4.0` (package.json + `src/version.ts` in lockstep,
  as the publish workflow requires).

### Server (overlay)
- `.pockethands-patches/v0/openhands/server/push/notify_settings_schema.py` —
  added the `desktop` block to `default_settings()` (`enabled:true, sound:true`)
  and a strict `_validate_desktop` validator registered in `_TOP_VALIDATORS`
  (rejects unknown nested keys + non-bool values). Without this the server would
  422 a `desktop.*` write.

### Flutter app
- `lib/features/settings/notify/notify_settings.dart` — new `DesktopSettings`
  model (forgiving parse, `copyWith`, `toJson`) wired into `NotifySettings`.
- `lib/features/settings/notify/notify_settings_controller.dart` — new
  `setDesktopEnabled` / `setDesktopSound` setters (optimistic + minimal partial
  diff, same pattern as the other setters).
- `lib/features/settings/notify/notify_settings_screen.dart` — a "Desktop
  notifications" `SwitchListTile` (+ a "Desktop sound" sub-toggle) in the Notify
  settings screen.

## Architecture / Design Decisions

### Branding without breaking the one-liner (the key constraint)
The user required branding ("GoCode" name + icon), ON-by-default, AND no change
to the one-line install. Resolution per platform, all OS-native (no npm deps):

- **macOS** — a bare `osascript display notification` is attributed to "Script
  Editor". To brand it, on first banner we `osacompile` a tiny AppleScript app
  bundle to `~/.gocode/desktop/GoCode.app` (CFBundleName = "GoCode") and convert
  the bundled PNG → `applet.icns` via `sips`. `osacompile`/`sips` ship with every
  Mac (no Xcode/Swift/Homebrew). The applet reads banner text from env vars
  (`GOCODE_NOTIFY_TITLE/MESSAGE/SOUND`) so it is compiled ONCE and reused. If
  setup fails, it falls back to an unbranded `osascript` banner (degrade, never
  block). **Verified end-to-end from the packed tarball via `npx`.**
- **Windows** — a WinRT `ToastGeneric` toast bound to an AppUserModelID
  (`GoCode.Notify`). Unpackaged apps must have a Start-Menu `.lnk` carrying that
  AUMID for Windows to brand the toast; we create it once via inline PowerShell
  (incl. stamping `System.AppUserModel.ID` on the shortcut through the property
  store). PowerShell + WinRT ship with Windows 10/11.
- **Linux** — `notify-send -a GoCode -i <icon>` (the `-a`/`-i` flags brand it).

### ON-by-default + single source of truth
`desktop.enabled` defaults to `true` in all three mirrors (CLI `settings.ts`,
server `notify_settings_schema.py`, Flutter `notify_settings.dart`). Because the
banner fires on the LOCAL `on-stop` path, it appears even before the server
round-trip — so it works on day one of install with no configuration. The same
server-synced blob drives the phone push, so flipping the toggle on the phone
silences the computer (and vice-versa).

### Desktop does NOT inherit phone foreground-suppression
The server suppresses a PHONE push when the app is open on that exact chat
(presence heartbeat). Desktop banners deliberately do NOT inherit that — the
whole point is to notify the computer when you've tab-switched away. Since the
banner fires locally, it is naturally independent of server presence.

### Machine-level opt-out
`GOCODE_NOTIFY_NO_DESKTOP=1` hard-disables all local banners for a machine
(headless servers / CI / SSH) regardless of settings — checked first thing in
`notifyDesktop` so it never spawns a process. The on_stop test suite sets this
so unit tests never raise real OS banners (node `--test` runs each file in its
own process, so it doesn't leak into the desktop_notify unit tests which inject
their own runner).

## Key Files

- `tools/gocode-notify/src/desktop_notify.ts` — the branded banner engine
- `tools/gocode-notify/src/on_stop.ts` — wiring into the end-of-turn dispatcher
- `tools/gocode-notify/src/settings.ts` — `desktop.*` schema + defaults + KEY_SPECS
- `tools/gocode-notify/assets/gocode-icon.{png,ico}` — bundled brand icon
- `.pockethands-patches/v0/openhands/server/push/notify_settings_schema.py` — server validator
- `pockethands/lib/features/settings/notify/notify_settings*.dart` — Flutter model/controller/screen

## Testing / Verification

- **CLI:** 462 `node:test` tests pass, incl. a new `test/desktop_notify.test.ts`
  (per-platform command selection via injected runner, branded .app compiled
  once + reused, escaping helpers, never-throws contract, unsupported-platform
  skip, Windows toast XML carries AUMID) and 6 new `on_stop` integration tests
  (fires alongside send, suppressed when `enabled:false`, fires on push when
  notified, no-op on clean push, dry-run skip, default-ON when key absent).
- **Server:** `test_notify_settings_schema.py` updated (desktop default shape,
  partial-diff validation, unknown-key + non-bool rejection, canonical key set);
  105 schema tests pass.
- **Flutter:** `notify_settings_test.dart` desktop round-trip test added; notify
  settings model + controller tests pass (44); `flutter analyze` clean.
- **Real E2E (macOS):** `npm pack` → `npx ./trygocode-notify-0.4.0.tgz test
  --desktop` raised a real branded banner; verified `GoCode.app` compiled with
  `CFBundleName = GoCode` and a 64KB `applet.icns` (GoCode icon) embedded.

## Deploy Notes (next steps — user-owned)

1. **npm publish** the package (`tools/gocode-notify/`) at v0.4.0 — see
   `docs/GOCODE_NOTIFY_MANUAL_STEPS.md`. The `.github/workflows/notify-publish.yml`
   workflow enforces the version/`version.ts` match (already in lockstep).
2. **Server rebuild/redeploy** to bake the `notify_settings_schema.py` overlay
   change (so `desktop.*` writes validate) — see deploy runbook §2.5.
3. **Flutter app build** to ship the new Desktop notifications toggle.

The CLI desktop banners work the instant a user installs/upgrades the package
(local-first); the server + app changes only matter for the settings TOGGLE
round-trip (the CLI defaults ON locally regardless).

## Dependencies / Side Effects

- Zero new npm runtime deps (OS tools only). The install one-liner is unchanged.
- The three settings mirrors (CLI / server / Flutter) MUST stay in lockstep — if
  you add another `desktop.*` key, update all three + their tests.
- First macOS banner writes `~/.gocode/desktop/GoCode.app` (cached). First
  Windows banner creates a Start-Menu `GoCode.lnk` (cached). Both are removed by
  deleting `~/.gocode/` (the existing uninstall story).
