# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T1 — Server: targets manifest endpoint (S1) + unit tests (fixture repos: flutter+shorebird 3-flavour, native android 2-flavour, plain web, mixed).
- [x] T2 — Server: icon endpoint (S2) + unit tests (largest-PNG IHDR rule, launcher-name preference, flavour override beats main, favicon fallback, 404 path).
- [x] T3 — Server: flavour-aware APK build params (S3) + tests.
- [x] T4 — Client: InstallHubScreen skeleton + navigation rewire from the app-bar action + widget tests (sections render from a scripted manifest).
- [x] T5 — Client: row state machine (C2) + widget tests (installable/installing/ installed/update; single-flavour = one row, no dialog; 2+ flavours = N rows).
- [x] T6 — Client: icons with cache + monogram fallback (C3) + widget tests.
- [x] T7 — Client: inline progress + dismiss/background/re-attach on the Hub (C4) + widget tests (reuses BUGA-1/2/3 behaviours — do NOT duplicate them).
- [x] T8 — Client: global in-progress badge + auto-scroll (C4) + widget tests.
- [x] T9 — Android background-continuation verification (C5) — a/b split: code-path widget/unit tests (a) + live-device Marionette leg (b, HUMAN class if budget-bound).
- [x] T10 — E2E on device: real repo with ≥2 flavours installs the CORRECT flavour binary (applicationId assert via `adb shell pm list packages`), web row deploys + opens. (HUMAN class allowed per convention.) — DEFERRED — human: requires live Marionette (runner.mcp.enabled=false this run) + a deployed WSL server (HUMAN redeploy step); manual sign-off checklist at `docs/test-reports/2026-07-10-install-hub-T10-human-e2e-script.md`.
- [x] FOLLOW-UP: T9(b) live-device Marionette leg for C5 Android background-continuation — deferred as HUMAN class/budget-bound per the a/b split convention; verify on physical device `RF8R11D6J9T` that a build/deploy job survives the app being backgrounded/killed and the Hub row + SSE re-attach on return (code path already proven in `test/features/install_hub/install_background_continuation_test.dart`). — DEFERRED — human: requires live Marionette (runner.mcp.enabled=false this run); manual sign-off checklist at `docs/test-reports/2026-07-10-install-hub-T9b-live-device-marionette-script.md`.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
