# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **T-OC1 — `src/opencode.ts` writer (parity with `cursor.ts`).** Add `writeOpenCodeConfig(runtime?, opts?): Promise<ConfigWriteResult>` and `uninstallOpenCodeConfig(opts?): Promise<UninstallResult>`. It must, idempotently and MERGE-not-clobber: (1) merge our MCP entry into `opencode.json`'s `mcp` map using OpenCode's `{ type:"local", command:["npx","-y","@trygocode/notify","mcp"], enabled:true }` shape (preserve the user's other `mcp` servers + top-level keys; replace ours in place on re-run); (2) write the `session.idle` plugin to `~/.config/opencode/plugin/gocode-notify.js` that shells out to `gocode-notify on-stop --source opencode --dedupe-key opencode-idle || true` (fire-and-forget, `|| true`, never blocks; identify it with the same stable markers so uninstall is surgical); (3) write the on-demand rule/skill if OpenCode supports one (else skip gracefully). Resolve the config dir from whichever of `~/.config/opencode` / `~/.opencode` the detector found. NEVER throw — return a `ConfigWriteResult`. Reuse `buildRuleContent` + the shared `on-stop` dispatcher so behaviour stays in lockstep with Claude/Cursor. Zero runtime deps (Node built-ins only).
- [x] **T-OC2 — wire it into `setup.ts`.** Add `OPENCODE_RUNTIME_NAME` and route it in `defaultConfigWriter` (alongside Claude → `writeClaudeConfig`, Cursor → `writeCursorConfig`). Remove OpenCode from the `pendingConfigWriter` fall-through. Add it to the uninstall dispatcher too.
- [x] **T-OC3 — tests (mirror `cursor.test.ts` / `claude.test.ts`).** Against a fixture HOME: fresh install writes `opencode.json` `mcp.gocode-notify` with the correct OpenCode shape + the `plugin/gocode-notify.js` file containing the `session.idle` + `on-stop --source opencode` command; MERGE preserves a pre-existing user `mcp` server + unrelated top-level keys; re-run is idempotent (no dupes); uninstall removes EXACTLY our `mcp` entry + our plugin file and nothing else; malformed `opencode.json` surfaces as a write failure (not a clobber). Add a `setup.ts` test asserting all three runtimes (Claude+Cursor+OpenCode) configured in one `setup()` run when all three fixture dirs exist.
- [x] **T-OC4 — docs.** Update `tools/gocode-notify/README.md` to list OpenCode as a fully-supported runtime (remove any "Claude + Cursor only" wording), and document the `session.idle` plugin mechanism in one line. Update the package description if it enumerates runtimes.
- [x] Extend CLI `push.ts` `push-on-stop` with the §3 flow (`fetch` → FF push OR `pull --rebase --autostash` → push, on conflict `rebase --abort` + emit `git_conflict` signal). Inject the fake git runner; unit tests: FF-still-works, remote-moved-clean-rebase-then-push, remote-moved-conflict→abort+signal+no-push+exit0, never-force. Add `auto_push.pull_before_push` (default true) gate.
- [x] Extend the server sandbox push (Notify T-P1) with the same §3 flow. Pytest with fake git + temp repo: same matrix + isolation. On conflict, persist the §4 `conversation_conflict` record + enqueue the `git_conflict` push.
- [x] Add the `conversation_conflict` persistence model + `GET /api/v1/git/conflict` + `POST /api/v1/git/conflict/acknowledge` (overlay). Add the `git_conflict` push kind to the push/notify schema (error-class, honours quiet hours). Pytest: record lifecycle, isolation, acknowledge.
- [ ] Wire the FCM `git_conflict` notification with the deep-link payload (`conversation_id`, files). Verify (test) the payload shape the app expects.
- [ ] Add `POST /api/v1/git/ai-resolve-conflict` implementing §5.2: re-create the merge, inject the resolution instruction as a conversation turn, watch for `GIT_AI_RESOLVE_OK` / `GIT_AI_RESOLVE_QUESTION`, push on OK (FF, never force), `merge --abort` on any failure/timeout, status transitions + notifications. Pytest with a stubbed conversation runner: clean-merge-race→resolved; OK-marker→push; QUESTION-marker→stays resolving; timeout→abort+open+no-push. Verify NO force-push and tree restored on abort.
- [ ] Add `git_conflict_banner.dart` (states open/resolving/resolved/acknowledged) + the conflict API methods. Mount in `chat_screen.dart` when an open conflict exists. Widget tests: both buttons, resolving state disables AI-Solve, resolved clears.
- [ ] Add the `git_conflict` deep-link case to `push_notification_service.dart` routing → opens the chat with the banner. Widget/integration test the deep-link routing.
- [ ] `/docs` summary `GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md` (the safe git flow, the abort-safety analysis, AI-Solve's no-loss + question-on-uncertainty design, endpoints). Update the deploy runbook + the Notify docs (cross-reference).
- [ ] Final gate: CLI unit tests + Python pytest green; `flutter analyze` clean + `flutter test` green; manual-smoke runbook step: enable auto-push, make a conflicting remote change, finish a turn → verify clean abort (no lost commits) + phone notification → tap → chat banner → AI-Solve resolves (or asks) → pushes; verify `git reflog`/tree integrity after a forced-timeout abort.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
