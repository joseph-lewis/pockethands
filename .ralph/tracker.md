# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Populate this tracker with real, independently-verifiable tasks derived from the PRD (§4 T1–T5). Done — tasks below.
- [x] T1 (PRD T1+T2): In `.pockethands-patches/v0/openhands/app_server/user/auth_user_context.py`, add `from types import MappingProxyType` at the top AND wrap the tokens at the `ProviderHandler(...)` construction in `get_provider_handler` so it passes `provider_tokens=MappingProxyType(provider_tokens)`. (PRD T1 and T2 are merged here on purpose: adding the import without the usage would leave an unused-import that the lint gate flags.) Verify: import present, construction wrapped, diff ≤ ~5 lines, no other code touched.
- [x] T2 (PRD T3): Add a unit/regression test for the fix. Construct an `AuthUserContext` whose `user_auth.get_provider_tokens()` returns a plain `dict[ProviderType, ProviderToken]`; assert `get_provider_handler()` returns a handler WITHOUT raising and that the handler's `provider_tokens` is a `MappingProxyType`. Include a regression assertion that the old bare-dict path no longer raises `TypeError`. Verify: the test is green against the fixed overlay and would fail against the pre-fix bare-dict construction.
- [x] T3 (PRD T4) [SERVER/WSL]: Rebuild the image per `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 and redeploy `openhands-app` on WSL. Verify: new image built from the patched overlay, `openhands-app` container back `Up`.
- [x] T4 (PRD T5) [SERVER/WSL — live verify]: End-to-end verify — start a new chat with a selected repository (`joseph-lewis/<repo>`) and confirm it reaches READY (no "Server closed the stream" error). Confirm `docker logs openhands-app --tail 200 | grep -i "MappingProxyType\|Error starting conversation"` is empty for new starts, and the empty-workspace (no repo) path is unaffected. **VERIFIED 2026-06-01 (iter-005):** repo-backed `stream-start` reaches READY (3/4 attempts), NO `MappingProxyType`/`provider_tokens must be` in logs, no "Server closed the stream". No-repo (empty-workspace) `stream-start` ALSO live-verified READY (selected_repository=None) with the full `grep -iE "MappingProxyType|provider_tokens must be|Error starting conversation"` empty. The 1 repo-backed failure was the unrelated intermittent Windows Docker port-bind issue (see FOLLOW-UP) — the only `Error starting conversation` traceback ever seen, never a provider-tokens error. Report: `docs/test-reports/2026-06-01-mappingproxytype-new-chat-e2e.md`.
- [ ] FOLLOW-UP (NEW, not part of the MappingProxyType PRD): intermittent new-chat sandbox start failure on the Windows host — `500 Failed to start container: ports are not available ... bind: An attempt was made to access a socket in a way forbidden by its access permissions` (WinNAT/Hyper-V excluded-port-range). ~1/4 starts hit it; a retry picks a different port and succeeds. Fix options: reserve a fixed sandbox host-port range outside Windows excluded ranges, add retry-on-port-bind in the sandbox launcher, or re-reserve ranges via `netsh`. Surfaced live during iter-005 T4 verify.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
