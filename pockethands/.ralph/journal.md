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

### iter-047 @ 2026-06-06 18:40
- Task picked: (T1) Document + assert INV-1..INV-6 (single-spine invariants, §2)
- Result: success
- Tests: pass (12 passed — tests/ralph/test_autopilot_shared_spine.py)
- Lint: pass (ruff clean; flutter analyze "No issues found" — zero Dart touched)
- Sentinel: skipped (transient 429 rate-limit on all 8 analyzer modules; verdict pass, 0 findings; treated as unreachable per skip_if_unreachable=true)
- Files changed: .pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py
- Commit: (this commit)
- Notes: Pre-existing unrelated change (docs/POCKETHANDS_APK_RUNTIME_CRASH_SELFHEAL_PRD_2026-06-06.md) stashed at iter start and restored after commit. INV-4/5/6 documented + delegated to T4/T8/T9.

### iter-048 @ 2026-06-06 18:50
- Task picked: (T2) SM-1 baseline smoke test — app /synthesize end-to-end
- Result: success
- Tests: pass (15 passed — tests/ralph/test_autopilot_shared_spine.py; +3 SM-1, run under .venv-ralph with fastapi+sqlalchemy)
- Lint: pass (ruff clean on touched file; flutter analyze "No issues found" — zero Dart touched)
- Sentinel: skipped (transient 429 rate-limit on all 10/10 analyzer modules, runId nligk0dr99l0vss3639qh75l; verdict pass, 0 findings; treated as unreachable per skip_if_unreachable=true)
- Files changed: .pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py
- Commit: (this commit)
- Notes: SM-1 drives the REAL _spawn_loop (not a T1 spy) so owner.json is written on disk, tying synthesize→spawn→owner→/notify→Autopilot-labelled completion title. Seam stubbed to None → deterministic fallback checkbox PRD. KNOWN pre-existing (NOT mine): 9 failures in test_ralph_synthesize.py + test_ralph_notify.py whose own _FakeDispatcher fakes predate the data_extra kwarg send_ralph_event now passes — out of scope for T2; candidate follow-up to refresh those fakes.

### iter-049 @ 2026-06-06 18:55
- Task picked: (T3) SM-2 app auto-fire smoke test (Flutter)
- Result: success
- Tests: pass (2 passed — test/features/conversations/sm2_autopilot_auto_fire_test.dart, --timeout=60s; scoped per long-running-hazard rule #6, additive test-only change)
- Lint: pass (flutter analyze "No issues found" — whole project)
- Sentinel: pass/skipped (first run failed ANALYZER_NO_REPO_ACCESS — diff prefix was pockethands/ but repoPath is the pockethands subdir; retried with --relative diff, runId lnpssmjd6o1iejxcfszog1ek → verdict pass but 11/11 analyzer modules hit transient 429 rate-limit → non-blocking pass-through, 0 findings; treated as unreachable per skip_if_unreachable=true)
- Files changed: test/features/conversations/sm2_autopilot_auto_fire_test.dart
- Commit: (this commit)
- Notes: SM-2 boots the real GoCodeApp at the chat route (harness mirrors chat_chrome_loop_active_test.dart) and drives the REAL _send. High-confidence msg ("...e2e...overnight...playwright...") trips ≥2 heuristic signals → autopilotAuto, skipLlm (no classifier net). Asserts auto-fire reaches the SAME RalphApi.synthesize the /synthesize baseline uses (spy records the call w/ raw msg + conv id, not a separate spawn path) AND the §3.3 Undo snackbar fires only when the loop actually started (askedQuestions=true → no Undo). KNOWN stray (NOT mine, appeared mid-iter): untracked docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md at git root — left untracked, committed only my test file by path.

### iter-050 @ 2026-06-06 19:05
- Task picked: (T4) SM-5 oracle-parity + SM-7 isolation tests
- Result: success
- Tests: pass (22 passed — tests/ralph/test_autopilot_shared_spine.py; +7 new SM-5/SM-7, under .venv-ralph with fastapi+sqlalchemy)
- Lint: pass (ruff clean on touched file; flutter analyze "No issues found" — zero Dart touched)
- Sentinel: pass/skipped (1st run ANALYZER_NO_REPO_ACCESS — file is at repo root .pockethands-patches/, outside the pockethands/ repoPath; retried with repoPath=repo root, runId daaoc26jgs21px4iw6fjtmi7 → verdict pass but 10/10 analyzer modules hit transient 429 rate-limit → non-blocking pass-through, 0 findings; treated as unreachable per skip_if_unreachable=true)
- Files changed: .pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py
- Commit: (this commit)
- Notes: SM-5 proves INV-4 oracle parity refactor-robustly — (a) static signature guard that engine.predict takes NO entry-path input (origin/ide/runner_kind/source/...) so a future per-path input can't fork resolution; (b) drives REAL engine.predict for the same user via app vs IDE owner markers over a warm 6-decision store → byte-identical predicted/confidence/nearest_refs/meta; (c) cold-start escalate (would_autoanswer False at DEFAULT_THRESHOLD, conf≤COLD_START_CEILING) identical across paths. SM-3 IDE path modelled by owner-marker shape (the point: shape is irrelevant). SM-7 RED-on-leak: /active (B never sees A's app+IDE loops), /notify (B→A 403 not_project_owner + spy proves send_ralph_event never reached; A→A owner push reaches sender w/ user_id==owner), oracle store isolation in loop context. Helpers mirror test_ralph_active.py + tests/oracle/conftest.py. KNOWN stray (NOT mine): untracked docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md at git root — left untracked, committed only my test file by path.

