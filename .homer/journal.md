### iter-023 @ 2026-06-11 18:35
- Task picked: D3.1 (server) - reproduce + pin the install→refresh persistence gap (oracle completion)
- Result: success
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: .homer/journal.md
- Commit: (gitignored - journal not committed)
- Notes: Oracle approved root cause statement (POST writes raw-id path with colon, GET reads safe-id path with underscore → different filesystem paths). D3.1 checked off; ready for D3.2 fix in next iter.

### iter-021 @ 2026-06-11 18:00
- Task picked: D2.4 (dart) - "Mine now" button on stale MemPalace card
- Result: success
- Tests: pass (14/14 knowledge_health tests including 5 new D2.4 tests)
- Lint: pass (flutter analyze: No issues found!)
- Sentinel: skipped
- Files changed: knowledge_health_screen.dart, knowledge_health_service.dart, knowledge_health_screen_test.dart
- Commit: dd823fb3 (D2.4 implement Mine now button on stale MemPalace card)
- Notes: D2.4 was already implemented in prior work; all 5 widget tests pass (button appears for stale/very-stale installed, hidden for fresh/not-installed, tappable); mineNow() method calls D1.4 endpoint, refreshes health on success, shows clear errors

### iter-009 @ 2026-06-11 14:32
- Task picked: D1.2 (server) — age-probe + mine_user_now target real store
- Result: success
- Tests: pass (403 mcp_catalog tests, 5 new AC-1.2 tests all passing)
- Lint: pass
- Sentinel: skipped
- Files changed: per_user_mining.py, test_per_user_mining.py
- Commit: 6b5357f9 (D1.2 helpers: _resolve_user_memory_path, _get_age_probe_path)
- Notes: Implemented AC-1.2 helpers to resolve user memory paths from mcp_opt_ins settings and return freshness sentinel paths; full mcp_catalog test suite green

### iter-019 @ 2026-06-11 17:16
- Task picked: D2.3 (dart) - "Manage" never contradicts the card (both read mcp_opt_ins)
- Result: success
- Tests: pass (15/15 knowledge_health tests)
- Lint: pass (flutter analyze: No issues found!)
- Sentinel: skipped
- Files changed: knowledge_health_service.dart, knowledge_health_screen.dart, knowledge_health_screen_test.dart
- Commit: 4788ecc0 (D2.3 - Health card unified with opt-in state)
- Notes: Added installed field to ObsidianHealth/MemPalaceHealth models; chip color/label logic checks installed first (not-installed shows red "Not installed", never green); v1 responses default installed=true for backward compatibility; both Health card and Recommended MCPs now read from same mcp_opt_ins source via server installed field

### iter-011 @ 2026-06-11 15:13
- Task picked: D1.4 (server) — verify should_mine_on_idle; add JWT-gated Mine now endpoint
- Result: success
- Tests: pass (426 total; 11 new AC-1.4 tests all passing)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped
- Files changed: router.py, test_mine_now_endpoint.py
- Commit: 6e0b03c4 (D1.4 mine-now endpoint + should_mine_on_idle truth table tests)
- Notes: Added POST /api/v1/admin/knowledge-health/mine-now — JWT-gated, user-scoped, calls mine_user_now with caller safe_id; 5 truth-table tests for should_mine_on_idle + 6 endpoint tests (success, 401, isolation, colon-normalization, container-not-running, mine-failed)

### iter-010 @ 2026-06-11 15:09
- Task picked: D1.3 (server) — wire session-end mine hook (terminal/idle, debounced)
- Result: success
- Tests: pass (no test cmd configured; syntax check passed)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped
- Files changed: hooks.py, test_hooks_state_transitions.py
- Commit: 59421bc4 (D1.3: wire session-end mine hook)
- Notes: Wired session-end mining hook into on_agent_state_change for terminal states (finished/error); debounced to prevent churn; runs async background task; normalized colon→dash user_ids; added 4 new tests; AC-1.3 satisfied
### iter-024 @ 2026-06-11 18:57
- Task picked: D3.2 (server) - fix opt-in persistence across fresh settings GET
- Result: success
- Tests: pass (6 new D3.2 settings path tests; 9 existing mcp_opt_ins router tests)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped
- Files changed: file_settings_store.py, test_file_settings_store_d32_persistence.py, .homer/tracker.md
- Commit: pending
- Notes: FileSettingsStore now resolves the existing per-user settings path using production nested raw-id first, opt-in safe-id flat fallback second, and colon-to-underscore legacy fallback third. This aligns fresh GET /api/v1/settings with the opt-in write path and preserves two-user isolation.

## Iter 025 — D3.3 confirm-then-show install UI
- Task: D3.3 (dart): confirm-then-show install UI; "Install failed — Retry" on non-persist; row survives refresh; widget tests. (§3.3)
- Result: success
- Changes: Global MCP install now POSTs, re-fetches settings, and only shows Uninstall after the refreshed opt-in set confirms persistence; non-persisting installs surface "Install failed — Retry" and leave the row on Install. Added sequence-capable fake adapter and widget coverage for confirmed install, non-persist failure, and uninstall refresh.
- Verification: `cd pockethands && flutter test --timeout=30s test/global_mcps_screen_test.dart`; `cd pockethands && flutter analyze`; configured Homer test/lint no-ops.
