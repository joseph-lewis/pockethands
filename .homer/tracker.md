# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] D1.1 (server): fix `_enumerate_user_safe_ids` to see nested `/.openhands/users/<id>/settings.json` users; live proof returns real ids; pytest nested+flat. (§1.1)
- [x] D1.2 (server): age-probe + `mine_user_now` target the real (global) store the user's MCP uses; verify `mempalace mine` has inputs; live mine increases store freshness. (§1.2)
- [x] D1.3 (server): wire a real debounced session-end mine hook (terminal/idle, validated user_safe_id, no-raise); pytest fires-once + not-on-agent-turn. (§1.3)
- [x] D1.4 (server): verify `should_mine_on_idle`; add JWT-gated user-scoped "Mine now" endpoint reusing `mine_user_now`; pytest truth-table + isolation. (§1.4)
- [x] D2.1 (server): `GET /api/v1/admin/knowledge-health` additively returns per-user `installed` from `mcp_opt_ins`; pytest + isolation. (§2.1)
- [x] D2.2 (dart): Health card state = f(installed, reachable, fresh) per the 5-row table; not-installed never green; widget tests. (§2.2)
- [x] D2.3 (dart): "Manage" never contradicts the card (both read mcp_opt_ins); widget/integration test both directions. (§2.3)
- [x] D2.4 (dart): "Mine now" button on stale MemPalace card → D1.4 endpoint → refresh toward green; widget test. (§2.4)
- [x] D3.1 (server): reproduce + pin the install→refresh persistence gap on the live nested layout; journal root-cause statement. (§3.1)
- [x] D3.2 (server): fix persistence so opt-in survives a fresh GET + provision pass doesn't clobber it; pytest round-trip + isolation. (§3.2)
- [ ] D3.3 (dart): confirm-then-show install UI; "Install failed — Retry" on non-persist; row survives refresh; widget tests. (§3.3)
- [ ] D4 (deploy): gated self-rebuild with pre-backup + §4.3 verification + AUTO-ROLLBACK on failure + deploy doc. (§4)
- [ ] FINAL: `flutter analyze` clean; no NEW flutter test failures; server pytest green; overlays committed; SUMMARY.md updated; §5 acceptance A–I met. (§5)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
