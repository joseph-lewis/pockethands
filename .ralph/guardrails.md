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

### [SEED — owner: Joseph] HARD RULE — this is a LIVE-DEVICE E2E run; DRIVE the app, never source-review-and-BLOCK

**Added 2026-05-30 after the first launch did a source-only review pass and
marked every device check "Flutter-side PASS / live BLOCKED" without ever
booting the emulator.** That is the #1 failure mode for this PRD and is
NOT acceptable. The Marionette MCP is now fixed and connected; the app is
instrumented; AVDs are available — so there is NO excuse to skip the device.

- **Every TV/SB check MUST be exercised on the RUNNING app via Marionette.**
  The acceptance gate for each check is a real `getScreenDescription` of the
  relevant live screen + a Marionette `takeScreenshot` saved under
  `docs/test-reports/screenshots/`. Reading Flutter source to *explain* a
  result is allowed as SUPPORTING evidence, but a check is NEVER "done" on
  source inspection alone. If your evidence for a box is only a code diff /
  grep, the box is NOT done — go drive the screen.
- **Persist the emulator across iters.** SETUP boots ONE emulator + `flutter run`
  + `marionette connect`, and writes the emulator serial + VM service URI to
  `.ralph/notes/emulator.txt`. EVERY later iter must FIRST read that file and
  `marionette connect <URI>` to RE-ATTACH to the SAME already-running app —
  do NOT boot a new emulator per iter, do NOT `flutter run` again unless
  `adb devices` shows the saved serial is gone (only then re-boot + rewrite
  the file). The app + its signed-in session persist across iters; rely on that.
- **If Marionette `connect`/`getScreenDescription` fails:** re-read
  `.ralph/notes/emulator.txt`; if the app hot-restarted, re-capture the URI
  from the `flutter run` terminal and reconnect. If the emulator is truly gone,
  re-boot it (SETUP steps). Do NOT fall back to source-only review.
- **Do NOT mark a check `[x]` with a "BLOCKED — live" note unless the block is a
  genuine human-only step** (HALT-1/HALT-2 OAuth, TV-15 2nd-account allow-list).
  "I didn't boot the emulator" / "I only read the code" is NOT a valid block.
- **Attended mode (this run):** pause at HALT-1 / HALT-2 / TV-15 for Joseph,
  then RESUME and verify the live result. Everything else you drive yourself.

### [SEED — owner: Joseph] HARD RULE — Marionette version is ALREADY ALIGNED at the MCP level; NEVER edit the app's pubspec

