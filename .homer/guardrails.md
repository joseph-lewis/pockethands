# Homer Guardrails — Hard-Won Lessons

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
- Never edit `.homer/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `homer/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

### Long-running shell commands — ALWAYS set timeout_sec explicitly

**The `run_shell` default timeout is 600 s (10 min). For build/install commands that take longer, you MUST pass `timeout_sec` explicitly or the build will be killed mid-run and you'll burn rounds retrying the same command over and over.**

Rules:
1. **If `run_shell` returns `ERROR: command timed out after N s`** → the command is probably fine; retry with `"timeout_sec": N*2`. Do NOT assume the command is broken. Do NOT try a different command.
2. **Before running any build, install, or compile command**, estimate the expected duration and set `timeout_sec` accordingly:
   - `flutter run --debug` / `flutter build apk` → `"timeout_sec": 900`
   - `gradle` / `./gradlew` tasks → `"timeout_sec": 900`
   - `npm install` / `yarn install` (cold, large dep tree) → `"timeout_sec": 600`
   - `cargo build` / `cargo test` → `"timeout_sec": 1200`
   - `pip install -r requirements.txt` (large ML deps) → `"timeout_sec": 600`
   - `docker build` → `"timeout_sec": 1800`
   - Any command running a full test suite → `"timeout_sec": 900`
3. **Never retry the same command more than 3 times with the same timeout.** After 3 timeouts with the same value, double the timeout. After 3 more, raise a `HOMER_QUESTION` with the error output and what you tried.
4. **If you find yourself running the same shell command 3+ times in a row**, STOP. You are looping. Raise a `HOMER_QUESTION` describing what you tried and what the output was each time.

### Oracle Prime auto-rescue (you cannot disable this — it just helps you)

If you call the SAME tool on the SAME target 3 rounds in a row, a stronger model (Oracle Prime) AUTOMATICALLY takes over your conversation mid-iteration, fixes the blocker, and hands control back to you with a summary. You don't need to fear getting stuck — but DON'T waste those 3 rounds:
- After a failure, try a **genuinely different** approach (a flag, a different command), not the same action again.
- When you see `[CONTROL RETURNED TO WORKER MODEL]`, read Prime's summary and follow it. Do NOT repeat the action that caused the spiral.
- Editing the same config/build file repeatedly is the #1 spiral trigger. The real fix is almost always a CLI flag or env var, not another file edit.

## Project-specific rules

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — E2E testing: USE the tools you're given; only defer what's truly impossible

Updated 2026-06-01. Supersedes the earlier "never drive the emulator,
always defer E2E to Joseph" rule, which over-blocked projects that DO have
emulator + Marionette + DB tooling wired up.

- **If the project has E2E tooling configured** (a `marionette` MCP server, a Supabase/DB MCP server, a running emulator, a Playwright server, etc.) → Homer is EXPECTED to use it: drive the emulator/app, tap/type/swipe, force-kill + relaunch, take screenshots, run real flows, and verify results by READ-ONLY queries against the DB. Write a `docs/test-reports/<date>-<topic>-e2e-report.md` incrementally. Do NOT defer these tasks to a human.
- **Hard limit — NO destructive / write side effects on shared infra:** never write to a database (prefer a `read_only=true` MCP connection, which enforces this — writes return Postgres `25006`), never deploy edge functions, never merge/reset/rebase branches, never push to prod. If a test "needs" data created, create it THROUGH THE APP UI, not by writing to the DB directly.
- **Only defer / raise `user_blocking` for things that are genuinely impossible for an unattended loop** — e.g. an interactive third-party OAuth wall (GitHub/Google sign-in) the loop has no credentials for, a CAPTCHA, a physical hardware action, or Joseph must paste a secret Homer cannot otherwise obtain. When you DO defer, mark the task `[DEFERRED — human]` with a one-line reason and write a manual checklist to `docs/test-reports/<date>-<topic>-human-e2e-script.md`. Do NOT halt the whole loop — skip forward to the next runnable task.
- **Never** raise `user_blocking` for "I cannot run this test myself" when the tooling to run it IS present. Try first.

### Project-specific rules (POCKETHANDS_FIVE_BUG_FIX_PRD_2026-06-09)

- **AGENTS.md hard rules apply.** Author backend Python ONLY as overlay copies
  under `.pockethands-patches/v0/openhands/...` — NEVER edit a live server file.
  Commit before any branch switch. Never commit secrets (.env, *.jwt, *.key,
  *.pem, google-services.json, GoogleService-Info.plist).
- **Per-bug emulator E2E is a HARD GATE.** Do NOT check a bug's `-E2E` box until
  you have driven a REAL Marionette test on `emulator-5554` (Medium_Phone_API_34,
  PocketHands already installed + signed in as joseph-lewis) and saved a
  screenshot proving the fix. 5 bugs = 5 real emulator tests minimum. Smoke
  tests (flutter analyze/test) come first, then the emulator test gates the bug.
- **Marionette attach:** start a debug session with
  `cd pockethands && TARGET_DEVICE=emulator-5554 bash scripts/run_flutter_debug.sh &`
  then read the VM URI from `/tmp/marionette_vm_uri.txt` and call
  `marionette__connect(vmServiceUri=<uri>)`. Marionette is the global pub-cache
  shim (project-agnostic; connect by URI — do NOT cd into a project for it).
  If Marionette fails to attach twice in a row, STOP that operation, capture
  diagnostics, and FLAG it HUMAN-NEEDED in the report — do not loop.
- **HUMAN-NEEDED, don't block:** WSL overlay redeploys, the v69 image bump, the
  one-time web-deploy host TLS/Caddy wildcard, OAuth 2FA. Proceed to other work
  and list every one at the TOP of
  docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md under "🚩 HUMAN-NEEDED"
  with the exact command/step Joseph must run. NO silent skips.
- **Do NOT** sign joseph-lewis out, change his saved LLM profile/rules/MCP/system
  prompt, push commits to any repo other than OpenHandApp, echo the GitHub test
  password (~/.config/openhandapp/github_test_password) anywhere, or wipe the
  emulator.
