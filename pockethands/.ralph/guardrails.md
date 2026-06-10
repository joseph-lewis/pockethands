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

### [2026-06-06 15:09] The live ExecStart is the systemd DROP-IN, not the run-script
- **Trigger:** wiring new docker `-v` mounts / `-e` env for openhands-app on the WSL box.
- **Failure:** a prior edit added the apk mounts + POCKETHANDS_APK_KEYSTORE to
  `/home/claude/bin/openhands-app-run.sh`, but the live container never got them.
- **Root cause:** the user unit's `ExecStart=` is overridden by the drop-in
  `~/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf` (an inline `docker run`).
  The base-unit `ExecStart=/home/claude/bin/openhands-app-run.sh` is DEAD CODE.
- **Rule going forward:** edit the **drop-in's** inline ExecStart for any mount/env change, then
  `systemctl --user daemon-reload && systemctl --user restart openhands-app`. Verify with
  `docker inspect openhands-app` (mounts) + `docker exec openhands-app env` (vars). Confirm the
  effective command first: `systemctl --user show openhands-app -p ExecStart`.

### [2026-06-06 15:09] Standalone `docker run` from the WSL shell ≠ the app's socket path
- **Trigger:** trying to validate in-container keystore-gen/signing via `docker run -v …` from wslrun.
- **Failure:** mounts/writes behaved inconsistently; `docker pull` failed "error getting credentials".
- **Root cause:** daemon is Docker **Desktop** (own VM); the WSL login shell's docker client has a
  broken credential/context, so its bind-mount behavior is NOT a faithful proxy for how the
  openhands-app container (root, via /var/run/docker.sock) mounts paths. `/tmp/apk` provably works
  in production (real clones land in `/tmp/apk/github_<id>/<build_id>`).
- **Rule going forward:** validate the build-farm's docker-out-of-docker behavior with a REAL
  `POST /api/v1/apk/build` (the socket path), not standalone `docker run` probes from the WSL shell.

### [2026-06-07 05:25] The active POCKETHANDS_IMAGE env line must be a BARE tag (no inline comment)
- **Trigger:** deploying v60; bumped POCKETHANDS_IMAGE in /home/claude/openhands-app.env via sed.
- **Failure:** `systemctl --user restart openhands-app` failed — the sed appended an inline
  comment `... (iter-058 ...)`, so the env value became `tag (iter-058 ...)` with spaces → an
  invalid docker image ref → the `--rm` supervisor's `docker run` rejected it.
- **Root cause:** systemd EnvironmentFile values are LITERAL (no shell parsing) — a trailing
  `# comment` / `(note)` becomes part of the value. The prior history lines that look like they
  carry comments are all `#`-commented-out lines; the single ACTIVE line has no inline comment.
- **Rule going forward:** set the active line to `POCKETHANDS_IMAGE=<bare-tag>` only. Put any note
  on a separate `#`-prefixed line. After restart, verify `docker inspect --format '{{.Config.Image}}'
  openhands-app` equals the bare tag (no spaces) before declaring deploy done.

### [2026-06-11 02:40] Sentinel resolves repoPath to the ORIGIN checkout (on main), not the worktree
- **Trigger:** iter-022 Sentinel gate on a test-only change in the ralph worktree.
- **Failure:** First `sentinel_review` errored `ANALYZER_NO_REPO_ACCESS` — `ensure_project` pinned repoPath to `/Users/bigsms/src/Projects/OpenHandApp` (origin, branch main), where the worktree's new/changed file does not exist on disk.
- **Root cause:** We run in a git WORKTREE on `ralph/*`; the origin working copy is a different branch.
- **Rule going forward:** Always pass `repoPath` = the worktree root (config `project_root` / `loop.worktree_path`) explicitly to `sentinel_review`. The ANALYZER_NO_REPO_ACCESS error is infra, not a code defect — retry with the worktree path before treating it as a gate fail.
