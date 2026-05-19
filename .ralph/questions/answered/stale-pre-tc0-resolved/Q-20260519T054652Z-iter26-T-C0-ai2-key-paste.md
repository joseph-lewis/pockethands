---
question_file: .ralph/questions/pending/Q-20260519T054652Z-iter26-T-C0-ai2-key-paste.md
iter: 1
task: "- [ ] **T-C0** — User-blocking. Wait for `/home/claude/ai2-bootstrap.key` to exist on WSL with `chmod 600`. Verify via `sshpass ... 'wsl ... -- ls -la /home/claude/ai2-bootstrap.key'`. If file is missing, RAISE A QUESTION asking the user to run the `read -s` paste flow from PRD §4 T-C0. DONE when the file exists, is non-empty, and is `-rw-------`."
answered_at: 2026-05-19T05:49:00Z
answered_by: ralph-oracle
oracle_model: cc/claude-opus-4-7
sentinel_consulted: false
sentinel_verdict: not_consulted
confidence: high
---
# Decision

EXIT `RALPH_QUESTION` and wait for the human to execute the PRD §4 T-C0 hidden-stdin `read -s` paste flow on WSL; do NOT attempt to materialise the AI2 key by any other path.

## Reasoning (max 8 lines)

- **PRD wins.** PRD §4 T-C0 (lines 200–211) explicitly prescribes the hidden-prompt path: `read -s -p "Paste AI2 bootstrap key: " AI2_KEY && echo "$AI2_KEY" > /home/claude/ai2-bootstrap.key && chmod 600 ... && unset AI2_KEY`. Exit criteria: `-rw-------` + non-zero size. The PRD does not leave room for an alternative.
- **Guardrail "Hard gate — T-C0 must produce a real file"** is unambiguous: "If the file is missing, RAISE A QUESTION ... DO NOT attempt to generate, fetch, scrape, or otherwise materialise the AI2 key yourself."
- **Guardrail "Secrets discipline (HARD RULE)"** forbids any path where the secret can hit chat, browser DOM, network trace, or shell history — which rules out Option 2 (Chrome MCP scrape of the AI2 admin GUI). The hidden-stdin paste is the ONLY surface that keeps the key off every logged channel.
- **Guardrail "User-blocking tasks are not failures"** explicitly names T-C0 as a legitimate user-blocking wait — raising a question + exiting `RALPH_QUESTION` is the *defined correct behaviour*, not a stall.
- **Asker's default guess = Option 1.** They had the local context; nothing contradicts it; principle 5 (default-guess tiebreaker) reinforces principles 1+4.
- **Principle 4 (minimal scope wins).** Option 1 adds zero new surface area. Option 2 would add browser-driven secret extraction — a permanent guardrail risk for every future AI2 key rotation.
- **Sentinel not consulted.** This is not architectural — it's a human-action prerequisite explicitly mandated by PRD + 3 guardrails; Sentinel would have nothing to add.

## What the next iteration should do

1. **Re-check the T-C0 exit criteria FIRST** — a single SSH call:
   ```
   sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "stat -c %a\\ %s /home/claude/ai2-bootstrap.key 2>/dev/null || echo MISSING"'
   ```
   Expected when human is done: `600 <non-zero>`.
2. **If still MISSING:** exit `RALPH_BLOCKED` (NOT `RALPH_QUESTION` — do not re-raise this question; it would duplicate Q-20260519T054652Z and waste an oracle round-trip). Append a one-line journal entry noting the file is still missing, exit. The loop driver should pause main iters until the human signals readiness or the file appears.
3. **If `600 <non-zero>`:** flip `[ ]` → `[x]` on T-C0 in `.ralph/tracker.md` line 22, append `T-C0-FILE-PRESENT: stat=600 size=<N> verified_at=<UTC>` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`, run the no-op test/lint gates, commit `ralph(iter-NNN): T-C0 COMPLETE — ai2-bootstrap.key present on WSL`, exit `RALPH_ITER_OK`.
4. **Do NOT echo, cat, or otherwise read the file contents** during verification — only `stat -c "%a %s"`. The first time the key value is allowed to enter a shell variable is T-C1's `AI2_KEY=$(cat /home/claude/ai2-bootstrap.key)` inside a curl pipeline (per guardrail "Secrets discipline").

## Open follow-ups (optional)

- **For the human (morning review):** the exact one-liner to run from any terminal with sshpass installed (note: terminal must be a TTY for `read -s` to suppress echo — use `ssh -t` as below):
  ```
  sshpass -p 'Saigon123' ssh -t MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "read -s -p \"Paste AI2 bootstrap key: \" K && echo \"\$K\" > /home/claude/ai2-bootstrap.key && chmod 600 /home/claude/ai2-bootstrap.key && unset K && ls -la /home/claude/ai2-bootstrap.key"'
  ```
  Get the key value from `https://ai2.jeltechsolutions.com/admin` (admin password `BIGpop989`, "API Keys" panel → existing PocketHands key OR generate new). Paste at the hidden prompt, press Enter. The final `ls -la` should print `-rw------- 1 claude claude <N> ... /home/claude/ai2-bootstrap.key`.
- **For a LATER task (T-D2):** the same user-blocking pattern will recur — the human will need to provide JWT_B (second GitHub account JWT) per PRD §5 T-D2. Worth flagging at human-review time so both blockers can be cleared in one sitting rather than two pauses.
- **For a LATER task (post-T-C3):** Sentinel iter-024's pass_with_warnings on T-B2 surfaced 3 medium findings (save_event_callback merge ownership, save_app_conversation_info wrapper-trust precedence, alembic 010 backfill audit logging) — already journaled by iter-025 as candidates T-B2-HARDEN-1/-2; tracker append is a human decision, not an oracle one.