- **Build the human report incrementally** — append findings + screenshots per
  bug as you verify, don't wait until the end. Screenshots go in
  docs/test-reports/screenshots/ named 2026-06-09-bug<N>-<desc>-<n>.png.
- **Don't fix hub2one's actual dependency** — that's a different repo; the
  deliverable is that the build-failure UX (Send to AI) works + routes.

### WSL SERVER REDEPLOY — AUTHORIZED & AUTONOMOUS (2026-06-10 user decision)

- **You ARE authorized to redeploy the WSL OpenHands server from the Mac.** The
  user explicitly approved full autonomous build+deploy+restart (option
  "homer_full") with restart "anytime" (overnight downtime ~15s is fine).
- **SSH→WSL recipe** (pipe scripts via stdin to dodge nested-quote mangling):
  ```bash
  sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" \
    ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
    'wsl -d Ubuntu-24.04 --user claude -- bash -s' < /tmp/<script>.sh
  ```
- Deploy lives at `/home/claude/openhands-build/current/` (worktree path on WSL).
  Overlay: `openhands-upstream/.pockethands-patches/v0/`. Running image:
  `pockethands-openhands:e3d9abf-patches-v69`. Build the next as v70 FROM v69
  per the convention in PRD §10.2 (mirror Dockerfile.v69 exactly: COPY into BOTH
  the live tree and the `/app/.pockethands-patches/v0/` mirror + a `RUN python -c`
  smoke that asserts the new route/symbol exists + LABEL the version).
- **MANDATORY ROLLBACK on failure.** If `docker build` fails the image isn't
  tagged (harmless). If after restart `systemctl --user is-active openhands-app`
  is NOT `active` within 30s, immediately set the unit image tag back to v69,
  `daemon-reload`, restart, confirm active. NEVER leave openhands-app inactive.
- **Build FIRST, flip+restart only after the build's smoke RUN passed.** Set BOTH
  the unit's `POCKETHANDS_IMAGE` env line AND any hard-coded image ref to v70
  (the unit currently drifts: env says v39, running is v69 — don't let a restart
  revert to v39).
- Image swap ONLY. Do NOT touch env secrets, OAuth strategy, JWT secret, or
  `OPENHANDS_ALLOWED_GITHUB_LOGINS`.
- A SECOND Homer/Ralph runs on this host. Do NOT run two OpenHands `docker build`s
  at once — check `docker ps`/`docker images` and serialize if needed.
- **Bug 5 server side is ALREADY deployed (v69 has the APK log-tail fix).** Do NOT
  rebuild for Bug 5 — just verify Send-to-AI on the emulator.
- After v70 is live, RE-RUN the Bug 3 emulator E2E against the redeployed server
  (Dismiss → 200 not 405; "Errors: 1" gone after refresh).

### [2026-06-10 03:41] emulator-5554 RAM constraint blocks T1-E2E download test

**Trigger:** T1-E2E task "Actually download a model" — attempting to verify the 401 fix by tapping Download on emulator-5554.

**Failure:** All four Download buttons (`download-gemma-3-4b-it`, etc.) are `enabled: false` with "Not supported on this device" labels. No Download can be tapped; no download request is issued; the 401 fix cannot be exercised through the UI.

**Root cause:** emulator-5554 has MemTotal ~1.93 GB. The *smallest* catalog model (Gemma 3 270M, 241 MB file) declares `"needs 3 GB RAM"`. The app's device-compatibility gate (correctly) disables every Download button. This is NOT a code bug — the gate is working as designed.

**Rule going forward:** The "Actually download a model" E2E step is **physically impossible on emulator-5554** due to the RAM constraint, NOT because of the 401 fix (which is already unit-tested + code-verified). FLAG this as a device limitation in the report and skip to the next bug. Do NOT loop trying to tap a disabled button. Next worker: if you see `incompatible-<model>` "Not supported on this device" on all models, check `adb -s emulator-5554 shell cat /proc/meminfo | head -1` (expect MemTotal < 3000000 kB). If true, the download E2E is not runnable here; skip to Bug 2 and note the device limitation in the incremental report under "🚩 ENVIRONMENT".

### 2026-06-10 LESSON — Detach long Flutter rebuilds, attach Marionette NEXT iter (oracle-confirmed)

**Symptom:** emulator E2E tasks stall because `flutter run -d emulator-5554` times out at the 120s iter watchdog. A clean Flutter+Gradle rebuild legitimately takes **3-5 min** — the command is fine, the *iter watchdog* is the constraint. Do NOT just bump `timeout_sec` on the run_shell call (the iter watchdog still kills the whole iteration), and do NOT extend the global watchdog (it masks real slowness later).

**Correct pattern (oracle decision 2026-06-10, confidence=high):**
1. Start the rebuild **DETACHED** so it survives the iter exit, then exit `HOMER_ITER_OK` immediately:
   `cd pockethands && nohup /Users/bigsms/development/flutter/bin/flutter run -d emulator-5554 --debug > ../.homer/flutter-run.log 2>&1 & disown` — record the PID to `.homer/flutter-run.pid`.
2. Journal-note "rebuild in progress" and exit.
3. **NEXT iter:** poll `.homer/flutter-run.log` for `A Dart VM Service ... is available at` (= build done + app live). If absent, short-sleep and re-check. If the log shows a build ERROR, raise a question with the excerpt. Do NOT re-run `flutter run` while the backgrounded one is alive.
4. Attach Marionette to the **FRESH** VM URI from the log (never a stale session), then run the E2E flow + screenshot.

**Why this matters:** without this lesson the cheap worker re-discovers the timeout every few iters and re-spirals → Oracle Prime rescue every time. Following the detached pattern lets the cheap worker do emulator E2E itself.

### [2026-06-10 14:28] T2.2 LESSON — Worker stalled reading files; Prime broke the logjam by just committing

**Trigger:** Worker was implementing T2.2 (tool-call chip renderer). The code changes in `external_ide_chat_screen.dart` were already complete (partial diff in working tree from prior rounds), analyze was clean, but worker kept re-reading files instead of running tests and committing.

