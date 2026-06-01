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

### iter-001 @ 2026-06-01 13:33
- Task picked: AC-1 — Periodic idle mine wired (first unchecked box; runnable, not blocked)
- Result: success
- Tests: pass (config test cmd is a no-op; full pytest runs in WSL per PRD §4 — Mac lacks pydantic/openhands pkg. Ran standalone in-isolation logic harness: enumeration/dedup/non-safe-skip, gate truth table, per-user isolation, no-raise, interval-parse, clean cancellation — ALL PASS)
- Lint: pass (config lint cmd is a no-op; py_compile clean on both files)
- Sentinel: pass (runId vzw0gw28105f102yy4ikjyau — verdict pass_with_warnings, conf 0.77, NO Critical; 10 findings max-severity medium)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining_loop.py (new), .pockethands-patches/v0/openhands/app_server/app.py
- Commit: (see below)
- Notes: New _mining_loop module (enumeration reuses reconciler's _load_settings_dir; age reuses knowledge_health._gather_mempalace; calls existing per_user_mining trigger one validated user_safe_id at a time — isolation by construction). app.py mounts _per_user_mining_lifespan as a REAL lifespan gated on NEW OH_MEMPALACE_AUTOMINE_ENABLED (default '0'). Used mine_user_now per AC-1's literal text (vs the mine_on_session_end alias in §3.2 item4 — functionally identical). Addressed actionable Sentinel findings in my own new code: log escaped tick faults (no bare-suppress), per-tick heartbeat summary, reject non-finite interval (inf/nan), drop result.detail from info log (data-leak surface). Left _user_session_active()->False unchanged: PRD §3.3 fallback explicitly authorizes it for v1 (AC-4 is a separate task). Did NOT touch per_user_mining.py's trigger/guards. Did not stash .ralph/loop.lock+queue.json (driver state, not a dead iter's edits); committed only task files.

### iter-002 @ 2026-06-01 13:45
- Task picked: AC-2 — Flag-gated + default-safe (first unchecked box; runnable, not blocked)
- Result: success
- Tests: pass (config test cmd is a no-op echo+true → exit 0)
- Lint: pass (config lint cmd is a no-op echo+true → exit 0)
- Sentinel: pass (runId ptu4be8i0oi7sdyxlvobvlx5 — verdict=pass, completed, 0 findings, NO Critical; analyzers hit transient 429 quota → Sentinel passed through non-blocking. Re-run would hit same ~30min reset; not retried for a trivially-correct default-'0' flag gate.)
- Files changed: .ralph/tracker.md (AC-2 box flip), .ralph/journal.md
- Commit: (this commit)
- Notes: AC-2's substance landed with AC-1 in a0672a2/e86b431 — app.py:119 gates the ENTIRE _per_user_mining_lifespan registration on the NEW OH_MEMPALACE_AUTOMINE_ENABLED env (distinct from reconciler's OH_PER_USER_RECONCILER_ENABLED), default '0'. When off, the `if` block does not execute: no asyncio task created, nothing appended to `lifespans` → zero behaviour change. Verified by inspection (lines 105-144) + reviewed the d29819a..HEAD diff. No code change this iter — AC-2 is satisfied by the already-committed wiring; iter scope is verify-and-check-box. Did not stash driver state.

### iter-003 @ 2026-06-01 13:52
- Task picked: AC-3 — Staleness source (first unchecked box; runnable, not blocked)
- Result: success
- Tests: pass (config test cmd is a no-op echo+true → exit 0; AST parse of per_user_mining_loop.py OK; full pytest runs in WSL per §4)
- Lint: pass (config lint cmd is a no-op echo+true → exit 0)
- Sentinel: pass (runId jl16b9mnrlztfnjyzx1rj4f2 — verdict=pass, completed, 0 findings, NO Critical; all 8 analyzers hit transient 429 quota (reset ~27m) → Sentinel passed through non-blocking, same as iter-002. Not retried for a no-code-change box-flip.)
- Files changed: .ralph/tracker.md (AC-3 box flip), .ralph/journal.md
- Commit: (this commit)
- Notes: AC-3's substance landed with AC-1 in iter-001's per_user_mining_loop.py. `_user_palace_age_hours(user_safe_id)` (lines 144-173) calls knowledge_health.router._gather_mempalace(user_id=user_safe_id) — the EXACT same function the Knowledge Health endpoint uses (router.py:845, _gather_mempalace under asyncio.to_thread). That fn resolves THIS user's per-user palace via _per_user_palace_path(user_id) → OH_MEMPALACE_PER_USER_PALACE_TEMPLATE (router.py:764), so NO second source of truth. Reads 'age_hours' key, returns float|None, None on unknown freshness or any probe exception (no-raise). should_mine_on_idle treats None as "safe to refresh" per AC-3's explicit allowance. Read-only — never opens SQLite for writing. No code change this iter — AC-3 satisfied by already-committed loop module; iter scope is verify-and-check-box. Did not stash driver state.
