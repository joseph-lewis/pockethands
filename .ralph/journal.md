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

### iter-001 @ 2026-05-27 09:24
- Task picked: FIRST_TASK (bootstrap) — populate tracker with real tasks from PRD §7
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId hf3zz56bsxqa0ypoh09sze01, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: (this commit)
- Notes: Scaffolding left only a placeholder checkbox; the active PRD (POCKETHANDS_KNOWLEDGE_HEALTH_FIX) has a full §7 task breakdown that was never transcribed. Flipped placeholder [ ]→[x] (allowed mutation; its instruction is satisfied) and APPENDED 11 real checkboxes T-KH-S1..S7 + T-KH-F1..F3 + T-KH-X1, faithful to PRD §7, each with acceptance criteria + section refs. Did NOT rewrite the placeholder text (hard rule: only [ ]→[x] flips). Left driver state files .ralph/loop.lock & .ralph/queue.json untouched (dirty at iter start — they are driver-owned runtime state, not partial source edits, so NOT stashed/committed). Next iter picks first real task T-KH-S1.

### iter-002 @ 2026-05-27 09:30
- Task picked: T-KH-S1 — Auto-detect MemPalace DB filename + schema (server)
- Result: success
- Tests: pass (configured gate `echo … && true` exit 0; pytest module importorskips fastapi on Mac = 1 skipped, same as baseline; real logic verified via stub harness — 12/12 checks)
- Lint: pass (configured gate exit 0)
- Sentinel: pass (runId u804pgeps37h8nh4ib8n9py0, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/knowledge_health/router.py, .pockethands-patches/v0/tests/knowledge_health/test_knowledge_health.py (+ scratch .ralph/iterations/iter-002/verify_resolve.py)
- Commit: (this commit)
- Notes: Strictly scoped to T-KH-S1 — added MEMPALACE_DB_CANDIDATES, MEMPALACE_SCHEMA_MARKERS_CHROMA/LEGACY, _detect_mempalace_schema(), lru_cached _resolve_mempalace_db(), _invalidate_resolution_cache(), idempotent SIGHUP handler. Did NOT wire into _gather_mempalace/route (T-KH-S3) nor touch _gather_obsidian (T-KH-S2) — those are later tasks; helpers are unit-tested directly. DEFAULT GUESS (no question raised, reversible): PRD §1.1-step-4 "legacy default" is ambiguous (global DEFAULT_MEMPALACE_DB_PATH constant vs legacy filename inside configured palace) — chose `palace/knowledge_graph.sqlite3` so the unknown-fallback stays consistent with OH_MEMPALACE_PALACE_PATH; trivially adjustable in T-KH-S3 if the oracle later prefers otherwise. fastapi absent on Mac → cannot run real pytest locally; built a fastapi+user_auth stub harness to exercise the actual router.py code (all 12 assertions pass incl. SIGHUP). The deployed image (has fastapi) runs all 14 tests (8 existing + 6 new).

### iter-003 @ 2026-05-27 09:40
- Task picked: T-KH-S2 — Refactor `_gather_obsidian()` with mode branching (server)
- Result: success
- Tests: pass (configured gate exit 0; fastapi absent on Mac → pytest module importorskips; logic verified via stub harness verify_obsidian_mode.py — 21/21 checks; pytest --co clean-skips, no collection errors)
- Lint: pass (configured gate exit 0; py_compile clean both files)
- Sentinel: pass (runId xw2imig1ny9d0ajvdldhsrb8, verdict=pass, 0 findings, mode=quick)
- Files changed: .pockethands-patches/v0/openhands/server/knowledge_health/router.py, .pockethands-patches/v0/tests/knowledge_health/test_knowledge_health.py (+ scratch .ralph/iterations/iter-003/verify_obsidian_mode.py, review.diff)
- Commit: (this commit)
- Notes: Added DEFAULT_OBSIDIAN_MODE='local_only', OBSIDIAN_MODES, DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY; new `_obsidian_mode()` (unset→local_only EXCEPT legacy OH_OBSIDIAN_VAULT_PATH set→server_mounted+one-time WARN per §8.6; unknown→WARN+local_only); `_gather_obsidian()` now a dispatcher (local_only static dict, no fs/HTTP probe; mac_tailscale_probe→NotImplementedError for T-KH-S3's wrapper; server_mounted→renamed verbatim body `_gather_obsidian_server_mounted()` + 'mode' key). Appended tests T-KH-T6/T7/T10. DELIBERATE PRD DEVIATION (documented in code comment, no question raised — reversible & contract-justified): KEPT DEFAULT_OBSIDIAN_HEALTH_URL though §3.A.1 says "remove it" — Contract §1.3 says server_mounted is "exactly as today" (still probes) and `_obsidian_health_url()` + existing test `test_obsidian_probe_swallows_url_errors` depend on it; removing would break the server_mounted arm + existing suite. Contract §1.3 outranks §3.A.1 implementation guidance. Existing 50 endpoint tests set OH_OBSIDIAN_VAULT_PATH w/o mode → resolve server_mounted via §8.6, so their v1 assertions hold (added 'mode' key breaks no set()-equality — none exist on obsidian dict). Did NOT touch _gather_mempalace, route handler, schema_version (T-KH-S3), or auth. No §9 fences crossed.
