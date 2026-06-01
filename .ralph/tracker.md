# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **AC-1 — Periodic idle mine wired.** `app.py` mounts a real `_per_user_mining_lifespan` (a sibling of the reconciler lifespan) that runs a background loop: every `OH_MEMPALACE_MINE_INTERVAL_SECONDS` (default e.g. 3600s), it enumerates provisioned users (same `*.json` settings dir the reconciler uses), and for EACH user calls `mine_user_now(user_safe_id)` **iff** `should_mine_on_idle(age_hours=<that user's palace age>, session_active=<that user's session state>)` returns `True`. One user at a time, per-user trigger only. NEVER raises out of the loop (mirrors the reconciler's no-raise contract).
- [x] **AC-2 — Flag-gated + default-safe.** The lifespan is gated on a NEW kill-switch env `OH_MEMPALACE_AUTOMINE_ENABLED` (default `'0'` in code so it is inert until the deploy sets `'1'`, exactly like the reconciler flag). When the flag is off, zero background task is spawned and there is zero behaviour change.
- [x] **AC-3 — Staleness source.** The loop derives each user's `age_hours` from the SAME per-user palace freshness the Knowledge Health endpoint reports (reuse the existing per-user palace path resolution; do NOT invent a second source of truth). If freshness is unknown for an idle user, `should_mine_on_idle` already treats `None` as "safe to refresh" — that is acceptable.
- [x] **AC-4 — Session-active skip is honoured.** A user with an active session is skipped this tick (no churn, no concurrent-writer corruption). Define "active session" via the simplest server-side signal available (§3.3); if no cheap signal exists, document the chosen heuristic and default to the safe side.
- [x] **AC-5 — Session-end hook (best-effort, in scope if reachable).** If the conversation-lifecycle terminal/idle transition is reachable from the overlay, wire `mine_on_session_end(user_safe_id)` there. If it is NOT cleanly reachable without touching upstream files outside the overlay, the periodic idle loop (AC-1) is sufficient to satisfy Joseph's "mine in the off-time" requirement; mark the session-end hook `[DEFERRED — upstream hook not in overlay]` with a one-line note. **Do not block the PRD on AC-5.**
- [x] **AC-6 — Isolation preserved.** No new shared/global mine path. The new loop only ever calls the existing per-user trigger with one validated `user_safe_id` at a time. Add a regression test asserting that a two-user settings dir produces exactly two separate per-user mine calls (one per container) and never a cross-call.
- [x] **AC-7 — Tests green.** All existing `test_per_user_mining.py` tests still pass; new tests for the loop/lifespan pass (enumeration, gate honoured, no-raise on docker-down, isolation regression). `flutter analyze` unaffected.
- [x] **AC-8 — Deploy documented (+ executed if preconditions met).** §5's rebuild+deploy steps are documented verbatim and the `OH_MEMPALACE_AUTOMINE_*` env keys are added to `apply_knowledge_health_env.sh`. The actual WSL deploy is run only under the §5 unattended preconditions; otherwise left as `[DEFERRED — needs human deploy]`.
- [x] **T-1** — Create `per_user_mining_loop.py` overlay module: enumeration + per-user age + session-active + `_mining_tick` + `_mining_loop` (§3.2/§3.3). Imports the existing trigger; no isolation-guard edits. (AC-1, AC-3, AC-4, AC-6)
- [x] **T-2** — Wire `_per_user_mining_lifespan` into `app.py`, gated on `OH_MEMPALACE_AUTOMINE_ENABLED` (default off). (AC-1, AC-2)
- [x] **T-3** — Best-effort session-end hook via `mine_on_session_end` IF reachable from the overlay; else documented `[DEFERRED — upstream hook]`. (AC-5)
- [x] **T-4** — Add `test_per_user_mining_loop.py` (enumeration, gate truth table, isolation regression, no-raise, cancellation). (AC-6, AC-7)
- [x] **T-5** — Confirm existing `test_per_user_mining.py` stays green + `flutter analyze` clean. (AC-7)
- [x] **T-6** — Add `OH_MEMPALACE_AUTOMINE_*` env keys to `apply_knowledge_health_env.sh`. (AC-8)
- [x] **T-7** — Document §5.2 rebuild/deploy commands verbatim from runbook §2.5; run the deploy IF §5.4 preconditions met, else `[DEFERRED — needs human deploy]`. (AC-8)
- [x] **T-8** — Post-deploy verification via host diagnostics (journal + per-user container log) + Knowledge Health card goes fresh; if deploy deferred, record the verification steps to run after the human deploys. (AC-8)
- [x] **T-9** — Sentinel review of the full diff (lifespan wiring + loop module + tests); triage findings; record verdicts. (quality gate)
- [x] FOLLOW-UP: harden `_mining_tick` no-raise contract — wrap `_enumerate_user_safe_ids(settings_dir)` in try/except so a settings-dir resolution/enumeration failure returns `[]` (logged) instead of propagating to direct callers (Sentinel run l8qui5xj7dcfv61i2dikvyc8 finding ac8wjhr, medium; production path already safe via `_mining_loop`'s handler). See `per_user_mining_loop.py:_mining_tick`.
- [x] **T-10** — Write a `/docs` summary (`MEMPALACE_AUTOMINE_LIFECYCLE_WIRING.md`) capturing intended architecture, the orphaned-trigger root cause, the lifespan fix, and per-user isolation, per the project-docs-generation rule.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
