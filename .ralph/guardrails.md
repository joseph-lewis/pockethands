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

### [SEED — owner: Joseph] HARD GATES for the OPENHANDS_AGENT_WEDGE_FIRST_TURN PRD

This PRD fixes the bug where the OpenHands sandbox agent receives a message,
calls the LLM successfully, but emits ZERO action events and hangs forever
(`execution_status: running`). The 502 on send-message is a SYMPTOM, not the bug.

1. **NEVER declare a task/gate done on a TRIVIAL prompt.** A prompt like
   "Reply OK" does NOT trigger the bug (it needs no tool call). EVERY verification
   MUST use a TOOL-REQUIRING prompt (read a file, edit, run bash) and confirm an
   actual `agent/ActionEvent` + final `agent/MessageEvent` appear in the events
   stream. This is the #1 way this bug fooled the previous session — do not repeat it.
2. **NEVER edit backend Python on the Mac** (AGENTS.md rule 1). All server-side
   fixes happen on WSL via overlay patches in `.pockethands-patches/v0/` + an
   image rebuild (deploy runbook §2.5). The Mac repo is Flutter + overlays only.
3. **If the WSL host (100.74.102.102) is unreachable via SSH** (Tailscale down /
   connect timeout), HALT and surface to the human. Do NOT loop on a dead network.
4. **Do the cheapest diagnosis first:** T1 (try the Opus profile) before any code
   change. If Opus works and Sonnet wedges, the fix is the LiteLLM proxy/model
   mapping (T3), NOT the SDK (T4).
5. **Clean up sandboxes** you create during testing (`docker rm -f` the
   oh-agent-server-* containers) so you don't re-exhaust host memory (the original
   secondary cause). GATE5 verifies no leak.
6. The `runner.openhands` block can drive a LIVE conversation for GATE4 — but THIS
   ralph loop itself runs on the **claude-tmux** runner (Mac-side), independent of
   the broken OpenHands server, because the openhands-conversation runner is the
   thing being fixed. Do not switch this loop to openhands-conversation mid-flight.

### [2026-06-02 02:30] Try `Tailscale up` BEFORE halting on host-unreachable (refines SEED pt 3)
- **Trigger:** iter-001 T0 — ping/ssh to 100.74.102.102 timed out, looked like the SEED "host down → HALT" case.
- **Root cause:** Tailscale was STOPPED on THIS Mac (`Tailscale status` → "Tailscale is stopped"), not the remote host. Public URL `oh.jeltechsolutions.com/api/health` was 200 the whole time.
- **Rule going forward:** Before treating 100.74.102.102 as unreachable, run `/Applications/Tailscale.app/Contents/MacOS/Tailscale up` then recheck. SSH into the host needs the WSL wrapper: `ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'` (it's a Windows host; bare `cmd; cmd2` gets echoed, not run). Only HALT (user_blocking) if `Tailscale up` fails or the host shows offline in the tailnet.

### [2026-06-02 02:40] events/search caps `limit` at 100 — >100 returns a validation error, not events
- **Trigger:** iter-002 T1 polled `GET /api/v1/conversation/{id}/events/search?...&limit=200`.
- **Failure:** server returned `{"detail":[{"type":"less_than_equal","loc":["query","limit"],...,"ctx":{"le":100}}]}` — my jq counted 0 items → spurious `TOTAL_EVENTS 0 / WEDGED` (false negative).
- **Root cause:** the events endpoint enforces `limit <= 100`; an over-limit value is a 4xx body with no `items`, easily mistaken for "agent emitted no events / wedged".
- **Rule going forward:** ALWAYS use `limit=100` (or lower) on events/search. Before concluding a conversation "wedged" (0 events), dump the RAW response body and check for a `detail`/validation error first. Also: the OpenHands tool-use signal is a standalone `{"source":"agent","kind":"ActionEvent"}` — NOT the assistant MessageEvent's `tool_calls` field (that stays false even when tools were used).

### [2026-06-01 23:45] Sentinel reviewer-model `401 token_revoked` = infra-down, raise user_blocking (don't fail-loop)
- **Trigger:** iter-005 T3 Sentinel gate. Fix was applied + verified on the live server; only the gate failed.
- **Failure:** `sentinel_review` returned `status: failed`, `findings: []` — reviewer model `cx/gpt-5.5-review` (provider hpgl16pkgtde16oueq9z2axq) gave `401 ... token_revoked` on 6/10 then 10/10 analyzer modules across two runs.
- **Root cause:** Sentinel's reviewer-model OAuth token is revoked (Sentinel-side infra, not the change). With `sentinel.skip_if_unreachable=false` (strict) the gate is unpassable and the box cannot be checked.
- **Rule going forward:** A `token_revoked`/`401` Sentinel run (status=failed, 0 findings) is "Sentinel unreachable", NOT a Critical finding. Don't RALPH_ITER_FAIL-loop on it (every retry re-hits the dead token). Raise `severity: user_blocking` (oracle can't rotate an OAuth token) asking the human to re-auth the reviewer provider OR set `sentinel.skip_if_unreachable=true`, then restart. Distinguish from a real Critical finding by checking `status` + `findings`.

### [2026-06-02 11:53] Ship WSL scripts via ssh STDIN, not base64 on the cmd line
- **Trigger:** iter-005 GATE3 — shipped the e2e script as `echo <base64> | base64 -d | bash` through the `wsl -- bash -lc "..."` wrapper.
- **Failure:** Windows cmd rejected it with "The command line is too long" (the ~9.5KB base64 of a 7KB script exceeds the ~8191-char cmd limit); the command never reached WSL.
- **Rule going forward:** To run a multi-KB script on the WSL host, pipe it over SSH **stdin**: `sshpass -p "$PW" ssh HOST 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /home/claude/x.sh"' < local.sh` then a second SSH `bash /home/claude/x.sh`. No length limit. Also: keep the `bash -lc "..."` arg in DOUBLE quotes so Windows cmd protects inner `|` pipes (bare pipes get split by cmd → "base64 not recognized").
