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

### [2026-05-19 12:35] This loop touches a REMOTE WSL host, not this Mac repo
- **Trigger:** Loop iter starts.
- **Rule going forward:** Almost all real work happens on a remote WSL host. The pattern is:
  ```
  sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'
  ```
  - Mac side is for: writing audit notes to `/Users/bigsms/notes/openhandapp/`, writing patch overlays to `/tmp/oh-patches/v0/openhands/...`, and reading PRD/tracker.
  - WSL side is for: every `docker exec`, every `curl http://localhost:3000`, every `systemctl --user restart openhands-app`, the `read -s` AI2 key paste, and the `/home/claude/...` files.
  - The Flutter `pubspec.yaml` in this repo is IRRELEVANT to this loop's tracker. Do NOT touch it.
  - The `test` / `lint` commands are `true` (no-op) by design — the real gate is each task's exit criteria from `.ralph/prd.md`.

### [2026-05-19 12:35] Secrets discipline (HARD RULE)
- **Trigger:** Any task involving the AI2 bootstrap key, JWT, or GitHub OAuth client secret.
- **Rule going forward:**
  - NEVER echo secrets to chat, journal, RALPH_PROGRESS.md, or shell history.
  - NEVER `cat` a `.key` file in a way that pipes its contents to anywhere that's logged.
  - When you need the AI2 key in a curl, do `AI2_KEY=$(cat /home/claude/ai2-bootstrap.key)` inside the SSH'd shell, USE the variable in the curl `-d "..."`, then `unset AI2_KEY` immediately after.
  - When verifying settings, only check for `llm_api_key_set: true` — never grep for the key value.
  - The JWT for joseph-lewis is in `/home/claude/joseph-lewis-jwt.txt` (chmod 600). If it's expired (after 2026-06-18), re-mint by browser-driving `https://oh.jeltechsolutions.com/auth/github/login?redirect=https://example.com/done` — DO NOT try to bypass JWT issuance.

### [2026-05-19 12:35] Hard gate — T-B-GATE before any T-B patch
- **Trigger:** Considering T-B1 or T-B2.
- **Rule going forward:**
  - T-B1 and T-B2 ARE HIGH-RISK image rebuilds that touch upstream OpenHands code.
  - You may NOT run T-B1 unless `RALPH_PROGRESS.md` contains `B-APPROVED-BY-USER` for that specific task.
  - You may NOT run T-B2 unless `RALPH_PROGRESS.md` contains `B-APPROVED-BY-USER` for that specific task.
  - If T-A1 / T-A2 audits flag a leak, RAISE A QUESTION (write to `.ralph/questions/pending/`) describing the leak with file/line citations, propose the patch surface, and EXIT. Do not auto-rebuild.
  - The oracle (or user) approves the patch by editing RALPH_PROGRESS.md to add `B-APPROVED-BY-USER: T-B1 — <reason>`.

### [2026-05-19 12:35] Hard gate — T-D-GATE before re-opening allow-list (T-D1)
- **Trigger:** Considering T-D1 (setting `OPENHANDS_ALLOWED_GITHUB_LOGINS=` empty).
- **Rule going forward:**
  - T-D1 lets ANY GitHub user sign in. If isolation isn't actually safe, this is a data-leak event.
  - You may NOT run T-D1 unless ALL of:
    1. `AUDIT_KEYS.md` contains `Verdict: SAFE` OR T-B1 box is checked.
    2. `AUDIT_SQL_ISOLATION.md` contains `Verdict: SAFE` OR T-B2 box is checked.
    3. T-C3 box is checked (PONG passed — means LLM is actually wired).
  - The T-D-GATE task itself is the enforcement: it must record `D-GATE-CLEAR` in `RALPH_PROGRESS.md` with three evidence lines BEFORE T-D1 is allowed.
  - If gate doesn't clear: RAISE A QUESTION listing which precondition failed and EXIT.

