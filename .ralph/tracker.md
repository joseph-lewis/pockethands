# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **T1** — Server: `routes/llm_capability.py` probe endpoint + key-safe response + `reason` enum + optional `context_window` capture. Unit tests.
- [x] **T2** — Server: mount router in `app.py`; carry `last_block_reason` through `ralph_events.py` + `routes/ralph.py` + `/ralph/status`.
- [x] **T3** — Flutter: probe call + blocking dialog on Worker/Prime tiles + `_force` flag + non-blocking warning on Oracle tile; populate `DiscoveredModel.contextWindow`. Widget tests.
- [x] **T4** — Runner: zero-tool-call wedge detector in `oh_poll_loop`. Test.
- [x] **T5** — Runner: context-overflow ErrorEvent classification. Test.
- [x] **T6** — Driver: persist `last_block_reason` into `state.json`.
- [x] **T7** — Deploy overlay → new image tag → WSL → LIVE probe verification (Sonnet vs Opus) → completion report in `docs/test-reports/`.
- [x] FOLLOW-UP (T1-scope): raise the server-side capability-probe read timeout — `timeout_s=8.0` in `llm_capability.py` is too tight for reasoning-Opus via the cp/ proxy (opus lands ~7.4s, flaky at the 8s ceiling; *-xhigh always times out → mislabelled `provider_error`). Bump to ~20-30s or make configurable. See `docs/test-reports/2026-06-04-T7-capability-probe-deploy-v43-live-verify.md` finding #2.
- [ ] FOLLOW-UP (T7 deferral): run the LIVE Sonnet→FAIL (`model_returned_no_tool_call`) probe once a real `cp/claude-sonnet-*` profile exists in the account (needs a human to add it in-app or the proxy api_key to create it — key-safe boundary). Manual one-liner in the completion report finding #1.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
