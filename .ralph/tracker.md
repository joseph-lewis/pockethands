# Ralph Tracker — PocketHands Remaining Server-Side Work

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — its exit-criteria from the PRD is the gate.
> The loop only checks a box when the task's exit criteria from `prd.md` are met AND any hard-gate preconditions are satisfied.
>
> **All work happens on a remote WSL host** reached via:
> `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'`
>
> **This Mac repo is just a control plane** — no Flutter code changes in this loop.
> Audit notes are written to `/Users/bigsms/notes/openhandapp/` (Mac side).
> Patches are written to `/tmp/oh-patches/v0/openhands/...` on the Mac, then SCP'd to WSL.

## Tasks

<!-- TASKS_START -->
- [x] **T-A1** — Audit `/.openhands/.keys` origin. Run the docker exec commands from PRD §2 T-A1. Write verdict to `/Users/bigsms/notes/openhandapp/AUDIT_KEYS.md` (must contain a line of the form `Verdict: SAFE` / `Verdict: per-user-state-LEAK` / `Verdict: needs-isolation-patch`). DONE when that file exists with one of those verdict lines.
- [x] **T-A2** — Audit SQL services for `user_id` filtering per PRD §2 T-A2. Pull the SQL service files via SCP, read them carefully, write verdict to `/Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md` (must contain `Verdict: SAFE` / `Verdict: PARTIAL` / `Verdict: LEAK` plus a per-table table). DONE when that file exists with a verdict line.
- [x] **T-B-GATE** — Read both AUDIT_KEYS.md and AUDIT_SQL_ISOLATION.md. If both verdicts are `SAFE`, append `B-SKIPPED: both audits SAFE` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` and check this box. If EITHER says LEAK/PARTIAL/needs-isolation-patch, RAISE A QUESTION (do NOT proceed to T-B1/B2 without explicit human approval — the patch surface is high-risk). DONE when RALPH_PROGRESS.md contains either `B-SKIPPED` or `B-APPROVED-BY-USER` for this gate.
- [x] **T-B1** — (CONDITIONAL — only if T-B-GATE recorded `B-APPROVED-BY-USER` AND T-A1 verdict was a leak). Patch `.keys` per PRD §3 T-B1. Rebuild image as `:e3d9abf-patches-v4`, restart, verify per-user paths. DONE when verified or when this task is explicitly marked SKIP in RALPH_PROGRESS.md.
- [x] **T-B2** — (CONDITIONAL — only if T-B-GATE recorded `B-APPROVED-BY-USER` AND T-A2 verdict was PARTIAL/LEAK). Patch SQL isolation per PRD §3 T-B2. Rebuild image as `:e3d9abf-patches-v5`, restart, re-audit verdict is now SAFE. DONE when re-audit returns SAFE or when this task is explicitly marked SKIP.
- [x] **T-C0** — User-blocking. Wait for `/home/claude/ai2-bootstrap.key` to exist on WSL with `chmod 600`. Verify via `sshpass ... 'wsl ... -- ls -la /home/claude/ai2-bootstrap.key'`. If file is missing, RAISE A QUESTION asking the user to run the `read -s` paste flow from PRD §4 T-C0. DONE when the file exists, is non-empty, and is `-rw-------`.
- [ ] **T-C1** — POST default LLM profile (opus → AI2). Run the curl from PRD §4 T-C1. Verify GET `/api/v1/settings` returns `"model": "openai/cp/claude-opus-4-7"` AND `"llm_api_key_set": true` AND on-disk settings.json contains the model line. DONE when all three checks pass.
- [ ] **T-C2** — POST sonnet + haiku profiles per PRD §4 T-C2. Verify GET `/api/v1/settings/profiles` returns an array containing `opus`, `sonnet`, `haiku` all with `api_key_set: true`. DONE when verification passes.
- [ ] **T-C3** — End-to-end PONG smoke test per PRD §4 T-C3. Start a conversation, poll status, dump events. DONE when the conversation finishes with `awaiting_user_input` or `finished` AND an assistant event contains the word `PONG`. If it fails, append the systemd journal tail + AI2 admin GUI snapshot URL to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` and raise a question.
- [ ] **T-D-GATE** — HARD GATE. Verify ALL of: (a) AUDIT_KEYS.md contains `Verdict: SAFE` OR T-B1 was completed; (b) AUDIT_SQL_ISOLATION.md contains `Verdict: SAFE` OR T-B2 was completed; (c) T-C3 is checked. If ANY fail, RAISE A QUESTION — do NOT auto-advance. DONE when RALPH_PROGRESS.md records `D-GATE-CLEAR` with the three evidence lines.
- [ ] **T-D1** — Re-open allow-list per PRD §5 T-D1. `OPENHANDS_ALLOWED_GITHUB_LOGINS=` empty, restart, assert `ALLOWED == set()` in container. DONE when the docker exec assertion passes.
- [ ] **T-D2** — User-blocking. Two-account isolation test per PRD §5 T-D2. Wait for the user to provide JWT_A and JWT_B (or a file `/Users/bigsms/notes/openhandapp/JWT_B.txt` with the second account's JWT). If JWT_B is missing, RAISE A QUESTION. Then run the marker test from §5 T-D2; both users must see only their own settings. DONE when isolation is empirically proven and recorded in RALPH_PROGRESS.md.
- [ ] **T-E1** — (OPTIONAL POLISH) Patch `/api/v1/users/me` first-time-user 500 per PRD §6 T-E1. Rebuild as `:patches-v6`, restart, test that a brand-new GitHub user gets 200 (or 404, whichever frontend expects) instead of 500. DONE when test passes OR explicitly skipped by user in guardrails.md.
- [ ] **T-E2** — (OPTIONAL POLISH) Implement §5.1 global_system_prompt prefix per PRD §6 T-E2. Overlay settings_models.py + conversation router, rebuild, smoke-test that the prefix appears in conversation system message. DONE when smoke test passes OR explicitly skipped.
- [ ] **T-FINAL** — Write `/Users/bigsms/src/Projects/OpenHandApp/.ralph/SUMMARY.md` listing every box's final state, every question raised + answered, every audit verdict, and every image tag deployed. Append `RALPH-COMPLETE` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`. DONE when both files exist with those markers.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final `true` (no-op test+lint).
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

User then takes over for Phase F (Flutter build + sideload + real chat — out of Ralph's scope per PRD §7).
