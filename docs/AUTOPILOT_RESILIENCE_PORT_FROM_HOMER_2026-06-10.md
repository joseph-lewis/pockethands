---
tags: [project-doc, pockethands, autopilot, ralph, homer, oracle-prime, resilience, bugfix, infrastructure]
date: 2026-06-10
status: complete
---
# Autopilot Resilience Port from Homer (+ loop-level Prime rescue OH no-op fix)

## ⚠️ READ FIRST — the assumption that wasted time on this task

**WRONG:** "GoCode Autopilot is the `claude-tmux` Ralph runner." This was assumed
early and was wrong; it sent the investigation down a dead end (and an erroneous
edit to a stub file that had to be reverted).

**RIGHT:** Production Autopilot = the **`openhands-conversation`** runner
(`ralph_runner_openhands.sh`), running on the WSL server, per-user JWT-isolated in
docker, driven by the user's **BYO LLM profiles** (Worker / Oracle / Prime + per-role
cascades). The user can close the app; the loop keeps running server-side.
`claude-tmux` is Mac-only operator/dev. Any `claude-tmux` configs on WSL are stale
archives.

**How to VERIFY which runner is live (don't assume — check):**
1. `ralph_supervisor.py` → `effective_kind = runner_kind or 'openhands-conversation'`
   (server/phone-launched loops default to OH; only OH requires the user JWT).
2. On WSL, the production runner files are `ralph_runner_openhands.sh` +
   `ralph_runner_claude.sh` — there is **no** `homer_runner.py` / `ralph_runner.py`
   python runner on the Ralph side.
3. The active loop's `.ralph/config.json → runner.kind`. Ignore configs under
   `.ralph.flutter-done` / `.ralph-*stale-cleanup*` (archived).

## Summary

A debugging session on the **Homer** loop (a Flutter-emulator task that "ran" but
silently stalled) produced four resilience fixes. This work evaluated which of
those apply to **GoCode/PocketHands Autopilot** — which runs the same
oracle/prime/worker architecture — and ported the applicable ones. In the process
we found and fixed a **real latent bug**: the loop-level Oracle-Prime *rescue* was
a **silent no-op on the production Autopilot path** (the `openhands-conversation`
runner), so a cheap worker stuck on the same task would never actually get rescued
by the strong Prime model at the loop level.

## Architecture context (why the triage was subtle)

GoCode Autopilot is **not** the Mac `claude-tmux` Ralph loop. In production it runs
the **`openhands-conversation`** runner (`ralph_runner_openhands.sh`), per-user
JWT-isolated in a docker sandbox, with the user's **own** BYO LLM profiles selected
as Worker / Oracle / Prime plus per-role cascade fallbacks. The user can close the
app and the loop keeps running server-side.

- The unified `_loop_inner.sh` is **shared** (ralph + homer + autopilot), prefix
  auto-detected. It owns **loop-level** Prime rescue (run a whole iter under Prime
  when the same task fails N iters).
- `homer_runner.py` (the python runner with the in-process spiral/progress-stall
  detector) **does not exist** in Autopilot. The equivalent in-process loop is
  `oh_poll_loop` inside `ralph_runner_openhands.sh`, which polls the OpenHands
  conversation event stream and already drives in-iter spiral→Prime takeover and a
  worker cascade.

So the four Homer fixes mapped as:

| Homer fix | Autopilot status | Action |
|---|---|---|
| In-iter same-action spiral → Prime | Already present (`oh_spiral_feed`) | none |
| Semantic progress-stall (busy, no progress) | Missing | **Ported** into `oh_poll_loop` |
| MCP-calls-count-as-progress | Partial/absent | **Ported** (broad `OH_PROGRESS_JQ`) |
| Auto-apply oracle guardrail lessons | **Already in production** (T15 `RALPH_ORACLE_GUARDRAIL_LESSON` in `ralph_answer_question.sh`) | none (reverted an erroneous edit to an old global stub) |
| Marionette fresh-URI guardrail | Missing | **Ported** to the guardrails template |
| (NEW) loop-level Prime rescue on OH path | **Broken — silent no-op** | **Fixed** |

## The bug: loop-level Prime rescue never reached the OH runner

`_loop_inner.sh` decides when the same task has failed/hung enough iterations to
warrant a **loop-level** Prime rescue (it sets `PRIME_ITER_REASON` and
`prime_iter_active=1`). For the **python** runner it then swaps `model_arg=$PRIME_MODEL`
and passes `--prime-*` flags. But the **`openhands-conversation`** dispatch
launched `ralph_runner_openhands.sh` with *no rescue signal at all*:

- The OH runner switches the running conversation to a saved profile **by NAME**
  (`switch_profile`), not by model string — it reads the rescue profile from the
  `OH_RESCUE_PROFILE` env var (the runner side, "T6b", was already implemented).
- `_loop_inner.sh` **never exported `OH_RESCUE_PROFILE`** and never read
  `oracle_prime.profile_name`. So on every production rescue iter, the OH runner
  just ran the **normal cheap worker again** — the loop-level rescue was a no-op.
  (In-iter takeover still worked; only the loop-level rescue was dead.)

### Fix

In `_loop_inner.sh`:
1. Resolve `PRIME_PROFILE_NAME` from `oracle_prime.profile_name` →
   `oracle.profile_name` → `runner.openhands.oracle_profile_name` (null-safe).
2. In the `openhands-conversation` dispatch, when `prime_iter_active=1` **and** a
   Prime profile resolved, export `OH_RESCUE_PROFILE=<name>` into the runner's env
   (using the repo's `set -u`-safe `${arr[@]+"${arr[@]}"}` empty-array guard).
   When no profile resolves it warns and degrades to a normal worker iter — no
   regression vs today.

## What Changed

- **`.cursor/skills/ralph/scripts/_loop_inner.sh`**
  - New `PRIME_PROFILE_NAME` resolution in the Oracle-Prime config block.
  - `openhands-conversation` dispatch now exports `OH_RESCUE_PROFILE` for a
    loop-level rescue iter (the core bug fix).
- **`.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`**
  - **Semantic progress-stall detector** in `oh_poll_loop`: a cheap
    git-worktree fingerprint (`cksum` of `git status --porcelain` + `git diff
    --stat`) is checked across poll rounds. If `OH_PROGRESS_STALL_ROUNDS` (config
    `oracle_prime.progress_stall_rounds`, default 4) action-bearing rounds happen
    with **no git change AND no MCP/Marionette call**, it hands to Prime (if
    enabled) or injects a one-shot "you're busy but going nowhere" advisory.
  - **MCP-as-progress**: a broad `OH_PROGRESS_JQ` classifies every agent
    ActionEvent as `mcp` or `other`; an MCP/Marionette call (or any git delta)
    resets the stall counter, so legitimate E2E work (e.g. Marionette screenshots
    that don't change the repo) is never falsely flagged.
  - Stall tracker reset on iter start, Prime handback, and cascade re-send.
- **`.cursor/skills/ralph/templates/guardrails.md.tmpl`** (project-local + Mac global)
  - New **"Flutter emulator E2E: ALWAYS connect to a FRESH VM Service URI"**
    standing rule (the Marionette "works once, fails to reconnect" fix).
  - New **"Semantic progress stall — busy but going nowhere"** rule so workers
    understand the new detector.

## Why Fix 3 (auto-apply oracle lessons) needed NO change

The **production** `ralph_answer_question.sh` (the 33 KB project-local copy that is
byte-identical to the WSL deploy) already implements this as **T15**: the oracle
emits `RALPH_ORACLE_GUARDRAIL_LESSON:` on its own line and the driver
(`parse_and_append_guardrail_lesson`) atomically appends the lesson block to
`.ralph/guardrails.md`, surfacing `oracle_lesson_appended` on the answer file. This
is actually the *ancestor* of the simpler version added to Homer this session. The
only "gap" was in an **old 10 KB Mac global stub** copy that isn't the production
path — an erroneous edit there was reverted.

## Key Files

- `.cursor/skills/ralph/scripts/_loop_inner.sh` — loop-level Prime rescue OH wiring.
- `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` — `oh_poll_loop`,
  `oh_progress_feed`, `oh_worktree_fingerprint`, `oh_progress_on_stall`,
  `OH_PROGRESS_JQ`.
- `.cursor/skills/ralph/templates/guardrails.md.tmpl` — seeds new loops' guardrails.
- (already-correct) `.cursor/skills/ralph/scripts/ralph_answer_question.sh` — T15.

## Testing / Verification

- `bash -n` clean and `shellcheck -S error` **0 errors** on both edited scripts.
- Existing suites pass (no regression): `test_oracle_prime_spiral_detection.sh`
  (14), `test_oracle_prime_takeover_handback.sh` (22),
  `test_oracle_prime_disabled_parity.sh` (19), `test_worker_fallback_cascade.sh`
  (28) — **83 assertions, 0 failures**.
- Isolated functional tests: git fingerprint detects change; stall declared at
  exactly N action-rounds with no git/MCP delta; an MCP round resets the stall
  counter; `OH_RESCUE_PROFILE` is exported only on a rescue iter with a resolved
  profile and is unset otherwise (byte-for-byte unchanged normal path).
- `test_loop_prime_rescue.sh` fails standalone at `PROJECT_ROOT/STATE unbound` —
  **pre-existing harness env issue**, identical failure on pristine pre-edit code,
  not a regression.
- Sentinel review submitted but the reviewer model hit upstream `429` quota
  (9/9 modules transient, non-blocking); re-run once quota recovers.

## Deployment

Mac is source-of-truth; WSL is the deploy target (no Autopilot loops were running).

- **WSL** (`/home/claude/openhands-ralph/bin/`): all 3 patches applied via
  `patch -p5` with `.bak-autopilot-port-<ts>` backups; `bash -n` clean; changes
  verified present. The WSL `ralph_runner_openhands.sh` already had the
  `OH_RESCUE_PROFILE` reader, so the loop-level rescue now works end-to-end there.
- **Mac global** (`~/.cursor/skills/ralph/`): `_loop_inner.sh` bug fix + global
  guardrails template Marionette rule applied (the global OH runner is a thinner
  stub and intentionally not patched).

## Dependencies / Side Effects

- **New config key (optional):** `oracle_prime.progress_stall_rounds` (default 4)
  tunes the semantic-stall threshold. `oracle_prime.profile_name` (already stamped
  by `ralph_init.sh`) is now also consumed by the loop for OH rescue — set it to
  enable loop-level Prime rescue on the OH path.
- If you edit `_loop_inner.sh` again, remember the four installs have **diverged**
  (Mac global ≠ project-local ≠ WSL) since the 2026-06-03 unified-loop snapshot —
  apply targeted patches, do not whole-file copy.
- The guardrails template only seeds **new** loops; running loops keep their
  existing `.ralph/guardrails.md`.
