---
iter: 215
task: - [ ] **I1b — Web build.** After detect, build runs to completion. **Expected:** build succeeds (artifacts produced). Fix any build bug.
asked_at: 2026-07-09T06:37:00Z
severity: blocking
---
# Question

The prior oracle answer (`Q-20260708T204434Z-iter215-stuck.md`) prescribed verifying I1b with `cd pockethands && flutter build web`, reasoning the configured `build: ":"` no-op meant the loop needed a pinned command. But running that command now shows PocketHands (the Flutter **client** app) has **no web platform configured at all** — `flutter build web` immediately fails with "This project is not configured for the web. To configure this project for the web, run flutter create . --platforms web". That is a different thing entirely from I1b's actual feature: the in-app **"Install (Web)"** deploy pipeline (SSE clone→detect→build→publish of an *external target repo* on the WSL server), which I1a already scoped and partially fixed (`web_build_service.dart` / `web_deploy.py` / `apk_build_flow.py`'s `make_command_runner`). The oracle's prescribed verification command tests the wrong artifact.

## Context

- `pockethands/` root has no `web/` directory (confirmed via `ls`/`find . -maxdepth 1 -type d` — only `android/`, `ios/`, no `web/`, `linux/`, `macos/`, `windows/`).
- Tracker I1a (already checked, iter-212): "Web clone & detect... Install (Web) on a project starts SSE clone→detect... root cause of stuck-at-Cloning-repo bug was `make_command_runner()` in `apk_build_flow.py` (shared by `web_deploy.py`)... Fix: env GIT_TERMINAL_PROMPT=0 + stdin=DEVNULL."
- PRD line 146: "**I1 — Web build & deploy.** 'Install (Web)' on a project: SSE clone→detect→build→publish→live at `https://<slug>`." This is unambiguously about deploying a THIRD-PARTY project the user selects in-app, built server-side on WSL — not compiling the PocketHands client itself.
- Prior iter-215 (this same tracker slot, earlier run) already live-Marionette-tested this exact flow: tapped `install-target-button` on `joseph-lewis/pockethands`, watched the SSE stage hang at "Cloning repo" because the iter-212 fix isn't deployed to the live WSL image yet.

## Options I considered

1. **Reject the oracle's `flutter build web` command as inapplicable; re-verify I1b's true acceptance criteria is the live SSE deploy pipeline (server-side build stage), which is currently blocked by the undeployed iter-212 fix on WSL** — same external blocker as the prior iter-215 run, i.e. this task is genuinely `HOMER_BLOCKED`/deferred pending a human WSL image rebuild+redeploy.
2. Run `flutter create . --platforms web` to add a web platform to PocketHands so `flutter build web` succeeds, then treat that as satisfying I1b. This would be scope-inventing — the PRD never asks the PocketHands client itself to run on web, and adding a whole new platform target is a large, unrequested change with real footprint (new `web/` dir, service worker, index.html, manifest, CORS/plugin implications for `record_darwin`/`flutter_local_notifications`/etc.).
3. Split I1b further into an I1b-code-path unit-test slice (exercising `web_build_service.dart`'s build-stage SSE parsing/state machine in isolation, similar to the I1a-precedent `web_build_service_test.dart` / `web_detect_service_test.dart` coverage already added in iter-203/205) + defer the live "build runs to completion on WSL" leg as an I1b-HUMAN follow-up, per the established F1-H6 a/b-split pattern — this sidesteps the wrong-command issue entirely by not depending on `flutter build web` at all.

## My default guess (if forced)

Option 3 — apply the same oracle-approved a/b split pattern already used for every other live-device/live-server task in this PRD (F1-F8, G1-G4, H1, H3-H6): I1b-code-path (unit test coverage of the build-stage in `web_build_service.dart`) checked now, I1b-HUMAN (live server-side build completing on a redeployed WSL image) deferred, since the true blocker (undeployed iter-212 fix) is identical to what already stopped the prior iter-215 run and is not something a bare worker can force.
