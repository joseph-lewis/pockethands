# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] (T1) Document + assert INV-1..INV-6 (the single-spine invariants, §2): add `test_autopilot_shared_spine.py` with call-graph assertions that each loop-start entry path reaches `_spawn_loop`, each synthesis path reaches `synthesize_prd_markdown`, and each lifecycle push reaches `send_ralph_event`. A path that forks fails the test.
- [x] (T2) SM-1 baseline smoke test: app `/synthesize` vague message → checkbox PRD + `_spawn_loop` + owner registered + Autopilot-labelled completion push. (Asserts the existing path end-to-end as the comparison baseline.)
- [x] (T3) SM-2 app auto-fire smoke test (Flutter): a ≥0.90-confidence send drives the SAME shared synthesize/spawn API (not a separate path) + the Undo snackbar gate fires.
- [ ] (T4) SM-5 oracle-parity + SM-7 isolation tests: identical in-loop question resolves through the same oracle path; a user-A loop never pushes to / lists for user B (RED-on-leak).
- [ ] (T5) Fix 5.1 — notification base titles to "Autopilot" vocabulary (keep `RALPH_KINDS`/`source` wire keys unchanged); test asserts rendered title says "Autopilot", not "Ralph".
- [ ] (T6) Fix 5.2 — `/synthesize` surfaces synthesis-time clarifying questions as `asked_questions:True` + a question payload when the model asks, preserving the never-5xx + always-runnable-fallback contract; tests for vague→question and clear→PRD.
- [ ] (T6b) Ask-eagerly default (§5.2): lower the synthesis ask-threshold prompt to "ask whenever genuinely unsure (1–4 questions)", gated behind `ralph_mode_ask_if_ambiguous` (default = eager); test asserts a mildly-ambiguous message now asks, a fully-specified one does not, and flag-off restores material-only.
- [ ] (T6c) Distinct labelled notifications (§5.3): add the `ralph_synth_question` push kind (emoji ❓, via the shared `send_ralph_event`/`PushDispatcher`, `autopilot:"true"`) for synthesis-time questions on detached/server-side paths; test asserts all four kinds (synth-question / in-loop-question / halted / finished) render distinct "Autopilot"-labelled titles and `ralph_synth_question` does NOT double-fire when the app is showing the question card inline.
- [ ] (T7) SM-3 IDE-launch equivalence test (`skip`-with-TODO until Remote-Autopilot-Launch lands): `/notify/launch` reaches the SAME `_spawn_loop`; loop is equivalent to an app loop for the same user except `origin`. Comment names the unblocking PRD.
- [ ] (T8) SM-4 cross-path equivalence test (`skip`-with-TODO): same user + task via app and IDE produce identical runner kind/model/capability set (modulo origin label).
- [ ] (T9) SM-6 + G-DW1..G-DW3 Dynamic-Workflows inheritance tests (`skip`-with-TODO until Dynamic-Workflows lands): a loop iteration from BOTH app and IDE paths can call a stubbed `run_workflow` and continue; the DW microagent rule is loaded for an IDE-launched loop. Comment names the unblocking PRD.
- [ ] (T10) Docs: update `GOCODE_FEATURE_CATALOG.md` to note the shared-spine guarantee + smoke-test coverage; write a `/docs` summary mapping every entry path → the shared spine, for future maintainers ("if you change the loop, here's everything it affects").
- [ ] `flutter analyze` clean; server `pytest` (new spine + smoke tests) green; the `skip` tests are correctly skipped (not failing); Sentinel pass; isolation tests RED-on-leak and currently green.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
