# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Scaffold `tools/gocode-notify/` TS package (`package.json` name `@gocode/notify`, bin `gocode-notify`, zero heavy deps, test runner configured).
- [x] Implement creds module: read/write `~/.gocode/credentials` (chmod 600) + `config.json`, with server-URL precedence (`--server` > `GOCODE_SERVER` > creds > default). Unit tests against temp HOME.
- [x] Implement internal `send()` function: builds the `/notify/send` request, 5s timeout, exits 0 on any failure, logs to `~/.gocode/notify.log`. Unit test against a mock HTTP server (success + 5xx both non-blocking).
- [x] Implement offline outbox enqueue/flush (capped, drop-oldest). Unit test.
- [x] `gocode-notify login [--code] [--label] [--server]` → calls `/notify/pair/claim`, writes creds. Interactive prompt when `--code` absent. Mock-server test.
- [x] `gocode-notify send --kind … [flags]` wired to internal `send()`. Validates `kind` enum. Test.
- [x] `gocode-notify test` → canned `finished` push. Test.
- [x] `gocode-notify status` → reports creds/server/runtimes/configs. Test.
- [x] `--agent-driven` structured JSON output (one line per step) across commands. Test the output shape.
- [x] `gocode-notify mcp` stdio MCP server via `@modelcontextprotocol/sdk`, exposing exactly `gocode_notify` + `gocode_notify_status`.
- [x] MCP handshake smoke test: `initialize` + `tools/list` → exactly two tools with valid input schemas.
- [x] `gocode-notify setup` orchestration: pair → detect runtimes → write configs → summary. Idempotent. `--force` re-pair.
- [x] Runtime detection (Claude Code / Cursor / OpenCode best-effort). Unit test with fixture HOMEs.
- [x] Claude Code config writer: MERGE `Stop`+`Notification`+`SubagentStop` into `~/.claude/settings.json` + write skill + MCP entry. Merge/idempotent/uninstall tests.
- [x] Cursor config writer: MERGE `stop` hook into `~/.cursor/hooks.json` + write rule + MCP into `~/.cursor/mcp.json`. Merge/idempotent/uninstall tests.
- [x] Write the rule/skill content (section 5.5 — anti-double-ping) for both clients.
- [x] `gocode-notify uninstall` removes exactly our entries (no collateral). Test.
- [x] Package the ralph/homer opt-in snippet + README docs for both install paths (terminal one-liner + agent-driven prompt).
- [x] Add `pairing_codes` + `agent_api_keys` tables to `push/models.py` (hash-only key storage).
- [x] New `push/notify_routes.py`: `/pair/start` (JWT), `/pair/claim` (no-JWT, rate-limited), `/notify/send` (API-key auth, dedupe), `/notify/keys` GET+DELETE (JWT). `extra="forbid"` everywhere.
- [x] Add `loop_completed` + `loop_halted` to dispatcher `CANONICAL_KINDS` + notification copy.
- [x] Mount the notify router on the REAL `openhands/app_server/app.py` (close gap #1), with a patch-footer note.
- [x] Server isolation + happy-path tests (section 3.3) with mocked FCM client.
- [x] "Connect a coding agent" screen: pair/start, show 6-digit code + copyable install one-liner + countdown + claimed success state.
- [ ] "Connected agents" screen: list + revoke (`/notify/keys`).
- [ ] Close gap #2: invoke `registerDeviceTokenWithServer()`+`wireTokenRefresh()`+`requestPermission()` post-sign-in.
- [ ] Decode/display `loop_completed`+`loop_halted` push kinds. GoCode branding + funnel copy.
- [ ] `flutter analyze` clean on touched files.
- [ ] Write `docs/GOCODE_NOTIFY_MANUAL_STEPS.md` (section 7 + section 9 verbatim — the user's checklist).
- [ ] Package README: both install paths, pairing, troubleshooting, ralph/homer snippet.
- [ ] `/docs` summary `docs/GOCODE_NOTIFY_FEATURE.md` per the project-docs rule.
- [ ] FOLLOW-UP: fix duplicate index decl in `push/models.py` — `pairing_codes.user_id` + `agent_api_keys.user_id` each have BOTH `index=True` and an explicit same-named `Index(...)`, so `init_db()` raises "index already exists" on SQLAlchemy 2.0.x (drop one of the two per column). See guardrails 2026-06-01 19:10.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
