---
iter: 1
task: "- [ ] **T-C0** — User-blocking. Wait for `/home/claude/ai2-bootstrap.key` to exist on WSL with `chmod 600`. Verify via `sshpass ... 'wsl ... -- ls -la /home/claude/ai2-bootstrap.key'`. If file is missing, RAISE A QUESTION asking the user to run the `read -s` paste flow from PRD §4 T-C0. DONE when the file exists, is non-empty, and is `-rw-------`."
asked_at: 2026-05-19T05:46:52Z
severity: blocking
---
# Question

T-C0 requires the file `/home/claude/ai2-bootstrap.key` to exist on the WSL host (`MVRAdmin@100.74.102.102 → wsl -d Ubuntu-24.04 --user claude`) with mode `-rw-------` and non-zero size. Verified this iter: the file is **MISSING** (`stat` returned MISSING; no `ai2*` files in `/home/claude/`). This is the documented user-blocking step from PRD §4 T-C0 — the AI2 bootstrap key cannot be obtained by Ralph because it lives behind the AI2 admin GUI (`https://ai2.jeltechsolutions.com/admin`, admin password from runbook) and must be pasted hidden-stdin into a `read -s` prompt so the secret never enters chat or shell history. Without it, T-C1/C2/C3 cannot proceed (the curl POSTs to `/api/v1/settings` need `$AI2_KEY` from this file per [[ralph_guardrail_secrets_discipline]]).

## Context

- PRD: `.ralph/prd.md` §4 T-C0 (lines 194–215) — "Obtain AI2 bootstrap key" hidden-prompt path.
- Guardrails: `.ralph/guardrails.md` "Secrets discipline (HARD RULE)" (NEVER echo secret) and "Hard gate — T-C0 must produce a real file" (no T-C1/C2 until file exists with `chmod 600` non-zero).
- Tracker: `.ralph/tracker.md` line 22 (T-C0 unchecked).
- Verification this iter:
  ```
  sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "...stat -c %a %s %n /home/claude/ai2-bootstrap.key..."'
  → MISSING / NO_AI2_FILES
  ```
- Prior journal context: iter-025 (T-B2 STEP 4b close) explicitly noted "/home/claude/ai2-bootstrap.key still does NOT exist — next iter will pick up T-C0 and raise a user-blocking question per the user-blocking-tasks-are-not-failures guardrail."

## Options I considered

1. **(default) Raise this question, instruct the human to do the `read -s` paste, exit RALPH_QUESTION.** This is what guardrails "User-blocking tasks are not failures" and "T-C0 must produce a real file" mandate. The human pastes the AI2 key into a hidden-stdin `read -s` prompt over SSH, the file is created with `chmod 600`, and the next iter (which re-checks T-C0's exit criteria first) finds the file and checks the box.
2. **Ralph drives the AI2 admin GUI itself via claude-in-chrome MCP to fetch the key.** Possible in principle (`config.json.runner.claude_use_chrome=true`), but: (a) the admin password lives in a separate cheat-sheet outside the tracker — not in any Ralph-readable file; (b) navigating an admin GUI and copying a key into a shell flow would put the secret on the screen at minimum, and likely in browser DOM logs / network traces; (c) the guardrail says "NEVER echo secrets to chat, journal, RALPH_PROGRESS.md, or shell history" — driving a browser headlessly that copies a secret across SSH layers risks at least one of those surfaces capturing it.
3. **Fabricate/skip the key and try a no-LLM path.** Hard NO — guardrail "Do NOT make up a key" and PRD §4 explicitly requires AI2 routing for T-C1/C2/C3 to succeed.

## My default guess (if forced)

Option 1. The human runs (on Mac or any terminal):
```
sshpass -p 'Saigon123' ssh -t MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "read -s -p \"Paste AI2 bootstrap key: \" K && echo \"\$K\" > /home/claude/ai2-bootstrap.key && chmod 600 /home/claude/ai2-bootstrap.key && unset K && ls -la /home/claude/ai2-bootstrap.key"'
```
After the paste, Ralph's next iter will re-check T-C0's three conditions (exists, non-empty, `-rw-------`) and check the box. No Ralph action is possible until that file lands.
