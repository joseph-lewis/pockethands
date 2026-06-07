# T-W7 — Multi-target Install + Install→Open in the Flutter app

**Date:** 2026-06-07 (UTC)
**Branch:** ralph/20260607-101816
**Scope:** Flutter app UI. Generalize the APK-only Install action so detect
surfaces BOTH an Android target AND a Web target, add the live web build sheet +
web error→Send-to-AI dialog, and the Install→Open flip that opens
`https://<slug>...` and offers Add-to-Home-Screen. ALL existing APK paths kept
intact.

## What shipped

New feature dir `lib/features/web_install/` — the web sibling of `apk_install/`:

| File | Mirrors | Purpose |
|---|---|---|
| `web_detect_service.dart` | `apk_detect_service.dart` | `GET /api/v1/web/detect` client → `WebDetectResult` (installable/kind/moduleDir/buildCmd/outputDir/hostMode/packageManager/candidates[]/slugSuggestion). NEVER throws — any failure ⇒ `notInstallable` so a broken probe can't surface a false Install button. `webDetectProvider` family. |
| `web_build_service.dart` | `apk_build_service.dart` | `POST /deploy` + `GET /deploy/:id/stream` (SSE) + `/result` client. `WebDeployResult` decodes the server `to_public()` shape (slug/url/timings on ready; stage/reason/logTail/classified on error). Static `parseSse`. `webInstalledUrlProvider` family (per-repo live-URL state → drives Web→Open flip). |
| `web_build_sheet.dart` | `apk_build_sheet.dart` | Live deploy sheet: SSE checklist clone→detect→build→publish→**Live**, with the running timer (operator's "time it" ask). No device download/install step (the site publishes server-side). Returns `WebDeployOutcome` for the self-heal handoff. |
| `web_error_dialog.dart` | `apk_error_dialog.dart` | `isWebErrorAiFixable` gate (infra/operator kinds incl. `needs_container_mode` are NOT sent to AI), `buildWebErrorSeed`, `WebBuildErrorDialog`, `sendWebErrorToAi`. Reuses the EXACT `pendingIdeSeedProvider` → `NewChatScreen` plumbing — zero new server endpoints. |
| `web_opener.dart` | `billing_url_opener.dart` | `WebSiteOpener` typedef-behind-provider (app convention: copy-to-clipboard + SnackBar, `url_launcher` stays non-direct) + `showAddToHomeScreenCoach` (platform-aware iOS Share / Android Chrome menu steps; favicon preview is T-W8). |

Modified `lib/features/apk_install/install_app_bar_action.dart` — generalized to
multi-target. Behavior by available targets:

- **Android only** → the original APK Install/Open path, preserved byte-for-byte
  (incl. monorepo candidate picker + the runtime-crash "fix?" chip).
- **Web only** → `web-install-button` → deploy sheet → flips to `web-open-button`
  (opens the URL + offers Add-to-Home-Screen).
- **Both** → a single `install-target-button` that opens the "Install as…
  [Android] [Web]" picker (`install-target-picker`); once a target is installed
  it shows that target's Open, and the remaining-Install goes straight into the
  one remaining flow (no needless picker).

## Verification

- `flutter analyze lib/features/web_install lib/features/apk_install test/features/web_install test/features/apk_install` → **No issues found!** (clean)
- `flutter test test/features/web_install test/features/apk_install` → **All tests passed (104)**, including the 5 pre-existing APK gate tests (unchanged behavior) + the new tests below.

### New tests

`test/features/web_install/`:
- `web_error_dialog_test.dart` — `isWebErrorAiFixable` (true for repo errors, false for every infra kind incl. `needs_container_mode`, false when unclassified/ok), `buildWebErrorSeed` (carries repo/ref/module/stage/kind/hint/file:line/log, truncates oversized log), and the dialog button contract (Send-to-AI ⇒ true, Close ⇒ false).
- `install_multi_target_test.dart` — nothing rendered when neither target installable; web-only ⇒ Web Install; deployed web ⇒ Open (the Install→Open flip); **both installable ⇒ single Install opens the [Android]/[Web] target picker**; both with web already live ⇒ Open + remaining Install (no picker); web monorepo ⇒ candidate picker.
- `web_build_service_test.dart` — `parseSse` (stage frames → terminal ready, heartbeats passed through, comments ignored) + `WebDeployResult.fromJson` (ready/error/malformed).

The existing `install_app_bar_action_test.dart` was updated to override
`webDetectServiceProvider` (a not-installable fake) so the APK-only tests deterministically hit the single-target Android path.

## Caveats / follow-ups (in-PRD)

- **Open** uses the app's clipboard-copy convention (no direct `url_launcher`),
  consistent with `billing_url_opener.dart`. The provider seam lets a later task
  promote it to a real launch in one place.
- **Web "installed" state** is tracked in-session via `webInstalledUrlProvider`
  (set on a successful deploy). Hydrating it from `GET /api/v1/web/sites` on
  screen load is left to a future task — noted in the provider doc-comment.
- **A2HS coach** ships the in-app affordance + per-platform manual steps; the
  favicon-preview + native Chrome A2HS deep-link are **T-W8**.
- **Live emulator E2E** (real repos, real deploy, Open-in-browser, real A2HS) is
  **T-W10** — this task is the build + headless test layer it depends on.