### iter-051 @ 2026-06-06 19:10
- Task picked: (T5) Fix 5.1 — notification base titles to "Autopilot" vocabulary
- Result: success
- Tests: pass (34 passed — tests/ralph/test_autopilot_shared_spine.py + tests/push/test_ralph_events.py under .venv-ralph; +2 new §5.1 tests)
- Lint: pass (ruff clean on touched .py; flutter analyze "No issues found" — zero Dart touched)
- Sentinel: skipped (8/8 analyzer modules hit transient 429 usage-limit, runId hcojdox7iim54i6x2tcqq1wu; verdict pass, 0 findings; treated as unreachable per skip_if_unreachable=true)
- Files changed: .pockethands-patches/v0/openhands/server/push/ralph_events.py, .pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py
- Commit: (this commit)
- Notes: Changed only the four _DEFAULT_TITLES base strings to Autopilot vocab (question→"Autopilot needs your input", halted→"Autopilot paused", completed→"Autopilot finished", advanced→"Autopilot queue advanced"). RALPH_KINDS wire keys + {source:"gocode",autopilot:"true"} payload tag deliberately UNCHANGED. Verified by grep no other test/code asserts the old "Ralph …" strings (legacy services/ralph_push.py has its own '📋 Ralph queue advanced' — superseded CLI, out of scope). Two additive tests: rendered-title-via-_title_and_body says Autopilot/not-Ralph for every kind + verbatim copy; wire-keys-unchanged guard.