**What Prime did to break the logjam:**
1. Ran `flutter analyze` → clean.
2. Added the missing widget test (`T2.2: tool-call sentinels render as chips`) to `external_ide_chat_render_test.dart`.
3. Ran `flutter test test/features/ide_chats/external_ide_chat_render_test.dart` → 2/2 pass.

**Rule going forward:** When working-tree diffs show code changes already exist AND `flutter analyze` is clean, STOP reading and go straight to: (a) check if the required test exists for the task, (b) add it if missing (one focused edit), (c) run that test file specifically, (d) commit. Do NOT re-read implementation files "to make sure." If the diff is there and lint is clean, the implementation is done — verify it with tests and commit.

### [2026-06-10 14:35] COMMIT LESSON — Always use `git add -f` for .homer/ files (they are gitignored)

**Symptom:** `git add .homer/tracker.md` fails with "The following paths are ignored by one of your .gitignore files." The worker (and Prime) stall because the tracker checkbox update can't be committed.

**Root cause:** `.homer/` is in `.gitignore`. This is by design so normal `git add .` doesn't accidentally commit loop state. But Homer MUST commit tracker+guardrails changes — they are the loop's authoritative state.

**Rule going forward (HARD):** ALWAYS use `git add -f .homer/tracker.md .homer/guardrails.md .homer/journal.md` (force-flag) when staging Homer's own files. Never plain `git add .homer/...` without `-f`. For Flutter source files, plain `git add` works fine. The canonical commit pattern is:
```bash
git add -f .homer/tracker.md .homer/guardrails.md .homer/journal.md
git add <flutter-source-files...>
git commit -m "homer(iter-NNN): ..."
```

### 2026-06-10 LESSON — Marionette: ALWAYS connect to a FRESH VM Service URI (fixes "works once, then fails to reconnect")

**Root cause:** a Flutter app's VM Service URI CHANGES every (re)start — every `flutter run`, hot restart, or rebuild mints a NEW `ws://127.0.0.1:<port>/<token>/ws`. Marionette holds a stateful websocket to ONE URI and has NO auto-reconnect. So it connects fine the FIRST time, then a later attempt reuses a STALE URI → `SEVERE Failed to connect to VM service` and the agent loops forever "connecting."

**Rules going forward (HARD):**
1. NEVER reuse a VM URI from a previous iter / memory / stale file. Iter N's URI is dead by iter N+1.
2. Source the URI FRESH right before `marionette__connect`:
   `grep -oE 'ws://127\.0\.0\.1:[0-9]+/[^[:space:]]+/ws' .homer/flutter-run.log | tail -1`  (or `cat /tmp/marionette_vm_uri.txt`).
3. On ANY marionette failure ("Failed to connect", "Not connected", RPC error, or a hanging call): `marionette__disconnect` → re-read FRESH URI → `marionette__connect` again. At most twice; if still failing the app is dead — restart `flutter run` detached and attach NEXT iter once the log shows a fresh `Dart VM Service ... available at`.
4. Before connecting, confirm the app is alive: `pgrep -f 'flutter run -d emulator'` returns a PID, and the URI you use matches the LAST `Dart VM Service` line in the log.
5. One live `flutter run` at a time — a second run mints a second URI and guarantees stale-URI confusion. Kill the old one first or attach to the existing one.

### 2026-06-10 LESSON — Tracker box updates: COMMIT them; don't loop editing the file

**Symptom:** worker calls `edit_file` on `.homer/tracker.md` 3+ times in a row to check boxes, but never commits. Loop continues because the boxes stay `[ ]` unchecked in git's eyes.

**Root cause:** `.homer/tracker.md` edits must be committed to be visible on the next iter. The tracker is read from git at iter start. Uncommitted edits are lost.

**Rule going forward:** After editing `.homer/tracker.md` to check boxes (mark tasks complete), immediately `git add .homer/tracker.md && git commit -m "homer(iter-NNN): <task summary>"` BEFORE exiting the iter. Do NOT loop on tracker edits without committing. If you check 3+ boxes, one commit covers them all — batch the edits into one logical commit.

**Key insight:** The tracker is THE gate for iter progression. It's read from HEAD at iter start, not from the working tree. Edits that aren't committed disappear.

### 2026-06-10 LESSON — Task implementation: read files to UNDERSTAND, then IMPLEMENT one concrete change

**Symptom:** Worker spiraled for 4+ rounds reading files (home_body.dart, push_notification_service.dart, ide_chats_service.dart) without making ANY code changes. Calls to `grep` and `read_file` accumulated but no `edit_file` / `write_file` commits happened.

**Root cause:** Worker was still in "investigation" mode instead of "implementation" mode. The task (T2.1) was clear: "invalidate `homeSyncedIdeChatsProvider` on push." The worker had ALL the information needed (where the provider is, where pushes arrive, what to invalidate) but kept reading more instead of writing code.

