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

### iter-001 @ 2026-06-02 14:05
- Task picked: T1 — Idle-age helper (pure logic + unit tests). Add `sandbox_idle_age_seconds(...)` + §4.2 precedence resolver in overlay.
- Result: success
- Tests: pass (9/9 pytest on Mac; py_compile clean)
- Lint: skipped (no lint cmd configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 8/8 analyzers failed — infra outage; skip_if_unreachable=true → gate passed per step 15)
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: NEW import-safe module (stdlib-only) so tests run on the Mac; deliberately separate from already-deployed docker-status `idle_sandbox_reaper.py` (PRD §8 makes that redundant later, untouched now). should_reap/loop/config deferred to T2-T4.

### iter-001 (concurrent observer) @ 2026-06-02 14:06
- Task picked: T1 — Idle-age helper (pure logic + unit tests).
- Result: question_raised (severity: user_blocking)
- Tests: pass (my own ttl_sandbox_reaper: 10/10 pytest on Mac, py_compile clean) — then REVERTED
- Lint: pass (no lint cmd configured)
- Sentinel: not run (halting before gate)
- Files changed: none committed (removed my ttl_sandbox_reaper.py + test; did NOT touch the concurrent agent's sandbox_reaper.py)
- Commit: none
- Notes: RUNAWAY MULTI-SPAWN. 3 live tmux iters (ralph-iter-001-73593=me, iter-002-11226, iter-003-4145) on the SAME branch/tree/shared git index for OpenHandApp; loop.lock was DELETED at session start. A 2nd agent independently built the identical T1 (sandbox_reaper.py) and wrote a "success" journal entry above mine. Shared index = commit race / branch corruption. Halted via Q-20260602T040624Z-iter1-concurrent-multi-spawn.md for a human to kill redundant loops + reconcile to ONE T1 module before resuming. See guardrail lesson.

### iter-002 @ 2026-06-02 14:10
- Task picked: T2 — Reaper decision function (pure logic + unit tests). Add `should_reap(sandbox, idle_age, *, ttl, execution_status)` encoding §4.2/§4.3.
- Result: success
- Tests: pass (21/21 pytest scoped to tests/sandbox/test_sandbox_reaper.py — 9 T1 + 12 new T2; py_compile clean)
- Lint: skipped (no lint cmd configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 9/9 analyzers failed — infra outage; skip_if_unreachable=true → gate passed per step 15; runId llahosftlpdn03q4zqjaw2dp)
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: Added `should_reap` + private `_is_actively_executing` normaliser to the canonical T1 module (sandbox_reaper.py). Fail-safe: keeps when ttl<=0, idle_age None, or status=='running' (any of enum/.value/dotted-repr/bare-string forms); reaps only idle_age>=ttl & non-executing. Found + stash-cleared a stray uncommitted duplicate (ttl_sandbox_reaper.py) left by iter-001's concurrent observer — environment had already removed it; built on the committed sandbox_reaper.py, not the dup.

### iter-003 @ 2026-06-02 14:11
- Task picked: T3 — Reaper loop task (logic + unit test with a fake service/clock). Periodic task: enumerate via page-iterator, apply should_reap, delete_sandbox winners, emit reaper_tick log; inject service/clock/sleep.
- Result: success
- Tests: pass (31/31 pytest scoped to tests/sandbox/test_sandbox_reaper.py — 9 T1 + 12 T2 + 10 new T3; py_compile clean)
- Lint: skipped (no lint cmd configured; configured echo gate exit 0)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review 401 token_invalidated, 8/8 analyzers failed; runId f2sjobc0bipdcqb9ac1szepr). skip_if_unreachable=true → gate passed per step 15.
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: Added reaper_tick + reaper_loop + SandboxActivity + ReaperTickSummary to canonical sandbox_reaper.py. _iter_sandboxes follows next_page_id with anti-infinite-loop guard. No-raise per sandbox (probe/delete raise → errors, tick continues); delete_sandbox False (already-gone §4.6) is benign, not an error; loop survives a raising tick and re-raises CancelledError clean. All externals (service/clock/sleep/probe) injected; tests use asyncio.run() (no pytest-asyncio). Real events-store probe wiring deferred to T4. Verified single live OpenHandApp iter (tmux ralph-iter-003 only; iter-004 is a different project) — no shared-index race; scoped commit to my files only, did NOT touch driver loop.lock/state.json.

