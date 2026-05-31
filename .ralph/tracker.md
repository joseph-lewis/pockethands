# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **AC-1** `per_user_desired_state._load_settings_dir` discovers nested `settings_dir/*/settings.json` AND keeps flat `*.json` working (unit test proves both).
- [x] **AC-2** `user_safe_id` for nested files is derived from settings CONTENT, not the colon-form dir name (unit test asserts sanitized id).
- [x] **AC-3** Reconciler settings-dir resolver precedence is `OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH/users` > `/data/openhands/settings` (unit test).
- [x] **AC-4** On prod, reconciler tick shows `users_scanned >= 2` and `catalog_entries == 6` with ZERO "skipping catalog file" lines (AC-GATE-1/2).
- [ ] **FOLLOW-UP (AC-4)** Harden `_load_catalog_dir` in `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py` to catch `UnicodeDecodeError`/`ValueError` (skip the file with a warning, like the existing per-file skips) so a non-UTF8 `*.yml` in the catalog mirror cannot crash the whole reconciler tick. Add a unit test with a non-UTF8 fixture asserting the other entries still load. (Found during AC-4 prod deploy — macOS AppleDouble `._*.yml` sidecars crashed the tick; see `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`.)
- [ ] **AC-5** Two-user opt-in to the same MCP yields TWO distinct per-user containers; opt-out removes BOTH; no shared container ever appears (AC-GATE-4/5, or the T-BE4 test if live JWTs unavailable — but prod docker evidence preferred).
- [ ] **AC-6** `kRecommendedMcpsEnabled == true` and the ★ "Browse recommended" entry point is visible on `McpGlobalScreen` (widget test or manual confirm).
- [ ] **AC-7** `flutter analyze` clean; `flutter test` green incl. `global_mcps_screen_test.dart`; touched backend `pytest` green.
- [ ] **AC-8** Backend + Flutter changes deployed to prod; `openhands-app` healthy; `GET /api/v1/settings` returns `mcp_opt_ins` for the active user.
- [ ] **AC-9** `docs/GLOBAL_MCP_OPTIN_ENABLED.md` written; Sentinel review run and criticals resolved.
- [ ] **AC-10 (gate-fail path)** If AC-GATE failed, the flag stays `false`, backend fixes are still committed/deployed, and the morning report clearly states which gate failed with docker/journal evidence. (This AC is satisfied EITHER by the full green path OR by a clean, well-documented gate-fail stop — never by a silent flip with a red gate.)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