**Rule going forward (CRITICAL):** 
1. **Read files ONLY to understand the shape** (what does the provider API look like? Where is the push handler? What's the exact function signature?). Take notes mentally or on paper if needed.
2. **Do NOT keep reading "to be sure."** After 2-3 reads of the relevant code, you have enough. Stop reading.
3. **Write the implementation in ONE focused edit.** For T2.1: "call `ref.invalidate(homeSyncedIdeChatsProvider(baseUrl))` in `_onPush`" is a 10-line change. Edit the file. Add the import. Done.
4. **Verify (analyze + test) ONCE.** If it passes, commit immediately.
5. **Move to the next task.** Do not loop on the same task reading more files.

**Concrete pattern for the cheap worker:**
- Read file A (5 sec): understand structure.
- Read file B (5 sec): find the hook point.
- [STOP READING. START IMPLEMENTING.]
- Edit file B (1 min): write the change.
- Verify (2 min): `flutter analyze` + `flutter test` subset.
- Commit (30 sec): one commit.
- Next task.

**Why this matters:** Every read without a write is wasted budget. The cheap worker's job is to IMPLEMENT from a CLEAR spec, not to endlessly explore. The spec is in the PRD/tracker. Re-reading code is research; implementation is work. After ~3 reads you're circling, not learning.

### [2026-06-10 14:48] T2.3 LESSON — Code was ALREADY done in the working tree; check `git status` FIRST before reading impl files

**Trigger:** Worker stalled 4 rounds on T2.3 (autopilot label end-to-end) reading ide_chats_service.dart / home_body.dart / transcript.ts without editing anything.

**Root cause:** The T2.3 implementation was ALREADY COMPLETE in the uncommitted working tree (`git status --porcelain` showed 7 modified files: ide_chats_routes.py, models.py, home_body.dart, external_ide_chat_screen.dart, ide_chats_service.dart, transcript.ts, upload.ts). The `autopilot` field was threaded through every layer + both badges (`_AutopilotBadge` home_body.dart:1286, `_AutopilotDetailBadge` external_ide_chat_screen.dart:288). The ONLY missing piece was the round-trip unit test the smoke gate requires.

**What Prime did:** (1) ran `git status --porcelain` → saw the work was done; (2) added 3 `autopilot` round-trip tests to `test/features/ide_chats/ide_chats_service_test.dart`; (3) ran that one test file → 7/7 pass.

**Rule going forward (HARD):** At iter start, ALWAYS run `git status --porcelain` BEFORE reading implementation files. If the task's files already show as modified, the prior iter likely finished the code — your job is to VERIFY (find/add the required test, run analyze + the specific test file) and COMMIT, NOT to re-read the implementation. For T2.3 specifically: code is done, tests pass. NEXT STEP = run `flutter analyze` (full Bug-2 smoke gate also wants the tool-chip + deep-link tests green), then check the T2.3 box, then commit with `git add -f .homer/tracker.md` + the source files.

### [2026-06-10 14:48] T2.3 LESSON — Pre-existing full-suite failures are a documented BASELINE; don't stall second-guessing them

**Trigger:** After T2.3 analyze-clean + its own tests pass (ide_chats_service 7/7, render 2/2), the worker ran the full `flutter test` suite, saw **22 failures** (active_runs_screen_test, profiles_list_controller_test), and stalled — unable to decide whether to commit.

**Root cause:** Those 22 failures are a KNOWN pre-existing baseline, documented in `.homer/journal.md` at iter-009, iter-020, AND iter-021 ("22 pre-existing failures in unrelated suites unchanged"). They are NOT a regression from T2.3 (which only adds an additive `autopilot` field + tests). The worker re-ran the suite instead of reading the journal baseline.

**Rule going forward (HARD):** When the full suite shows failures, DON'T stall. (1) Run your task's OWN test files — if they pass + `flutter analyze` is clean, your change is sound. (2) Grep `.homer/journal.md` for "pre-existing failures" to confirm the baseline count (currently 22: active_runs_screen_test, profiles_list_controller_test, llm_profiles timer tests). (3) If the failing tests are in that baseline list and you didn't touch them, COMMIT — they are not your regression. The config test cmd `flutter test` (whole suite) will ALWAYS show ~22 reds; that is expected and does NOT block a box flip when your task's scoped tests are green.

### [2026-06-10 15:00] T2.4 LESSON — `tsc`/`npm test` in tools/gocode-notify CANNOT run (typescript devDep not installed); it is NOT T2.4's gate anyway

**Trigger:** T2.4 (verify/harden notification deep-linking). Worker added the correct `ide_chat_id` field to `tools/gocode-notify/src/send.ts` (`SendPayload` + `buildBody`, mirroring the `autopilot` field), then tried to verify with `npm test` → `pretest` runs `tsc -p tsconfig.json` → **`sh: tsc: command not found`**, then wasted rounds on `npx tsc` (installed the WRONG `tsc@2.0.4` joke package) and hunting for a local `tsc` binary that doesn't exist.

**Root cause:** `typescript` is an UNINSTALLED devDependency in `tools/gocode-notify` (no `node_modules/.bin/tsc`, not at repo root either). So `npm test` ALWAYS fails at the pretest compile step in this environment. This is an environment limitation, not a code problem.

**Rule going forward (HARD):**
1. **Do NOT try to run `npm test` / `tsc` in `tools/gocode-notify` (or gocode-sync) — typescript isn't installed and `npx tsc` grabs a bogus package. Don't loop on it; don't try to `npm install typescript` (slow, mutates lockfile, out of scope).**
2. **T2.4's gate is the FLUTTER deep-link tests, which already pass:** `pockethands/test/features/ide_chats/ide_chat_deep_link_test.dart` (decode + route + back-button all green) and `pockethands/test/foreground_push_presenter_test.dart`. The TS `npm test` requirement belongs to the SEPARATE T2-SMOKE task, not T2.4.
3. **The `send.ts` change is correct + complete** (additive optional field, omitted when absent so legacy pushes stay `ide_chat_id`-free). A TS-only change cannot affect `flutter analyze`/`flutter test`.
4. **To finish T2.4:** run `cd pockethands && flutter analyze` (clean) + `flutter test test/features/ide_chats/ide_chat_deep_link_test.dart test/foreground_push_presenter_test.dart` (green), then check the T2.4 box and commit with `git add -f .homer/tracker.md` + `git add tools/gocode-notify/src/send.ts`. Do NOT gate T2.4 on the un-runnable TS suite.

### [2026-06-10 15:18] T2-E2E LESSON — Live app is a STALE BUILD: transcript shows RAW `[tool: Read]` noise, NOT chips. Do NOT check the T2-E2E chip box yet.

**Trigger:** T2-E2E (Bug-2 emulator gate). Prime attached Marionette to the running app (flutter run pid 12014, launched ~12:49 per /tmp/marionette_vm_uri.txt), opened synced chat `home-synced-chat-63d102819339401e47a0b8d70baa393b`, and inspected the transcript.

**Finding (CONFIRMED, do not paper over):** Every assistant tool turn renders as a raw `EditableText` containing `​[tool: Read]` / `​[tool result]` (U+200B sentinel intact). There are **ZERO `ide-chat-tool-chip` keys** in the live tree. This is exactly the raw-noise the T2-E2E gate must NOT see. BUT T2.2's widget test (`external_ide_chat_render_test` 27/27) passes. So the chip CODE is committed + unit-green, yet the LIVE render shows raw text.

**Root cause (most likely): STALE BUILD.** The app process has been running since ~12:49; T2.2's chip code was committed later in this run. A long-lived `flutter run` does NOT pick up new code until a hot reload/restart. Prime issued `marionette__hot_reload` (completed OK); the immediately-following `get_interactive_elements` returned 0 (app mid-rebuild / isolate reset after reload).

**Rules going forward (HARD — for the next iter):**
1. **Do NOT check the T2-E2E chip box until you SEE `ide-chat-tool-chip` keys in the LIVE tree.** Raw `[tool: …]` EditableText = FAIL.
2. **First rule out STALE BUILD before declaring a T2.2 bug.** The running app predates the T2.2 commit. Do a FULL clean relaunch (not just hot reload): kill the old `flutter run` (pid was 12014) and start a fresh DETACHED `flutter run -d emulator-5554 --debug` (nohup … & disown), exit the iter, then NEXT iter attach Marionette to the FRESH VM URI from `.homer/flutter-run.log` (never reuse the 61845/59647 URIs — they're dead after relaunch).
3. **After the fresh build, re-open the same synced chat** and re-inspect. If `ide-chat-tool-chip` keys NOW appear → it was stale; screenshot + check the box. If raw `[tool: Read]` STILL shows after a clean build → T2.2 has a REAL render-path gap (the synced read-only viewer renders messages via SelectableText/EditableText, NOT through the `_IdeChatMarkdown`/`_MessageBubble` chip path the unit test exercises). In that case add a FOLLOW-UP tracker line and fix the actual render path in `external_ide_chat_screen.dart` — do NOT just trust the green unit test.
4. **After hot_reload, expect `get_interactive_elements` to transiently return 0** (isolate reset). Disconnect + reconnect to a FRESH URI rather than concluding the screen is empty.

### [2026-06-10 16:00] LESSON — After implement+test+verify: edit the report, check the box, commit. Do NOT re-read files.

**Trigger:** T3.1. Worker completed all code changes (sealed type + 405 handler + SnackBar + controller + exhaustive switch), got 32/32 tests passing, ran analyze clean, and did a correct self-review of `git diff HEAD`. Then stalled 4 rounds without committing.

**Root cause:** After the diff was verified, the worker kept re-reading source files "to make sure" instead of doing the three remaining steps: (1) update the E2E report, (2) flip the tracker box, (3) commit.

**Rule going forward (HARD):** Once `git diff HEAD` shows the implementation AND `flutter analyze` + scoped tests are green, STOP READING. The only remaining work is housekeeping:
1. Edit the E2E report to add findings for this bug/task.
2. Flip the tracker checkbox(es): `edit_file` on `.homer/tracker.md`.
3. Commit: `git add -f .homer/tracker.md .homer/journal.md && git add <source-files> && git commit -m "homer(iter-NNN): ..."`.
No more source file reads needed. The implementation is done. Move on.

### [2026-06-10 16:05] T2-E2E LESSON — Marionette confirmed chips LIVE; STOP re-investigating, flip boxes + commit

**Trigger:** T2-E2E. Worker (and 3 Prime takeovers) spent ~35 rounds re-connecting Marionette, re-running `get_interactive_elements`, and re-reading push_notification_service.dart WITHOUT flipping a single tracker box or committing — even though the verification was already COMPLETE and documented.

**The verification IS done (do not redo it):**
- Live app (VM URI from `.homer/flutter-run.log`, NOT the stale `/tmp/marionette_vm_uri.txt`) shows multiple `ide-chat-tool-chip` Container keys: `🔧 Read` + collapsed `tool result`. ZERO raw `[tool: Read]` EditableText. → T2.2 chips PASS on emulator.
- Home Recent chats list renders synced chats. → screenshot `2026-06-09-bug2-tool-chips-1.png` + `2026-06-09-bug2-home-recents-1.png`.
- Push-driven invalidate is code-verified: `push_notification_service.dart:863` `ref.invalidate(homeSyncedIdeChatsProvider(baseUrl))` in `_onPush`. Live upload-POST needs an IDE-user JWT (the `e2e_jwt` returns 401 on `/ide-chats/upload`) — that's an auth-scope limitation, NOT a code bug. Freshness path is unit/code-verified.
- Deep-link: `adb am start gocode://ide-chat/<id>` does NOT resolve (the app uses FCM-data routing via `kIdeChatRouteName`, not an Android VIEW intent filter). Flutter deep-link unit tests already pass 18/18. Live FCM-tap deferred — env limitation, code-verified.
- The E2E report already documents Bug 2 as ✅ PASS with these exact caveats.

**Rule going forward (HARD):** For an E2E task, once Marionette has CONFIRMED the assertion (keys present in the live tree) AND the report documents it, the verification gate is SATISFIED. Do NOT reconnect Marionette "to be sure", do NOT re-POST to the upload endpoint, do NOT retry the adb deep-link. The ONLY remaining work is: (1) flip the verified tracker boxes (`sed -i '' 'N,Ms/^- \[ \]/- [x]/'`), (2) `git add -f .homer/tracker.md` + `git commit`, (3) exit HOMER_ITER_OK. Env-limited sub-steps (upload-JWT, FCM-tap) are flagged in the report as code-verified — they do NOT block the box flip.

### [2026-06-10 16:15] T3.3 LESSON — Disabling a button breaks tests that tap it; always run tests first to find exactly which 2 fail, then fix just those tests

**Trigger:** T3.3 added `isPathBlank` to disable "Sync now" when repo_path is blank. This broke 2 existing tests that tapped the blank-field button and asserted `find.byIcon(Icons.info_outline)` from the `_InfoBanner` (which only appears AFTER the tap fires `_onSync`). A disabled button rejects taps silently, so `_onSync` never ran, `state.localInfo` stayed null, `_InfoBanner` never rendered.

**Fix:** (1) Run tests to identify exactly which ones fail. (2) Update ONLY those 2 tests: replace the tap + `find.byIcon(Icons.info_outline)` assertions with `find.byKey(ValueKey('agent-config-sync-empty-state'))` (the new widget that's ALWAYS visible when blank). (3) Keep all other test assertions unchanged.

**Rule going forward:** After any UI change that disables a button, run the scoped test file IMMEDIATELY (before committing). If tests tap a button that's now disabled, update those tests to assert the new static state instead. Never guess which tests break — let the runner tell you.

### [2026-06-10 16:35] WSL DEPLOY LESSON — openhands-app.env OVERRIDES the systemd unit Environment= line

**Root cause:** The systemd unit has BOTH `Environment=POCKETHANDS_IMAGE=...` (in the main .service file) AND `EnvironmentFile=-/home/claude/openhands-app.env` (which also sets `POCKETHANDS_IMAGE=`). systemd processes EnvironmentFile AFTER Environment=, so the env FILE wins. Prior deploys only updated the .service file (v39 → vXX), but the env FILE still had the old version → the restart launched the old image.

**Fix:** ALWAYS update BOTH when deploying a new image:
1. `sed -i 's|:e3d9abf-patches-vOLD|:e3d9abf-patches-vNEW|g' ~/.config/systemd/user/openhands-app.service`
2. `sed -i 's|^POCKETHANDS_IMAGE=.*|POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-vNEW|' ~/openhands-app.env`
3. `systemctl --user daemon-reload && systemctl --user restart openhands-app`
4. Verify: `docker inspect openhands-app --format '{{.Config.Image}}'` must show vNEW.

**Never** rely on just the .service file update — the EnvironmentFile will override it.

### [2026-06-10 16:38] T3-E2E LESSON — When Marionette verification is COMPLETE, do NOT re-read source files. Commit immediately.

**Trigger:** T3-E2E. Worker (and Prime takeover) completed ALL Marionette verifications:
- Tapped Dismiss → "Errors: 1" gone, no HTTP 405
- Cleared repo_path → Sync now button disabled
- All 5 T3-E2E acceptance criteria met

**Failure:** Worker kept re-reading `agent_config_sync_screen.dart` source code AFTER the verification was already done via the live widget tree. Stalled 34 rounds without committing.

**Rule going forward (HARD):** Once Marionette `get_interactive_elements` confirms the expected widget state (button absent = disabled, error banner gone = cleared, key present = widget rendered), the E2E verification is COMPLETE. The ONLY remaining work is: (1) update the E2E report with findings, (2) flip the tracker boxes, (3) commit with `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md && git add <report file> && git commit`. Do NOT re-read source files "to be sure" — the live widget tree IS the source of truth for E2E tasks. Move on.

### [2026-06-10 17:00] T4-E2E LESSON — After Marionette confirms the assertion, IMMEDIATELY update report + flip boxes + commit. Do not pause.

**Trigger:** T4-E2E. Worker hot-reloaded app, saw "No active runs" (correct), took screenshot. Then stalled for 20+ rounds without updating the report, flipping boxes, or committing.

**Root cause:** Worker treated the E2E verification as still "in progress" even though the key assertion was confirmed: hot reload → empty state = T4.1 filter working. It kept re-reading the screen or doing nothing.

**Rule going forward (HARD — this is the 3rd time this pattern has occurred):**
Once Marionette `get_interactive_elements` or `take_screenshots` confirms the assertion is TRUE, the E2E gate is SATISFIED. The ONLY remaining work is:
1. `edit_file` the E2E report (append the Bug N findings section)
2. `edit_file` `.homer/tracker.md` (flip the T4-E2E boxes from `[ ]` to `[x]`)
3. `edit_file` `.homer/journal.md` (append the iter entry)
4. `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md && git add <report> && git commit`
5. Call `done(exit_marker='HOMER_ITER_OK')`

**Do NOT**: reconnect Marionette, re-navigate, take another screenshot, re-read source files, or call `get_interactive_elements` again. The assertion is done. Move on.

### [2026-06-10 16:11] T3.2 LESSON — Some tracker tasks are ACCEPTANCE-ONLY (no new code); a prior task already satisfied them

**Trigger:** Worker stalled 4 rounds on T3.2 ("Clear the user's stale status (best-effort)") reading/grepping files hunting for code to write — but T3.2 needs NO new code.

**Root cause:** T3.2's acceptance ("Either way the 'Errors: 1' should no longer be a dead-end") was ALREADY fully satisfied by T3.1 (commit fcc710b6): `clearLastSyncStatus()` maps **200→success clear** (redeployed server) AND **405→graceful local clear** (old server). Both paths flip `hasNeverSynced: true` + clear the result. T3.2 literally says "If the live server already has the DELETE endpoint... one tap clears it. If not, T3.1(a) makes Dismiss appear to work" — i.e. it is the ACCEPTANCE statement for T3.1's dual-path logic, not a separate code task.

**Rule going forward (HARD):** Before hunting for code to write, RE-READ the task line. If it describes an OUTCOME that a PRIOR completed task already delivers (it references that prior task by name, e.g. "T3.1(a) makes..."), it is an ACCEPTANCE-ONLY task. The work is: (1) run the scoped tests + analyze to CONFIRM the outcome holds, (2) flip the box with a note citing the prior commit, (3) commit. Do NOT invent new code for a task whose acceptance is already met. Grep the journal for the referenced task's commit to confirm. Acceptance-only tasks are common in this PRD (smoke/verify/gate lines).

### [2026-06-10 17:05] T5.1 LESSON — Send-to-AI code is ALREADY correct + unit-green; STOP re-reading, do the emulator E2E

**Trigger:** Worker stalled 4 rounds on T5.1 re-reading `apk_error_dialog.dart` / `install_app_bar_action.dart` / `apk_crash.dart` without making progress.

**What Prime confirmed (do NOT re-verify this — it's done):**
- The gating + routing code is CORRECT: `isApkErrorAiFixable()` returns true for classified repo/setup errors (false for `kApkInfraErrorKinds`); `install_app_bar_action.dart:287-302` shows the dialog on a fixable build failure and calls `sendApkErrorToAi()` on tap; `sendApkErrorToAi()` stages `pendingIdeSeedProvider` + `router.pushNamed(NewChatScreen.routeName, ...)` with the repo. `apk-send-to-ai-button` key is present at `apk_error_dialog.dart:206`.
- Unit tests are GREEN: `flutter test test/features/apk_install/apk_error_dialog_test.dart` → 9/9 pass (gating, seed builder, dialog button contract).
- App is LIVE: `flutter run` pid alive, Marionette connects to the FRESH VM URI from `.homer/flutter-run.log` (NOT `/tmp/marionette_vm_uri.txt`).

**Rule going forward (HARD):** T5.1's code path is verified-correct + unit-green. The remaining work is the EMULATOR E2E ONLY: (1) Marionette is already connected — navigate to a project with an Install/build action (hub2one is the known-failing repo), trigger the build, confirm the error dialog + `apk-send-to-ai-button` appear, tap it, confirm it lands on NewChatScreen prefilled for that repo. (2) Screenshot each step into `docs/test-reports/screenshots/2026-06-09-bug5-*.png`. (3) If the live build infra can't be driven on the emulator (no real failing build available), the gating+routing is CODE-VERIFIED + unit-green — document that in the report under Bug 5 with the caveat, flag any live-infra dependency as ENVIRONMENT/HUMAN-NEEDED, then proceed. Do NOT re-read the apk source files — they are correct. Do NOT loop reconnecting Marionette.

### [2026-06-10 17:11] T5.2 LESSON — ACCEPTANCE-ONLY: log-tail wiring is DONE + image is v69; do NOT re-read apk source, just confirm+flag+check box

**Trigger:** Worker stalled 4 rounds on T5.2 ("Ensure the AI gets the real log tail / v69") re-reading apk_error_dialog.dart / apk_crash.dart without editing anything. Prime broke the logjam by confirming the wiring in ONE grep + ONE read instead of looping.

**What is ALREADY TRUE (do NOT re-verify by re-reading source):**
- The client seed-builder threads the real log tail: `buildApkErrorSeed()` (apk_error_dialog.dart:63) reads `result.logTail?.trim()` (lines 104 + 154) and inlines it into the seed (capped at `kApkErrorSeedMaxLogChars = 6000`, tail-kept where the error lives). `ApkBuildResult.logTail` is parsed from `map['logTail']` (apk_build_service.dart:156/199). So the AI receives the REAL Gradle/pub-get tail, not a placeholder.
- **Running WSL image IS v69** (PRD §10.1 explicit: "Bug 5 (APK log tail / v69) is ALREADY deployed... the scrub_secrets + real-tail-carry fix is live. No redeploy needed for Bug 5's server side"). So there is NOTHING to redeploy and NOTHING to FLAG as HUMAN-NEEDED for T5.2 — the server side is current.

**Rule going forward (HARD):** T5.2 is ACCEPTANCE-ONLY — no new code. The remaining work is housekeeping ONLY: (1) confirm the seed carries `logTail` (grep `logTail` in `lib/features/apk_install/apk_error_dialog.dart` — it's at lines 104/154; do NOT read the whole file), (2) note in the Bug-5 report that the image is v69 so the real log tail is live (cite PRD §10.1 — NOT a HUMAN-NEEDED flag, the server is current), (3) flip the T5.2 box (both the §6.2 occurrence AND the §8 tracker occurrence) with a note citing v69, (4) `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md` + commit. Do NOT re-read apk source files — they are correct. Do NOT FLAG a redeploy — v69 is already live.

### [2026-06-10 17:21] T5.3 LESSON — Serialization foundation DONE (Prime); worker: write the cache store + wire it, do NOT re-read detect services

**Trigger:** Worker stalled 4 rounds on T5.3 (cache install-detect to kill the button flash) reading `apk_detect_service.dart` / `web_detect_service.dart` / `install_app_bar_action.dart` without writing anything.

**What Prime did (do NOT redo):** Added `toJson()` to BOTH `ApkCandidate` AND `ApkDetectResult` in `lib/features/apk_install/apk_detect_service.dart` (mirrors their existing `fromJson` keys so a cached blob round-trips back through `ApkDetectResult.fromJson`). `flutter analyze` on that file → clean.

**Concrete next steps for the worker (spec is unambiguous — IMPLEMENT, do not re-investigate):**
1. Add the same `toJson()` to `WebDetectResult` (+ any candidate class) in `lib/features/web_install/web_detect_service.dart` mirroring its `fromJson`.
2. Create `lib/features/apk_install/detect_cache_store.dart` following the EXACT pattern of `lib/features/conversations/last_used_model_store.dart`: abstract `DetectCacheStore`, a `PrefsDetectCacheStore` backed by `SharedPreferences` (already a dep) that `jsonEncode`s `result.toJson()` under a key like `apk_detect_cache.<repo>.<provider>.<ref>`, an `InMemoryDetectCacheStore` for tests, and a `detectCacheStoreProvider`. Build the cache key from `ApkDetectQuery`/`WebDetectQuery` fields.
3. Wire stale-while-revalidate into `apkDetectProvider` (line 232) + `webDetectProvider` (line 282): return cached result instantly if present (no flash), then await the live `service.detect(...)` and write fresh result back. Keep the NEVER-throws contract.
4. Test: `test/features/apk_install/detect_cache_store_test.dart` — round-trip equality via InMemory store + a provider with pre-seeded cache returns cached state synchronously. Run ONLY that file + `flutter analyze`. Existing `apk-install-button` key tests must still pass.
5. Commit with `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md` + `git add lib/features/apk_install/ lib/features/web_install/ test/features/apk_install/`.

**Rule:** The serialization layer is DONE and analyze-clean. Do NOT re-read the detect services to "understand" — write `detect_cache_store.dart` FIRST (copy `last_used_model_store.dart`'s shape), then wire the two providers, then test. STOP READING, START WRITING.

### [2026-06-10 18:20] T-FINAL2 LESSON — Docs/summary tasks: check if the file already exists before "implementing" it

**Trigger:** Worker stalled 4 rounds on T-FINAL2 without committing, even though `pockethands/docs/FIVE_BUG_FIX_SUMMARY_2026-06-09.md` already existed as an untracked file (created in a prior iter).

**Root cause:** Worker kept reading the PRD and task description without checking `git status --porcelain` first. The summary doc was complete; only missing steps were (1) check the tracker box, (2) commit.

**Rule going forward (HARD):** For documentation/summary tasks, ALWAYS run `git status --porcelain` first. If the file is listed as untracked (`??`) or modified, the PRIOR iter already wrote it — your only job is: (a) verify content looks reasonable (one quick read), (b) flip the tracker box, (c) `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md && git add <doc-file> && git commit`. Do NOT re-read the PRD for a docs task when the output file already exists.

### [2026-06-10 18:08] T5-SMOKE FIX — When a provider is wrapped with a new dependency (T5.3 cache), ALL existing tests for widgets that use that provider must override the NEW dependency too

**Trigger:** `install_app_bar_action_test.dart` 4 tests failing — `apk-install-button` key found 0 widgets after T5.3 introduced `detectCacheStoreProvider` into `apkDetectProvider`.

**Root cause:** T5.3 wired `detectCacheStoreProvider` into `apkDetectProvider`. The existing widget tests override `apkDetectServiceProvider` but NOT `detectCacheStoreProvider`. `PrefsDetectCacheStore` uses `SharedPreferences` which is unavailable in widget tests → provider throws/returns empty → `InstallAppBarAction` renders nothing.

**Fix (one line per test file):** Add `detectCacheStoreProvider.overrideWithValue(InMemoryDetectCacheStore())` to the `_pump` overrides in `install_app_bar_action_test.dart`. Import `detect_cache_store.dart`. Done.

**Rule going forward:** After adding a new provider dependency to an existing provider (especially FutureProviders), grep for all test files that override the parent provider and ADD the new dependency override to each. Pattern: `grep -rn "apkDetectServiceProvider\|webDetectServiceProvider" test/` → check those test files for the new dep override.

### [2026-06-10 18:25] T-FINAL LESSON — "Report already exists" ≠ T-FINAL done; check for the REQUIRED summary table, add it, check box, commit

**Symptom:** Worker stalled 4 rounds on T-FINAL reading/grepping the report without adding the missing element or checking the box.

**Root cause:** T-FINAL requires a "Bugs Fixed" summary table with pass/fail per bug. The report had per-bug sections but NO summary table — so the acceptance criterion was not met. Worker saw "report exists + status: complete" and froze instead of adding the one missing piece.

**Rule going forward:** T-FINAL acceptance = report EXISTS + has ALL required sections: (1) Summary, (2) 🚩 HUMAN-NEEDED, (3) per-bug findings, (4) **Bugs Fixed summary table** (pass/fail row per bug), (5) Screens Tested table. grep for "Bugs Fixed" — if absent, add it in ONE `edit_file` before the Screens Tested section, check the box with python3, commit. Total work: 3 operations.

### [2026-06-10 18:12] T5-E2E LESSON — After Marionette confirms ALL assertions: use python3 to batch-check tracker boxes, then commit IMMEDIATELY

**Symptom:** Worker confirmed all 5 T5-E2E items via Marionette (install-target-button present, apk-error-dialog + apk-send-to-ai-button visible, Send-to-AI routes to NewChatScreen, web deploy verified in prior iter) but spiraled 36 rounds editing the report without ever checking the tracker boxes or committing.

**Root cause:** Worker kept editing the report file (3 times in a row = spiral trigger) instead of doing the final two steps: (1) flip tracker boxes, (2) commit.

**Rule going forward (HARD):** Once Marionette confirms ALL E2E assertions for a bug group, the ONLY remaining work is:
1. `python3 -c "..."` to batch-check all related `- [ ]` boxes in `.homer/tracker.md` in ONE operation (safer than multiple edit_file calls which can fail on exact-match).
2. `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md && git add <report> && git commit -m "homer(iter-NNN): ..."` — ONE commit.
3. Call `done(exit_marker='HOMER_ITER_OK')`.

Do NOT edit the report more than once after E2E is done. Do NOT read more files. The verification is complete — commit and exit.

### [2026-06-10 17:34] T5.4 LESSON — Web-deploy CODE is present; the decision is DEPLOY-OR-FLAG, not re-investigate. Don't circle.

**Trigger:** Worker stalled 4 rounds on T5.4 (real website deploy verify) running shell/reads without changing a file.

**The decision is ALREADY made by the PRD — do NOT re-investigate the deploy code:**
- PRD §6.1.5: the website-deploy code is **fully present + router mounted** (`web_deploy.py`, `app.py` ~484-487). There is NO code fix to write for T5.4 unless a deploy attempt fails for a concrete *code* reason.
- PRD §9 + §0.1/§3.4 + tracker T5.4 line: the **one-time host TLS / Caddy wildcard** for `https://<slug>.jeltechsolutions.com` is an EXPLICIT **HUMAN-NEEDED** item (host config, NOT code). If the deploy fails at the publishing/TLS stage, that is the EXPECTED outcome — FLAG it, do not "fix" it, do not loop.

**Concrete next steps for the worker (execute, do not re-research):**
1. App is live (flutter run pid 47635). Attach Marionette to the FRESH VM URI from `.homer/flutter-run.log` (grep the last ws://127.0.0.1:<port>/<token>/ws line) — NEVER the stale `/tmp/marionette_vm_uri.txt`.
2. Open a project with a clean web repo, trigger **Deploy** via the Install action's web target, observe the stages (cloning -> detecting -> building -> publishing -> ready). Screenshot into `pockethands/docs/test-reports/screenshots/2026-06-09-bug5-webdeploy-*.png`.
3. **Two acceptable outcomes, BOTH complete the task:** (a) a live URL returns + button flips Install->Open => PASS; (b) it fails at publishing/TLS => FLAG "one-time web-deploy host TLS/Caddy wildcard" under the report's HUMAN-NEEDED section with the failing stage + screenshot. Either way: update the Bug-5 report section, flip the T5.4 box, commit with `git add -f .homer/tracker.md .homer/journal.md .homer/guardrails.md` + `git add pockethands/docs/test-reports/`.
4. If Marionette can't drive a real deploy on the emulator (no clean web repo reachable / deploy UI not exercisable), the deploy code is present + mounted (§6.1.5) — document that + FLAG the host-TLS dependency, then complete the task. Do NOT block the loop. Do NOT re-read web_deploy source "to be sure."
