---
tags: [project-doc, openhandapp, gocode-notify, notifications, desktop]
date: 2026-06-18
status: complete
---
# GoCode Notify — Word-for-Word Desktop Banner + macOS Click-Through (0.4.0)

## Summary

`@trygocode/notify@0.4.0` makes the **branded desktop banner read word-for-word
identical to the phone push** and adds **best-effort macOS click-through** that
opens the IDE window for the relevant project. Both ride the same server-synced
`desktop.*` settings as the rest of the desktop-notification feature, so a toggle
in the Flutter app or `gocode-notify config set desktop.enabled false` flips the
computer banner everywhere. Published to npm and installed globally on the Mac.

## What Changed

- **New `tools/gocode-notify/src/notify_copy.ts`** — a zero-dependency port of the
  server's notification decoration and the Flutter client's, so the LOCAL banner
  reproduces the EXACT string the phone shows (no server round-trip on a
  best-effort banner). Exports:
  - `STATUS_EMOJI` (mirror of `dispatcher._STATUS_EMOJI` / client `_statusEmojiFor`)
  - `DEFAULT_TITLES` / `DEFAULT_BODIES` (mirror of `notify_routes._DEFAULT_TITLES` /
    `_DEFAULT_BODIES` + `dispatcher.LOOP_KIND_COPY`)
  - `sourceLabelFor()` (mirror of client `sourceLabelFor` / server `_source_label`)
  - `truncateNotificationName()` (mirror of `_truncate_notification_name`, cap 40)
  - `decorateTitle()` / `decorateBody()` (mirror of `_decorated_title` /
    `_decorated_body`)
- **`tools/gocode-notify/src/on_stop.ts`** — both `fireDesktop` callsites
  (auto-push + plain-send) now build the banner with `decorateTitle`/`decorateBody`
  instead of the old `GoCode — <project>` wording. Added `ideAppNameFor()` +
  `clickTarget()` to map the source IDE → macOS app name and the agent's `cwd` →
  project path.
- **`tools/gocode-notify/src/desktop_notify.ts`** — added `ClickTarget` +
  `click?` on the payload, `macClickTargetPath()` + `writeMacClickTarget()`, and a
  `MAC_BUNDLE_VERSION` marker. The osacompile'd AppleScript applet gained a click
  handler. The branded path writes the click target before posting (only when the
  banner HAS a target, so a later display-only banner can't clear an earlier
  clickable one).
- **README + changelog** updated; version stays `0.4.0` (first published desktop
  release; 0.3.4 was the prior npm latest).

## Architecture / Design Decisions

### Why mirror server copy in the CLI instead of round-tripping?
The desktop banner is a **best-effort, non-blocking** local signal that fires the
same instant as the phone push. Asking the server "what string did you render?"
would add latency and a new failure mode to a banner that must never block the
agent's turn. So the CLI reproduces the exact decoration locally. To stop the
CLI/server/Flutter copies from drifting, `notify_copy.test.ts` pins every string
and decoration rule against the known server/Flutter output — a future edit on
one surface that isn't mirrored breaks the test.

### Title/body format (identical on phone + desktop)
`<emoji> <source label> · <project> · Autopilot — <title>` (empty segments
dropped; project suppressed for autopilot/loop kinds). Body:
`<project> · <body>` or `<project> › <chat> · <body>`. Example IDE finish:
`✅ Cursor · openhandapp — Agent finished` / body
`openhandapp · Your coding run finished — tap to review.`

### macOS click-through without new dependencies
macOS does NOT let a plain `osascript` / `display notification` carry a click
action, and an applet's notification, when clicked, simply **re-runs the applet**
(documented behaviour). We exploit exactly that: the branded `GoCode.app` applet
distinguishes the two run modes by the presence of the `GOCODE_NOTIFY_TITLE` env
var — set ⇒ post a banner; empty ⇒ this run came from a CLICK ⇒ read
`~/.gocode/desktop/click-target.tsv` (`"<app>\t<projectPath>"`) and
`open -a <ide> <projectPath>`. This keeps click-through 100% zero-dependency (no
Swift, no signed binary, no extra npm dep) — the whole reason the one-line install
is unchanged.

### "Open the project window, not the chat"
Per the user's call: open the IDE window for the relevant project (the agent's
cwd), NOT a specific past chat — Cursor/Claude don't expose reliable per-chat
deep links. `_ideChatId` is carried in the API as a forward-looking seam for when
they do. Non-IDE sources (ralph/homer/webhook/manual) → no click target →
display-only (never a dead or mis-routed click).

### Bundle versioning
An existing install's `GoCode.app` from 0.4.0-dev (pre-click-handler) would be
silently reused. `MAC_BUNDLE_VERSION` + a `~/.gocode/desktop/.bundle-v<N>` marker
force a one-time recompile when the applet's AppleScript changes.

## Key Files

- `tools/gocode-notify/src/notify_copy.ts` (NEW) — wording mirror + decoration
- `tools/gocode-notify/src/desktop_notify.ts` — applet click handler, click-target
  file, bundle versioning
- `tools/gocode-notify/src/on_stop.ts` — `clickTarget`/`ideAppNameFor`, rewired
  `fireDesktop` callsites
- `tools/gocode-notify/test/notify_copy.test.ts` (NEW) — cross-check wording tests
- `tools/gocode-notify/test/desktop_notify.test.ts` — click-through tests

## Testing / Verification

- `tsc` clean; `npm test` → **489 tests pass** (+25 from the prior 464).
- Real E2E on the Mac: branded banner `✅ Cursor · OpenHandApp — Agent finished`
  fired (icon embedded as `applet.icns`), `click-target.tsv` written, and a
  simulated click (applet re-run with no env) exited 0 and ran
  `open -a Cursor /Users/bigsms/src/Projects/OpenHandApp`.
- Install-from-tarball also fired a real banner (icon resolution works in the
  published dist layout).
- Published `@trygocode/notify@0.4.0`; upgraded the Mac global install 0.3.4 → 0.4.0.

## Sentinel

`pass_with_warnings` (run `h7uo08wy0qyd0ducv63o0ttz`). 3 findings:
- **Shared TSV could open wrong project (medium)** — confirmed + fixed: a later
  display-only banner no longer clears an earlier clickable target. Residual
  single-file limit (two clickable banners to different projects in quick
  succession) is inherent to the zero-dep applet approach and documented.
- **Constant not used in truncation (low)** — false positive (code already uses
  the constant; the literal in the review was a paraphrase shorthand).
- **Unused `_ideChatId` param (info)** — wont_fix; intentional forward-looking seam.

## Dependencies / Side Effects

- **Settings parity:** `desktop.enabled` / `desktop.sound` are mirrored across the
  TS CLI (`settings.ts`), the Python server validator
  (`notify_settings_schema.py`), and the Flutter app (`notify_settings*.dart`). If
  you add a desktop setting, update all three + their tests.
- **Wording parity:** if the server's `_decorated_title`/`_decorated_body`,
  `_DEFAULT_TITLES`/`_DEFAULT_BODIES`, `_STATUS_EMOJI`, or the Flutter
  `sourceLabelFor`/`decorateNotificationTitle` change, update `notify_copy.ts` and
  its cross-check test or the desktop banner will drift from the phone.