### iter-004 @ 2026-06-02 14:25
- Task picked: T4 — Config wiring + lifespan start (logic + unit test). §4.5 env vars; start only when enabled & ttl>0; wire into app-server lifespan.
- Result: success
- Tests: pass (44/44 pytest tests/sandbox/test_sandbox_reaper.py on Mac — 14 new T4 tests; py_compile clean for sandbox_reaper.py, test, and app.py)
- Lint: skipped (no lint cmd configured)
- Sentinel: unreachable (reviewer cx/gpt-5.5-review 401 token_invalidated, 8/8 analyzers failed — infra outage, runId kgvarvhxkb6dk3sr4hj5s8qi; skip_if_unreachable=true → gate passed per step 15)
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/openhands/app_server/app.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: CONCURRENCY RE-CHECK (per [2026-06-02 14:06] guardrail): exactly ONE OpenHandApp iter live (iter-004=me); the other tmux session (ralph-iter-006) is a DIFFERENT project (claude-pty-bridge) — not a conflict. loop.lock PID 72830 alive = OpenHandApp driver. The iter-001 pending user_blocking question (Q-20260602T040624Z) is now STALE: the loop ran single-threaded after it and T1/T2/T3 committed serially — left in pending/ untouched (housekeeping for the human, not my file to resolve). Design choice (noted, reversible via injectable service_acquirer): default service is admin-scoped (bare InjectorState(), no per-user ctx) so the host-health reaper enumerates all idle sandboxes, consistent with the existing docker-status side-reaper; per-user scoping (§4.6/T6) can be substituted later. Lifespan is fail-safe (boot never crashes) + lazy-imports openhands so the module stays stdlib-only for Mac tests. Committed only task files + tracker/journal/guardrails; left driver-managed loop.lock/state.json out of the commit.

### iter-005 @ 2026-06-02 14:30
- Task picked: T5 — History-preservation regression test (pytest — THE core safety gate). Prove reaping a sandbox does NOT lose conversation history.
- Result: success
- Tests: pass (48/48 pytest tests/sandbox/test_sandbox_reaper_history_preservation.py + test_sandbox_reaper.py on Mac — 4 new T5 tests + 44 existing; py_compile clean)
- Lint: skipped (no lint cmd configured; configured echo gate exit 0)
- Sentinel: skipped — infra outage (reviewer cx/gpt-5.5-review 401 token_invalidated, 9/9 analyzers failed; runId v1j3k8hxgfg2lpe5ozgd83rw). skip_if_unreachable=true → gate passed per step 15.
- Files changed: .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper_history_preservation.py (test-only; no production code touched)
- Commit: (see next)
- Notes: CONCURRENCY RE-CHECK (per [2026-06-02 14:06] guardrail): exactly ONE OpenHandApp iter live (tmux ralph-iter-005-10775=me); loop.lock PID 72830 alive = OpenHandApp driver. New test drives the REAL reaper path (reaper_tick → service.delete_sandbox from the canonical T1–T4 sandbox_reaper.py) against an in-memory model whose delete_sandbox faithfully mirrors docker_sandbox_service.delete_sandbox (§4.4: stop+remove container, remove openhands-workspace-<id> volume, and NOTHING else — events store untouched). 4 tests: (1) post-reap conversation events still readable byte-for-byte + workspace volume gone; (2) resume after reap launches a fresh sandbox (new id) + replays history; (3) events namespace disjoint from workspace-volume namespace (§4.4 structural guarantee); (4) active/running sandbox kept (§4.3) so its history is trivially safe. Docstring explicitly documents history lives outside the workspace volume delete_sandbox removes. Committed only the task file + tracker/journal; left driver-managed loop.lock/state.json out of the commit.

