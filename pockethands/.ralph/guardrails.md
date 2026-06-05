# Ralph Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.ralph/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `ralph/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

## Project-specific rules

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — E2E is ALLOWED; only DEFER human-credential steps in UNATTENDED runs

**Revised 2026-05-30 by Joseph.** The original 2026-05-27 version (after the
NAV_OVERHAUL overnight halt) was an absolute ban on emulator/Marionette/ADB.
That was too broad — it blocked legitimate E2E testing. Ralph (and the AI
inside it) is FULLY CAPABLE of booting emulators, running `flutter run`,
driving Marionette, executing ADB taps, and taking screenshots, and is now
EXPLICITLY ALLOWED to do all of that. The ONLY thing that is ever human-only
is entering credentials / pressing "Authorize" on a real OAuth provider page.

#### What Ralph IS allowed to do (always)
- Boot an Android emulator / AVD (`flutter emulators --launch`, `emulator @avd`).
- `flutter run` the app, capture the VM service URI, and `marionette connect`.
- Drive the live app via Marionette: `getScreenDescription`, `tap`, `enterText`,
  `scroll`, `takeScreenshot`, `pressBack`. Execute ADB taps/commands.
- Use Playwright to drive web surfaces (server web client, OAuth authorize pages —
  up to the point of credential entry).
- Take screenshots and write E2E test reports under `docs/test-reports/`.
- `flutter build apk`, unit/widget/golden tests, curl smoke — still valid too.

#### The ONLY human-only step: real OAuth credential entry
- Ralph must NOT type a real GitHub/GitLab username/password and must NOT press
  the provider's "Authorize" button. Everything BEFORE and AFTER that (verifying
  the sign-in screen has both buttons + real logos, navigating to the authorize
  page, verifying the post-redirect result) is Ralph's job.

#### Attended vs unattended (how to handle the OAuth halt)
- **Attended E2E run** (a human is present — e.g. a test-plan PRD with explicit
  HALT points, or the user said "I'm testing with you now"): at the OAuth gate,
  PAUSE and hand control to the human, wait for their "done", then RESUME and
  verify the result. This is normal flow, NOT a halt-with-question. Do the full
  E2E sweep around it.
- **Unattended overnight run** (no human present to clear an OAuth wall): if a task
  genuinely cannot proceed without a real OAuth sign-in, mark THAT step
  `[DEFERRED — needs human OAuth sign-in]`, write the manual checklist to
  `docs/test-reports/<date>-<topic>-joseph-e2e-script.md`, skip-forward to the
  next independent runnable task, and keep going. Do NOT halt the loop. Still do
  every emulator/Marionette/screenshot check that does NOT require the sign-in.

#### How to tell which mode you're in
- If the active PRD is a testing/E2E plan with HALT/handover points (e.g.
  `*_FULL_TEST_PLAN_*.md` / a §0.7-style handover), or it explicitly authorizes the
  agent to launch the emulator (e.g. a §0.2a-style "Bring up the app" section), you
  are in ATTENDED mode — do the full E2E, pausing only at the OAuth handover.
- Otherwise (a normal build PRD running overnight), treat real OAuth sign-in as the
  only deferred step per the unattended rule above.

#### Always
- Only raise `user_blocking` for genuinely human-only NON-test blockers — paste a
  secret, register an OAuth client app, approve a destructive live-server migration.
  NEVER raise it for "I can't run an emulator/Marionette myself" — you CAN, so do it.
- Skip-forward policy stands: if the first unchecked task is blocked ONLY on a real
  OAuth sign-in in an unattended run, skip past it and pick up the next runnable one.

### [2026-06-06 02:40] Pre-existing analyze debt + build_runner SEVERE on unrelated files
- **Trigger:** T-H1 lint + drift-codegen gates.
- **Failure:** Full-repo `flutter analyze` exits 1; `dart run build_runner build` ends `[SEVERE]`.
- **Root cause:** (1) 10 PRE-EXISTING info-level lints in unrelated test files
  (ralph_queue_screen_test deprecated `onReorder` ×4, an `_page` local, a doc-comment
  HTML angle bracket) — identical with your change stashed, so NOT yours. (2) build_runner's
  pinned analyzer (<6.9, per pubspec) can't parse Dart 3.9+ null-aware-element syntax
  (`'key': ?maybeNull`) in autopilot_classifier_api.dart / git_ops_api.dart, so those
  builders error — but the drift builder STILL emits a complete app_database.g.dart.
- **Rule going forward:** Don't revert good work over these. Verify your OWN touched files
  are analyze-clean (`flutter analyze <your dirs>`) and that the full-repo issue count is
  unchanged (stash-and-compare). After a drift schema change, run build_runner, IGNORE the
  SEVERE on those two files, and confirm app_database.g.dart contains your new symbols
  (`grep`) + `flutter test` passes. The 10 info lints are owned by the final DoD task
  ("flutter analyze clean"), not by feature tasks.

### [2026-06-06 03:05] Leaf-only symlink check let writes escape via in-root dir symlink
- **Trigger:** T-H7/DoD #5 confinement fuzz test for the local-edit + Ask path registries.
- **Failure:** Fuzz caught `write_file("outlink/new.dart")` (outlink → /outside) being ACCEPTED:
  the staged key would write outside the repo root when applied to disk.
- **Root cause:** `_confineAbs`/`_confine` only resolved symlinks on the LEAF when it already
  existed; a not-yet-existing leaf under an in-root DIRECTORY symlink skipped the symlink check.
- **Rule going forward:** Path confinement must resolve the deepest EXISTING ANCESTOR through
  symlinks (not just the leaf) and require it within the canonical root. The canonical root is
  always an existing ancestor of a lexically-confined candidate, so the upward walk terminates.

### [2026-06-06 03:18] Widget tests on the offline-cache provider path need a connectivity override
- **Trigger:** DoD analyze-clean + tests-green; projects_offline_cache_widget_test failed pre-existing.
- **Failure:** `MissingPluginException(No implementation found for method listen on channel
  dev.fluttercommunity.plus/connectivity_status)` surfaced via the services layer as an
  UNEXPECTED test exception (the controller's stream `onError` swallows stream errors, but
  channel-activation errors route through FlutterError.reportError → fail the widget test).
- **Rule going forward:** Any widget test that builds a tree watching `connectivityControllerProvider`
  (anything on the offline-cache/SWR project path) must override `connectivitySourceProvider` with a
  fake (see `_OnlineConnectivitySource` in home_greeting_count_test / projects_offline_cache_widget_test).
  Never rely on the real connectivity_plus plugin under flutter_test.