### [2026-05-19 12:35] Hard gate — T-C0 must produce a real file
- **Trigger:** Considering T-C1 or T-C2 (POSTing LLM profiles to /api/v1/settings).
- **Rule going forward:**
  - You may NOT run T-C1 or T-C2 unless `/home/claude/ai2-bootstrap.key` exists on WSL with mode `-rw-------` AND non-zero size.
  - Verify with: `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- stat -c "%a %s" /home/claude/ai2-bootstrap.key'` — must print `600` and a non-zero size.
  - If the file is missing, RAISE A QUESTION asking the user to do the `read -s` paste from PRD §4 T-C0. DO NOT attempt to generate, fetch, scrape, or otherwise materialise the AI2 key yourself.

### [2026-05-19 12:35] User-blocking tasks are not failures
- **Trigger:** T-C0 (waiting for AI2 key file) or T-D2 (waiting for second GitHub account JWT).
- **Rule going forward:**
  - These tasks block on a human action. RAISE A QUESTION via `.ralph/questions/pending/Q-<ts>.md` describing exactly what the user needs to do (with the exact commands), then EXIT `RALPH_QUESTION`.
  - Do NOT count these as failures (don't increment consecutive_failures).
  - Do NOT make up a key / JWT / login. If the prerequisite file is missing, the task is not done.

### [2026-05-19 12:35] Audit verdicts are facts, not opinions
- **Trigger:** Writing AUDIT_KEYS.md or AUDIT_SQL_ISOLATION.md.
- **Rule going forward:**
  - Every verdict claim MUST cite a specific file + line (e.g. `openhands/app_server/event_callback/sql_event_callback_service.py:42`).
  - If you can't find the writer of `.keys` or the SQL session-level filter, the verdict is `needs-investigation` — RAISE A QUESTION and exit. Do NOT default to SAFE without evidence.
  - For SQL audit, check ALL of: `select(...)`, `delete(...)`, `update(...)`, `insert(...)`, and any SQLAlchemy `event.listen()` / `with_loader_criteria` / Injector-level user_context wrappers. Cite the strongest evidence.

### [2026-05-19 12:35] Patch versioning is monotonic
- **Trigger:** Rebuilding the OpenHands image.
- **Rule going forward:**
  - Image tags go `e3d9abf-patches-v3` (current) → `v4` (T-B1) → `v5` (T-B2) → `v6` (T-E1) → `v7` (T-E2).
  - Never reuse a tag. Never skip a number.
  - After bumping, update `/home/claude/openhands-app.env` (POCKETHANDS_IMAGE=...), `systemctl --user restart openhands-app`, `sleep 15`, `systemctl --user is-active openhands-app` must return `active`. If not active, REVERT the env file and raise a question.

### [2026-05-19 12:35] Rebuild template is /tmp/oh-rebuild-v3.sh on WSL
- **Trigger:** Need to rebuild OpenHands image.
- **Rule going forward:**
  - Copy `/tmp/oh-rebuild-v3.sh` on WSL, change `NEW_TAG` and `PATCH_TGZ`, run.
  - Patch overlay tree is `/home/claude/openhands-build/current/patches/v0/openhands/...`.
  - All patch authoring happens on Mac at `/tmp/oh-patches/v0/openhands/...`, then `tar czf /tmp/oh-patches-vN.tgz v0/`, SCP to WSL.

### [2026-05-19 15:55] User-blocking questions must be tagged `severity: user_blocking`
- **Trigger:** Raising a `RALPH_QUESTION` for a task that needs a HUMAN to do something the oracle cannot (paste a secret, sign into a web GUI, plug in a phone, provide a second account).
- **Rule going forward:**
  - Use `severity: user_blocking` (NOT `blocking`) in the question YAML header.
  - The loop driver detects this and HALTS the loop immediately (skips the oracle call) — looping while waiting for a human burns iters for nothing.
  - For T-C0 (AI2 key paste), T-D2 (second GitHub login), T-F1/F2/F3 (Flutter sideload to a physical phone) — ALL must use `severity: user_blocking` if blocked.
  - For ordinary ambiguities the oracle can resolve (design choices, PRD contradictions, naming) — keep `severity: blocking` (the oracle will help).
  - If you raise `RALPH_BLOCKED` on a tracker line that literally contains the word `User-blocking`, the driver will also halt (same effect, but `RALPH_QUESTION` + `user_blocking` leaves a clearer audit trail).