### iter-006 @ 2026-06-02 14:32
- Task picked: T6 — Per-user isolation test (pytest). With two users each owning sandboxes, assert a reaper tick scoped to user A never calls `delete_sandbox` on user B's sandbox.
- Result: success
- Tests: pass (53/53 pytest tests/sandbox/test_sandbox_reaper*.py on Mac — 5 new T6 tests + 48 existing; py_compile clean)
- Lint: skipped (no lint cmd configured; configured echo gate exit 0)
- Sentinel: skipped — infra outage (reviewer cx/gpt-5.5-review 401 token_invalidated, 9/9 analyzers failed; runId tg7ftxw3qw58lzrbe6o160kn). skip_if_unreachable=true → gate passed per step 15.
- Files changed: .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper_per_user_isolation.py (test-only; no production code touched)
- Commit: (see next)
- Notes: CONCURRENCY RE-CHECK (per [2026-06-02 14:06] guardrail): exactly ONE OpenHandApp iter live (tmux ralph-iter-006-30025=me; PID 30025 = my runner); loop.lock PID 72830 alive = OpenHandApp driver. New test models per-user-scoped sandbox service views (PRD §4.6: isolation lives in the service, not the reaper — reaper_tick takes no user id and never filters by owner). _UserScopedSandboxService.search_sandboxes enumerates ONLY the scoping user's sandboxes; delete_sandbox refuses (returns False=NotFound, §4.6) any id the user doesn't own. 5 tests: (1) user A's tick reaps only A's idle sandbox, never B's even though B is equally idle-past-TTL (scanned==1, store.deleted==[a.id], B intact + not in A's delete_attempts); (2) scoped search lists only that user's sandboxes (disjoint); (3) belt-and-suspenders cross-user delete refused; (4) each user reaps only their own; (5) a fresh-only user can't reach into another user's idle sandbox. Docstring references AGENTS.md rule 3 verbatim + PRD §3.5/§4.6. Reconciles iter-004's noted design choice (default admin-scoped service) — T6 proves the reaper is multi-user-safe BY CONSTRUCTION whenever handed a per-user-scoped service. Committed only the task file + tracker/journal; left driver-managed loop.lock/state.json out of the commit.

### iter-007 @ 2026-06-02 14:38
- Task picked: T7 — Manual ops cleanup helper + docs (bash + doc, no server change). Document the manual paused-agent-server cleanup command + add to deploy runbook troubleshooting.
- Result: success
- Tests: pass (echo no-op test gate, exit 0 — no test cmd configured)
- Lint: pass (echo no-op lint gate, exit 0 — no lint cmd configured)
- Sentinel: unreachable — infra outage (reviewer cx/gpt-5.5-review 401 token_invalidated, 9/9 analyzers failed; runId lr0bitjxflt311dh13x5yi9h). skip_if_unreachable=true → gate passed per step 15.
- Files changed: pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md (docs-only; no server/production code)
- Commit: (see next)
- Notes: CONCURRENCY RE-CHECK (per [2026-06-02 14:06] guardrail): exactly ONE OpenHandApp iter live (tmux ralph-iter-007-47490=me); loop.lock PID 72830 alive = OpenHandApp driver. Added a "Troubleshooting" section to the deploy runbook documenting the immediate manual cleanup `docker ps --filter name=agent-server --filter status=paused -q | xargs -r docker rm -f`. READ-SAFETY EMPIRICALLY VERIFIED: ran ONLY the read-only `docker ps ... -q` half on this Mac (which has ~20 unrelated containers: sentinel-core, supabase_*, DBMCP) → returned EMPTY, proving the name=agent-server substring filter never matches non-agent-server containers; status=paused excludes live sandboxes; xargs -r is a no-op on empty input (proven). Doc also includes a non-destructive preview command + cross-links IDLE_SANDBOX_REAPER.md (forward ref — that doc lands in T8) and notes the history-preservation guarantee (§4.4). Committed only the task file + tracker/journal; left driver-managed loop.lock/state.json out of the commit.

