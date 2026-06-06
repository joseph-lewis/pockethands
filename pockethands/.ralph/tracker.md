# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] `user_id` from the `gck_` key binding ONLY; `extra="forbid"` on the launch schema (no smuggled `user_id`).
- [x] Minted OH JWT: bound user only, short TTL, never returned/logged/persisted.
- [x] Rate-limit per key (10/10min); over-limit → 429.
- [x] `ralph:start` permission gate enforced for the resolved user.
- [x] `runner_kind` validated; default `openhands-conversation`; per-user sandbox.
- [x] Configurable server URL in the CLI/MCP (no hardcoded author box for the open-source package).
- [x] No conversation transcript read or uploaded anywhere in this path.
- [x] Deep links sanitized (no injection via `ide`/`prd_title` into the banner).
- [x] (T1) Server — `POST /api/v1/notify/launch` skeleton on the notify router: `gck_`-authed via the SAME `_require_api_key_user` path as `/notify/send`; `extra="forbid"` request schema accepting exactly-one-of `message`/`prd_markdown` (+ optional repo/branch/model/runner_kind/ide); 422 on neither/both; 401 on revoked/unknown key. Unit tests: auth resolution, forbid-extra (422), exactly-one validation, key→user binding (cross-user smuggle rejected).
- [x] (T2) Server — OH-JWT mint bridge (§3.1 Option A / D1): mint a short-TTL `sub: github:<id>` loop token for the bound user, capped ≤24h, never returned/logged/persisted; `503 mint_unavailable` when machinery is absent. Unit tests: token carries the bound sub only, TTL cap, mint-failure → 503, token never appears in the response body or logs (assert).
- [x] (T3) Server — wire launch into `_spawn_loop`: synthesize path (reuse `synthesize_prd_markdown` + deterministic fallback PRD, never 5xx) AND direct `prd_markdown` path (decode + `_require_checkboxes`); generate a server-side conversation id as `project_id`; resolve runner kind (default `openhands-conversation`) + model (override → default-ralph-profile → active). Register project owner to the bound user. Returns `202 {loop_id, project_id, conversation_id, prd_title, origin, deep_link}`. Tests: synthesize→start, prd→start, owner registered, fallback PRD on LLM failure.
- [x] (T4) Server — origin labelling: stamp `origin: "ide-launch"` + sanitized `ide` label into loop state/owner metadata (additive; existing readers unaffected); thread origin into the `send_ralph_event` push payload. Tests: metadata persisted + readable, push carries origin, malicious `ide` sanitized (≤32 chars, no banner injection).
- [x] (T5) Server — rate-limit + permission gate: max 10 launches/10min/key → 429; `require_ralph_permission(user, 'ralph:start')` enforced. Tests: over-limit → 429, missing permission → 403.
- [x] (T6) Server — `GET /api/v1/ralph/active` (JWT-authed, per-user): list the caller's running loops (id, origin, ide, prd_title, status, started_at) as a read-only projection of supervisor/`state.json`. Tests: lists only the caller's loops (isolation: user B's loop never returned), shape, empty-list when none.
- [x] (T7) CLI — shared `launch()` internal (`launch.ts`): reads `~/.gocode/credentials`, `resolveServerUrl`, POSTs `/api/v1/notify/launch`, auto-detects IDE label (best-effort), returns `{ok, loop_id?, deep_link?, error?}`. Unit tests with stubbed fetch/HOME: success, not-paired, unreachable, IDE-label detection.
- [x] (T8) CLI — `gocode-notify launch` (alias `autopilot`) wired into `COMMANDS`/`runAsync`: task positional → `message`; `--prd-file` → base64 `prd_markdown` (mutually exclusive); success prints loop id + deep link + "close your laptop" line (exit 0); failure → actionable error + non-zero exit; no offline-outbox queueing; `--agent-driven` JSON step. Tests: happy path, both-inputs usage error, failure non-zero, agent-driven line.
- [x] (T9) MCP — third tool `gocode_launch_autopilot` on the stdio server: schema `{task(req), repo?, branch?}`, sharp "explicit offload only" description; `handleLaunch` funnels through the shared `launch()`; success text result with loop id + deep link; failure `errorResult` with re-pair hint; no offline queueing. Tests: handshake lists 3 tools, handleLaunch success/missing-task/failure.
- [x] (T10) CLI — install the launch skill/rule snippet via `setup.ts` per-runtime writers (Cursor rule, Claude skill, OpenCode) from a new `rule-content.ts` export (trigger phrases + what-it-does + offload guardrails incl. "fresh server agent, no local file access — pass a self-contained task"). Tests: snippet written to each runtime, idempotent re-run, uninstall removes ONLY our snippet.
- [x] (T11) App — Active Runs discovery + origin badge: call `GET /api/v1/ralph/active`, merge IDE-launched loops into the Active Runs screen, badge "Launched from <IDE>" on the tile + stream/progress headers; tapping opens the existing stream/progress/stop/answer screens unchanged. Widget tests: badge renders from metadata, IDE-launched loop appears in the list, navigation into existing screens.
- [x] (T12) App — completion/halt push deep-links into the launched loop's conversation/Autopilot view and the banner reads "Autopilot (from <IDE>) — done/needs you". Test: push with origin routes to the conversation, banner copy, no-origin push still routes correctly (back-compat).
- [x] FOLLOW-UP: re-align push decoder test files to the current `decodeRemoteMessage` behavior — `test/push_notification_ralph_decoder_test.dart` (+12 -7), `test/push_notification_loop_decoder_test.dart` (+7 -8), `test/push_notification_git_conflict_decoder_test.dart` (+6 -4) have PRE-EXISTING failures (verified identical at HEAD): they assert RAW titles + old `loop_*`→chat routing, but an earlier iter made decode apply `decorateNotificationTitle` (emoji/source prefix) and route external/`loop_*` pushes Home. Update these tests to expect decorated titles + Home routing. Unrelated to T12.
- [x] (T13) Auto-publish CI: add `.github/workflows/notify-publish.yml` (§5.5) — on `notify-v*.*.*` tag push, `npm ci` + build + test + typecheck in `tools/gocode-notify`, guard tag-version == package version, skip if that version already on npm, then `npm publish --access public --provenance` via the `NPM_TOKEN` secret. Document the operator's one-time `NPM_TOKEN` setup in `GOCODE_NOTIFY_MANUAL_STEPS.md` (new §5b). Verify the workflow YAML lints (e.g. `actionlint` or a dry parse) — no live publish in CI tests.
- [ ] (T14) Version bump + tag as the FINAL build step: bump `tools/gocode-notify/package.json` to `0.2.0` (minor — `launch` is a new feature), update the README/changelog to document the `launch`/`autopilot` command + `gocode_launch_autopilot` tool, commit, and create + push the `notify-v0.2.0` tag so the T13 workflow publishes. (The loop's normal auto-commit/push already covers the commit; this adds the tag push.) Verify `npm pack` produces a tarball whose `dist/src/launch.js` + the new MCP tool are present (local pack check, not a publish).
- [ ] (T15) Docs + catalog: update `GOCODE_FEATURE_CATALOG.md` (flip item #12 from idea → QUEUED/SHIPPED as appropriate, note "ships in `@trygocode/notify` ≥0.2.0") and write a `/docs` summary of the shipped pipeline incl. the auto-publish flow. (Docs-only checkbox — no code.)
- [ ] `flutter analyze` clean; CLI `npm test` + `tsc` green; server `pytest` for the new push/ralph tests green; Sentinel pass; per-user isolation tests (cross-user launch + cross-user active-list) RED-on-leak and currently green.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