### iter-052 @ 2026-06-06 19:18
- Task picked: (T6) Fix 5.2 — /synthesize surfaces synthesis-time clarifying questions as asked_questions:True
- Result: success
- Tests: pass (5 new T6 tests pass scoped; full file 17 passed / 5 failed where the 5 are PRE-EXISTING _FakeSupervisor-missing-projects_root AttributeErrors, identical to the pre-change baseline — NOT mine, doc'd by iter-048)
- Lint: pass (ruff clean on both touched .py; flutter analyze "No issues found" — zero Dart touched)
- Sentinel: pass/skipped (runId k5s9kl5is953bq894qpljohc; verdict pass, 0 findings, but 8/8 analyzer modules hit transient 429 usage-limit → non-blocking pass-through, treated as unreachable per skip_if_unreachable=true)
- Files changed: .pockethands-patches/v0/openhands/server/routes/ralph.py, .pockethands-patches/v0/tests/ralph/test_ralph_synthesize.py
- Commit: (this commit)
- Notes: /synthesize now detects a fenced `pockethands-question` block in the synthesis reply and returns asked_questions:True + a structured `question` payload WITHOUT starting a loop (user answers first, follow-up /synthesize builds the PRD). Reused the EXISTING hardened text-fallback parser (parse_fallback_question) — INV-3/§4 one question schema for every surface, no new parsing. New helper _detect_synthesis_question(text, conv_id): valid block→round, malformed→None (caught FallbackQuestionParseError, logged WARNING, degrades to PRD/fallback) so the §7 never-5xx + always-runnable contract holds. Guard is conservative: only intercepts when a VALID block AND no `- [ ]` tasks present. Existing success return now also carries question:None for a uniform contract. T6b (eager-ask prompt + ralph_mode_ask_if_ambiguous flag) and T6c (ralph_synth_question push kind) are SEPARATE later tasks — not touched.

### iter-054 @ 2026-06-06 19:40
- Task picked: (T6b) Ask-eagerly default (§5.2) — eager synthesis ask-threshold gated behind ralph_mode_ask_if_ambiguous
- Result: success
- Tests: pass (21 passed — tests/ralph/test_ralph_synthesize.py under .venv-ralph; +4 net-new T6b tests + 2 modified assertions. The 5 failing are PRE-EXISTING _FakeSupervisor-missing-projects_root errors, verified identical on the pre-change baseline via stash: before=5 failed/17 passed, after=same 5 failed/21 passed)
- Lint: pass (flutter analyze "No issues found" — zero Dart touched; ruff clean on all 3 touched .py)
- Sentinel: pass/skipped (runId bgjfdbp7j1lnigg7foja0kuw; verdict pass, 0 findings, but 11/11 analyzer modules hit transient 429 usage-limit → non-blocking pass-through, treated as unreachable per skip_if_unreachable=true. 1st run hit ANALYZER_NO_REPO_ACCESS because the abbreviated diff parsed to 1 file outside the pockethands subdir; retried w/ repoPath=repo root + explicit changedFiles + real diff → read OK)
- Files changed: .pockethands-patches/v0/openhands/server/routes/ralph.py, .../ralph_synthesis.py, .../ralph_synthesis_prompt.md, .../tests/ralph/test_ralph_synthesize.py, pockethands/.openhands/microagents/ralph_synthesis.md
- Commit: (this commit)
- Notes: Wired the previously prompt-only flag through to runtime. build_synthesis_messages(ask_if_ambiguous=True default) returns SYNTHESIS_SYSTEM_PROMPT verbatim (eager); False appends _MATERIAL_ONLY_ASK_OVERRIDE — switching modes needs no code/asset change. New _ralph_mode_ask_if_ambiguous(user_id) reader mirrors _ralph_mode_default_runner_kind (same per-user settings.json/agent_settings blob + traversal guard); default True; non-bool/missing/unreadable→eager. /synthesize threads the resolved bool into the seam. SEMANTIC CHANGE per PRD §5.2: flag false formerly meant "NEVER ask" (FRONTLOADED/RALPH_MODE PRDs); now means "material-only". Grep confirmed the flag had NO runtime consumer before (prompt text + tests only), so nothing relied on the old "never" semantics. Prompt asset + microagent kept in sync (header says they must). Never-5xx + always-runnable-fallback contract untouched (only changes how OFTEN a question returns). Default path byte-identical to before, so test_build_synthesis_messages_carry_the_ask_first_contract still green. The behavioral "mildly-ambiguous now asks" assertion is non-deterministic (model seam) so pinned at the deterministic prompt-contract + flag-threading surface, consistent with the existing prompt-contract test pattern.
