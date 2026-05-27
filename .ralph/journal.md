# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-05-27 06:01 UTC
- Task picked: T-NV-F1. Create `settings_hub_screen.dart` with scaffold + AppBar + route registration at `/settings` name `settingsHub`.
- Result: success
- Tests: pass (`flutter test test/home_screen_test.dart` 11/11; incl. 360/412/768dp no-overflow)
- Lint: pass (`flutter analyze` scoped to app.dart + settings_hub + home_screen — no issues)
- Sentinel: pass (runId xdown2xbcxupci7mbxrbi187, verdict pass, 0 findings)
- Files changed: .ralph/tracker.md (F1 flip + PRD §4 transcription), .ralph/config.json, .ralph/guardrails.md, .ralph/queue.json, .ralph/journal.md
- Commit: ralph(iter-001) — see git log
- Notes: Bootstrap iter. Tracker arrived as placeholder FIRST_TASK; driver repopulated it from PRD §4 mid-iter — committed that control-plane setup (flutter stack/gates, NAV scope fences, queue active). T-NV-F1 already satisfied by Phase 0 commit e024677 (SettingsHubScreen + /settings route pre-exist); verified, no new Dart written. HEADS-UP: a foreign concurrent out-of-scope edit to `llm_profiles_screen.dart` ("Per user direction 2026-05-27") appeared in the worktree — NOT mine, NOT on the NAV whitelist; deliberately EXCLUDED from this commit and left untouched for its owner.

### iter-002 @ 2026-05-27 18:05 UTC
- Task picked: T-NV-F2. Add a gear-icon button to `home_screen.dart` AppBar `actions` that `pushNamed('settingsHub')`. Remove ad-hoc settings icons.
- Result: success
- Tests: pass (`flutter test test/home_screen_test.dart` 11/11 — incl. asserts gear `byTooltip('Settings')` exists + LLM Profiles/Agent Config Sync/Knowledge Health/MCP Catalog absent)
- Lint: pass (`flutter analyze` scoped to home_screen + settings_hub + app.dart — No issues found)
- Sentinel: pass (runId kilh8tex1o8nqq8fa6vt67z3, verdict pass, 0 findings, doc-only diff)
- Files changed: .ralph/tracker.md (F2 flip + verification note), .ralph/journal.md
- Commit: ralph(iter-002) — see git log
- Notes: T-NV-F2 already satisfied by Phase 0 commit e024677 — `home_screen.dart:163-167` is the gear `IconButton(tooltip:'Settings')` → `context.pushNamed(SettingsHubScreen.routeName)` (routeName=='settingsHub'); the four ad-hoc icons were already removed in Phase 0 (only comments reference them). AppBar = [Projects, Settings, Avatar] + leading pill, within AC-6 max-4. No new Dart written — verify-only, mirrors iter-001's T-NV-F1 handling.
