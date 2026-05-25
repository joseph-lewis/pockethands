# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] All 8 files under `.pockethands-patches/v0/openhands/server/mcp_community/` exist and import cleanly under Python 3.12
- [x] All 7 test files under `.pockethands-patches/v0/tests/mcp_community/` exist
- [x] `pytest .pockethands-patches/v0/tests/mcp_community/ -v` passes 100% in the Mac-side venv (the WSL container CI runs separately and is not Ralph's gate)
- [x] `mypy .pockethands-patches/v0/openhands/server/mcp_community/` is clean (no type errors)
- [x] `ruff check .pockethands-patches/v0/openhands/server/mcp_community/` is clean
- [x] `test_isolation.py` passes 100% — every scenario in §6 table is a real assertion
- [x] `app.py` overlay has the two `include_router` calls inside `attach_pockethands_routers`
- [ ] `README.md` exists, has a "How admin reviews submissions" section, a "How submitters use the API" section (curl examples), and a "How to enable open beta" section (set `OH_MCP_COMMUNITY_SUBMITTERS=*`)
- [ ] Sentinel review of the whole batch was triggered AND passed (any findings reviewed; false positives dismissed with reason, real bugs fixed)
- [ ] `docs/POCKETHANDS_COMMUNITY_MCP_CATALOG.md` (this file) is updated with a "## §10 — Implementation notes" appendix listing any deviations from the PRD + the rationale
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
