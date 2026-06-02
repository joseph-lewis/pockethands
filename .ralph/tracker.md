# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T1 — Idle-age helper (pure logic + unit tests). Add `sandbox_idle_age_seconds(sandbox, *, last_event_ts=None, now=None)` (and a small resolver for the §4.2 precedence) in an overlay module under `.pockethands-patches/v0/openhands/app_server/sandbox/` (alongside upstream, not overriding it, unless the reaper is cleanly addable to the service). **Done when:** unit tests cover all three precedence branches (event ts → docker state ts → created_at) with injected timestamps; `py_compile` + pytest pass.
- [x] T2 — Reaper decision function (pure logic + unit tests). Add `should_reap(sandbox, idle_age, *, ttl, execution_status)` returning bool, encoding §4.2/§4.3 (reap iff idle_age ≥ ttl AND not actively executing). **Done when:** tests cover: idle past TTL → reap; idle under TTL → keep; execution_status running → keep regardless of age; ttl ≤ 0 → never reap. `py_compile` + pytest.
- [ ] T3 — Reaper loop task (logic + unit test with a fake service/clock). Add the periodic task: enumerate via the sandbox service page-iterator, apply `should_reap`, call `delete_sandbox` on winners, emit the `reaper_tick: scanned=… idle=… reaped=… kept_active=… errors=…` log. Inject the service + clock + sleep so the loop is testable without Docker or real time. **Done when:** a unit test with a fake service (mix of fresh / idle / actively-running sandboxes) asserts ONLY the idle, non-active ones get `delete_sandbox`, the tick summary counts are correct, and a `delete_sandbox` raising is counted as an error without aborting the tick. `py_compile`+pytest.
- [ ] T4 — Config wiring + lifespan start (logic + unit test). Read the §4.5 env vars at startup; start the task only when `enabled` and `ttl > 0`. Wire into the app-server lifespan next to the existing background tasks. **Done when:** a test asserts the task is started with enabled+valid ttl, NOT started when disabled or ttl≤0 (with a warning), and the interval/ttl are honored. `py_compile` + pytest.
- [ ] T5 — History-preservation regression test (pytest — THE core safety gate). Prove that reaping a sandbox does NOT lose conversation history: create a conversation with persisted events, reap its sandbox via the reaper path, then assert the events are still readable from the events store AND a resume path would start a NEW sandbox (not require the old one). **Done when:** the test passes and explicitly documents that history lives outside the workspace volume that `delete_sandbox` removes (§4.4).
- [ ] T6 — Per-user isolation test (pytest). With two users each owning sandboxes, assert a reaper tick scoped to user A never calls `delete_sandbox` on user B's sandbox. **Done when:** the test passes and references AGENTS.md rule 3.
- [ ] T7 — Manual ops cleanup helper + docs (bash + doc, no server change). Document the immediate manual cleanup (`docker ps --filter name=agent-server --filter status=paused -q | xargs -r docker rm -f`) and add it to the deploy runbook's troubleshooting section so an operator can clear a backlog before the reaper is deployed. **Done when:** the runbook section exists; the command is verified read-safe (only removes agent-server containers).
- [ ] T8 — Docs. Write `pockethands/docs/IDLE_SANDBOX_REAPER.md` documenting the reaper (TTL semantics, idle determination, the history-preservation guarantee, config env vars, per-user isolation, relationship to the count-based pauser). **Done when:** the doc exists and cross-links this PRD + the deploy runbook.
- [ ] T9 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod access). Rebuild the overlay image per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (new tag, never reuse), deploy, restart. Verify: (a) start a couple of conversations → sandboxes appear; (b) leave them idle > TTL (or set a short test TTL via env) → confirm the reaper logs a tick and the idle containers are GONE (`docker ps`); (c) re-open one of the reaped conversations → it resumes, history intact, a NEW sandbox container is launched; (d) confirm a currently-active build is NOT reaped mid-run. **Done when:** image deployed + running, reaper observed removing idle containers, history + resume verified, active-sandbox-not-reaped verified, report saved to `docs/test-reports/`. If prod access/JWT unavailable unattended, raise `user_blocking` + DEFER.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