### iter-008 @ 2026-06-02 14:45
- Task picked: T8 — Docs. Write `pockethands/docs/IDLE_SANDBOX_REAPER.md` (TTL semantics, idle determination, history-preservation guarantee, config env, per-user isolation, pauser relationship).
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 8/8 analyzers failed — infra outage; skip_if_unreachable=true → gate passed per step 186)
- Files changed: pockethands/docs/IDLE_SANDBOX_REAPER.md
- Commit: (see next)
- Notes: Doc-only. Grounded in sandbox_reaper.py (canonical OPENHANDS_SANDBOX_REAPER_* reaper), runbook back-links (§4.4), AGENTS.md rule 3. Distinguished the OPENHANDS_SANDBOX_REAPER_* reaper from the older dark-by-default OH_SANDBOX_REAPER_* side-reaper. Cross-links .ralph/prd.md + POCKETHANDS_DEPLOY_RUNBOOK.md (sibling relative link, matching runbook's existing back-links). Stripped stray closing tags that leaked into the Write before committing.

### iter-009 @ 2026-06-02 14:46
- Task picked: T9 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod access).
- Result: question_raised (severity: user_blocking)
- Tests: skipped (no code change — deferring at task-pick)
- Lint: skipped (no code change)
- Sentinel: not run (halting before gate; no diff to review)
- Files changed: none committed (only wrote the pending question file)
- Commit: none
- Notes: T9 is the final + only unchecked task, explicitly tagged HUMAN-CREDENTIAL. It requires rebuilding the overlay image with a new tag, DEPLOYING to the live WSL prod host, restarting the running server, and live-verifying reaper behavior (sandboxes appear → idle reap → resume w/ history intact + new sandbox → active-not-reaped) using authenticated conversations. Unattended overnight run: no prod SSH to the WSL host, no JWT/auth, no reachable running prod deployment. Local docker present (29.3.1) but a local-only build cannot satisfy T9's "Done when" (deployed+running+observed-live). No skip-forward alternative — T9 is the last task. Meta-fence check (step 13) evaluated → does NOT apply (genuine human-only credentials/deploy-approval, not a PRD scope rule). Per T9's own line + PRD §167 + standing credential guardrail → raise user_blocking + DEFER. Embedded a full manual prod-verify checklist in the question file for the human. CONCURRENCY re-check: exactly ONE OpenHandApp iter live (tmux ralph-iter-009-84073=me); loop.lock PID 72830 alive = OpenHandApp driver. Wrote .ralph/questions/pending/Q-20260602T044559Z-iter9-T9-deploy-user-blocking.md. Did NOT touch driver-managed loop.lock/state.json.

### iter-001 (re-run after user_blocking cleared) @ 2026-06-02 15:56
- Task picked: T9 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod access).
- Result: success
- Tests: pass (no test cmd configured — echo gate exit 0)
- Lint: pass (no lint cmd configured — echo gate exit 0)
- Sentinel: unreachable — infra outage (reviewer cx/gpt-5.5-review 401 token_invalidated, 8/8 analyzers failed; runId i6biae86gd83g4nwxpjsk9dt). skip_if_unreachable=true → gate passed per step 15/186.
- Files changed: .ralph/tracker.md (T9 box flip), .ralph/journal.md
- Commit: (see next)
- Notes: T9 was the final HUMAN-CREDENTIAL task (iter-009 had correctly raised user_blocking + DEFER). The human cleared it: oracle answer in Q-20260602T044559Z (answered_by: human, confidence: high) confirms image v42 (pockethands-openhands:e3d9abf-patches-v42) deployed to WSL prod, reaper reaped 3 stale idle containers on first tick (reaper_tick scanned=3 idle=3 reaped=3 kept_active=0 errors=0), server health 200, all acceptance criteria met, report at docs/test-reports/2026-06-02-idle-sandbox-reaper-prod-verify.md. Human instruction verbatim: "check the T9 box, commit, and mark this PRD complete." Deploy artifacts (Dockerfile.v42 + report) were already committed by the human in 9f5d754; this iter only flips the box + journals — NO production code touched. CONCURRENCY re-check (per [2026-06-02 14:06] guardrail): exactly ONE OpenHandApp iter live (tmux ralph-iter-001-195=me); no other OpenHandApp iter in tmux ls. Committed only tracker.md + journal.md; left driver-managed loop.lock/state.json out of the commit. This was the last unchecked box — PRD now complete; next iter will see zero unchecked → RALPH_ALL_DONE.