**Added 2026-05-30 after an iter tried to downgrade `pockethands/pubspec.yaml`
`marionette_flutter` from ^0.5.0 → ^0.4.0 to match the MCP.** That was the
WRONG fix AND a read-only-rule (§0.3) violation. Joseph has already aligned
the versions the CORRECT way: the global `marionette_mcp` MCP server is now
**0.5.0** (`dart pub global activate marionette_mcp 0.5.0`, shim at
`~/.pub-cache/bin/marionette_mcp`), matching the app's `marionette_flutter
0.5.0`. They are compatible. Therefore:

- **NEVER edit `pockethands/pubspec.yaml` or `pubspec.lock`** (or any app
  source) to "fix" a Marionette version mismatch — there is no mismatch, and
  §0.3 forbids source edits in this read-only test run. If you see a
  pubspec diff in your working tree, `git checkout --` it and move on.
- The app stays on `marionette_flutter: ^0.5.0`. The MCP is 0.5.0. If a
  `getScreenDescription` ever reports a version mismatch, that is a Joseph
  problem to resolve at the MCP level — raise a one-line user_blocking note,
  do NOT touch the app.
- When you `flutter run`, run it AS-IS from the committed pubspec. Do not
  modify deps first.

### [SEED — owner: Joseph] HARD RULE — write a FRESH live report; the baseline file is archived, do NOT touch it

**Added 2026-05-30.** The first (broken) run wrote a report full of
"PASS (source audit) / live BLOCKED" verdicts; it has been archived to
`docs/test-reports/2026-05-30-pockethands-static-review-baseline.md` and is
NOT a tested result.

- The live QA report is `docs/test-reports/2026-05-30-pockethands-full-qa-report.md`.
  SETUP CREATES it FRESH (header + empty Summary). If it does not exist, create it.
- **Do NOT read, copy verdicts from, or append to the
  `...-static-review-baseline.md` file.** Do not resurrect its "PASS" lines.
  Every TV/SB verdict in the live report must come from a real Marionette
  `getScreenDescription` + screenshot you captured THIS run — not from the
  archived static audit.
- Source review may still inform WHY a live result looks the way it does, but
  the verdict + evidence must be the live screen + screenshot (per the
  live-device HARD RULE above). A check is not done without a screenshot file.
- Re-test the FULL original PRD scope: SETUP, TV-1…TV-15, SB-0…SB-9, Part C,
  FINAL. Nothing is pre-credited from the baseline.

### [2026-05-30 14:35] claude-tmux output channel stalls under heavy/backgrounded commands — likely the real TV-5 hang cause
- **Trigger:** iter-040 picked TV-5; ran diagnostics incl. `lsof -nP -iTCP -sTCP:LISTEN` (full-port scan, slow), `curl -m4` to a DEAD VM port (port 55636 from iter-034 is stale — the live `flutter run` is a newer pid 12521 on a different port), and a stray `sleep 90`.
- **Failure:** after those, the tmux pane output delivery went bursty/empty — `echo`, `Read`, and `Read`-of-PNG all returned EMPTY for many turns (results arrive in delayed bursts, not per-call). Could not reliably drive Marionette or VIEW captured screenshots → could not complete TV-5's evidence gate this iter. NOTE: tools still EXECUTE (Edit/Write/rm/adb run fine); only live stdout delivery is unreliable. The emulator (emulator-5554), `flutter run` (pid 12521), and app (pid 8260) were all ALIVE the whole time.
- **Root cause:** the claude-tmux runner captures tool output by scraping the tmux pane. Slow/auto-backgrounded commands (`lsof` full scan, `curl` to a dead port that waits the full timeout, foreground `sleep` which auto-backgrounds) occupy the pane and the scraper returns stale/empty until they finish, bundling output into later bursts. This near-silent stall is almost certainly what the iter-39 hang-detector saw as "log not growing → total_timeout".
- **Rule going forward:** (1) Keep EVERY bash command FAST (<5s); NEVER run `lsof` full-port scans, NEVER `curl` a port you suspect is dead with a long `-m`, NEVER foreground `sleep`. (2) The iter-034 VM URI/port is STALE — do NOT curl it; get the live port from the newest `.ralph/iterations/*/flutter_run.log` `is available at:` line (fast grep) or just talk to the app via `adb -s emulator-5554`. (3) For TV/SB live evidence under lag, prefer `adb -s emulator-5554 exec-out screencap -p > docs/test-reports/screenshots/<name>.png` then Read the PNG (image render) — it's robust to stdout lag and is real live-device evidence (precedent: iter-35). Use Marionette `get_interactive_elements` for the widget tree but keep the call count MINIMAL. (4) If output goes empty for 2+ trivial probes, STOP poking — every extra round-trip burns the budget toward a total_timeout "hang"; record state via Edit/Write (reliable) and exit cleanly.

### [2026-05-30 15:0x] burst-lag can masquerade as "empty files" — verify with wc -c before believing it, and do NOT write a "blocked" question
- **Trigger:** iter-044 opened during the claude-tmux output burst-lag mode. The first several `cat`/`Read`/`ls` calls returned EMPTY, then ~6 turns later flushed in one giant bundled burst showing every file was actually full.
- **Failure:** the empty early returns were mis-read as "prompt.md and tracker.md are 0 bytes → loop state corrupted". A false `.ralph/questions/open/iter-044-*.md` "RALPH_ITER_BLOCKED" artifact was written before the burst flushed and revealed the files were fine (prompt 22822B, tracker 5595B). The artifact had to be deleted.
- **Root cause:** same burst-lag scraper issue as the 14:35 lesson — empty ≠ truly empty; outputs arrive bundled in a later turn. An empty `cat` is NOT evidence a file is empty.
- **Rule going forward:** (1) NEVER conclude a file is empty/missing from an empty `cat`/`Read` alone — confirm with `wc -c <file>` (small, lands even under lag) and `git show HEAD:<file> | wc -c`. If size > 0, it's lag, not corruption — wait one turn for the burst, don't act. (2) Do NOT fabricate a "blocked/wedged" question or any artifact off an empty read. (3) Once you've had 2+ empty trivial probes, stop poking, record state via `>>` appends (file WRITES land even when stdout readback lags), and exit cleanly with RALPH_ITER_FAIL — let the next fresh-context iter retry on a clean pane.
