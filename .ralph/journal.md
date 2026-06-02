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

### iter-001 @ 2026-06-02 20:14
- Task picked: T1 — Server setting accessor (PRIME_FIELD + read/write_user_oracle_prime_profile wrappers + project_ralph_profiles_get_response)
- Result: success
- Tests: pass (58 passed, 1 pre-existing pydantic skip — tests/settings/test_default_ralph_runner_profile_setting.py)
- Lint: pass (py_compile OK both files; configured lint gate no-op exit 0)
- Sentinel: skipped (infra 401 token_invalidated — reviewer provider auth revoked, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: pending
- Notes: Mirrored ORACLE_FIELD pattern exactly; worker/oracle paths byte-for-byte unchanged. Left driver-owned dirty .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.

### iter-002 @ 2026-06-02 20:18
- Task picked: T2 — Surface prime on GET/PUT settings (pure logic + unit tests)
- Result: success
- Tests: pass (60 passed, 2 pydantic skips — tests/settings/test_default_ralph_runner_profile_setting.py)
- Lint: pass (py_compile OK all 3 files; configured lint gate no-op exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 12/12 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .pockethands-patches/v0/openhands/server/settings/schema.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: pending
- Notes: PUT deep-merge already generic in Settings.update(); T1 already surfaced prime in project_ralph_profiles_get_response(). Remaining gap = explicit prime field on overlay response schema (schema.py UserSettings) + T2 round-trip tests (prime PUT→GET top-level, blank→null, worker+oracle untouched). Left driver-owned .ralph state files unstashed.

### iter-003 @ 2026-06-02 20:24
- Task picked: T3 — Prime resolution + failover config scaffold (script test)
- Result: success
- Tests: pass (new scripts/tests/test_oracle_prime_config_scaffold.sh — PASS=32 FAIL=0; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on ralph_init.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/templates/config.json.tmpl, .cursor/skills/ralph/scripts/ralph_init.sh, .cursor/skills/ralph/scripts/tests/test_oracle_prime_config_scaffold.sh
- Commit: pending
- Notes: Added oracle_prime block + runner/oracle fallback_models:[] to the template; threaded --oracle-prime-model-override through init and resolve oracle_prime.profile_name per §4.5 by reusing already-resolved oh.oracle_profile_name. Did NOT touch this repo's own .ralph/config.json (hard rule + claude-tmux/generic loop has no openhands block — feature inapplicable here); "both config sources" = template file + init-generated per-project config, both verified by the script test. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn.

### iter-004 @ 2026-06-02 20:33
- Task picked: T4 — Spiral detection in the poll loop (bash + script test)
- Result: success
- Tests: pass (new scripts/tests/test_oracle_prime_spiral_detection.sh — PASS=14 FAIL=0; T3 scaffold test still PASS=32 FAIL=0; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on ralph_runner_openhands.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/ralph_runner_openhands.sh, .cursor/skills/ralph/scripts/tests/test_oracle_prime_spiral_detection.sh
- Commit: pending
- Notes: §4.1 in-iter detector — OH_SPIRAL_JQ projects agent ActionEvents to "<id>\001<tool>|<key>" (file→path, shell→cmd[:80], other→stable arg else dropped); oh_spiral_feed folds a fetched events blob into a rolling consecutive-same-sig counter, declares at threshold (default 3, clamped min 2 from oracle_prime.spiral_threshold), resets on a distinct sig, idempotent per event id (poll-overlap guard). Detect+signal only — wired into oh_poll_loop suspended while OH_PRIME_ACTIVE; takeover/handback deferred to T5, so marker/exit behaviour unchanged. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn.

### iter-005 @ 2026-06-02 20:40
- Task picked: T5 — Takeover + handback via switch_profile (bash + script test)
- Result: success
- Tests: pass (new scripts/tests/test_oracle_prime_takeover_handback.sh — PASS=22 FAIL=0; T4 spiral test still PASS=14 FAIL=0; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on ralph_runner_openhands.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/ralph_runner_openhands.sh, .cursor/skills/ralph/scripts/tests/test_oracle_prime_takeover_handback.sh
- Commit: pending
- Notes: §4.2-4.4 in-iter takeover/handback — oh_switch_profile (native switch_profile POST, never a terminal marker), oh_prime_takeover (switch→prime + briefing, suspend detection; switch error degrades to advisory + returns 1), oh_prime_handback (switch→worker + resume briefing + reset), oh_prime_check_handback (parse RALPH_PRIME_HANDBACK: — in-band, not terminal), oh_prime_note_rounds/should_backstop (prime_max_rounds forced handback). Wired into oh_poll_loop; oh_main captures Worker profile NAME before prof→model resolution (switch_profile needs a name) + reads oracle_prime.enabled/profile_name/prime_max_rounds. Disabled-parity gate exists but its dedicated assertions are T6. New payloads jq -nc (compact, single-line wire body). Left driver-owned .ralph state files unstashed — live driver churn.

### iter-006 @ 2026-06-02 20:46
- Task picked: T6 — Disabled / fallback parity (script test)
- Result: success
- Tests: pass (new scripts/tests/test_oracle_prime_disabled_parity.sh — PASS=19 FAIL=0; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on the new test + the unchanged ralph_runner_openhands.sh; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 9/9 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/tests/test_oracle_prime_disabled_parity.sh
- Commit: pending
- Notes: Test-only iter — in-iter disabled-parity production code already shipped in T4/T5 (oh_prime_on_spiral routes to oh_prime_advisory when OH_PRIME_ENABLED!=true OR profile empty/'null'). New curl-double script test asserts §4.4/§4.7 parity: enabled=false / profile-empty / profile-'null' / full-event-feed → advisory only, ZERO switch_profile POSTs, OH_PRIME_ACTIVE stays 0, advisory text byte-for-byte == pre-Prime EXPECT_ADVISORY, tracker reset after advisory. Sanity-contrast (enabled+resolved DOES post switch_profile) keeps the zero-assertions non-vacuous. Forward-stable driver guard: _loop_inner.sh has zero UNGATED loop-level Prime rescue (switch_profile/PRIME_ITER_REASON) today — loop-level rescue lands enabled-gated in T6a/T6b/T6b2. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not task work.

### iter-007 @ 2026-06-02 20:49
- Task picked: T6a — Loop-level spiral detection + threshold + config (bash + script test)
- Result: success
- Tests: pass (new scripts/tests/test_loop_spiral_detection.sh — PASS=24 FAIL=0; siblings still green: disabled-parity PASS=19, config-scaffold PASS=32; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on _loop_inner.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .cursor/skills/ralph/scripts/tests/test_loop_spiral_detection.sh
- Commit: pending
- Notes: §4.6 DETECTION only (rescue dispatch is T6b/T6b2). Added 3 pure fns to _loop_inner.sh behind a RALPH_LOOP_INNER_LIB=1 source seam (mirrors RALPH_OH_RUNNER_LIB): resolve_loop_fail_limit (oracle_prime.loop_fail_limit → loop.same_task_hang_limit fallback → 3), loop_prime_enabled (master kill switch; _common.sh json_get prints Python repr so JSON true→"True" — case-matches truthy), loop_spiral_track (rolling same-task hang/fail tracker, increment-AFTER semantics, declares at 3rd not 2nd, resets on task-change/OK). State lives in globals on purpose — a $(...) subshell call loses the increments (caught + fixed mid-iter; driver calls it directly). Wired after run_one_iter, gated on loop_prime_enabled → byte-for-byte pre-Prime when disabled. Emits a say() signal + sets LOOP_SPIRAL_DECLARED for T6b to consume; NO switch_profile, NO PRIME_ITER_REASON= (disabled-parity guard stays green). loop_fail_limit:3 already in config.json.tmpl from T3; ralph_init.sh generates per-project config from that tmpl, so both sources carry it. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not task work.

### iter-008 @ 2026-06-02 21:05
- Task picked: T6b — Loop-level Prime rescue dispatch (bash + script test)
- Result: success
- Tests: pass (new scripts/tests/test_loop_prime_rescue.sh — PASS=42 FAIL=0; siblings still green: loop-spiral PASS=24, disabled-parity PASS=19, in-iter spiral PASS=14, takeover/handback PASS=22, config-scaffold PASS=32; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on _loop_inner.sh + ralph_runner_openhands.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed, runId jhcynnjmq5xdklbzx2ziwr9v; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .cursor/skills/ralph/scripts/ralph_runner_openhands.sh, .cursor/skills/ralph/scripts/tests/test_loop_prime_rescue.sh
- Commit: pending
- Notes: §4.6 step 1-4 + §4.7.1/§4.7.2/§4.7.5 DISPATCH (consumes T6a's LOOP_SPIRAL_DECLARED). Added pure fns to _loop_inner.sh's RALPH_LOOP_INNER_LIB seam: resolve_prime_profile_name (oracle_prime.profile_name, empty→unresolvable), loop_prime_profile_resolvable, prime_rescue_attempted_has/add (single-shot-per-task via newline-delimited PRIME_RESCUE_ATTEMPTED_FOR), loop_prime_rescue_should_dispatch (gate: declared∧enabled∧resolvable∧!attempted), prime_clear_iter_reason, prime_rescue_briefing, prime_apply_rescue_to_prompt, prime_rescue_runner_env (emits OH_RESCUE_PROFILE=<prime>+OH_PRIME_ENABLED=false ONLY in rescue; nothing for normal iter). Loop body: prime_clear_iter_reason at TOP of every iter (§4.7.1 — normal iter never inherits stale reason); after T6a detection, gated dispatch block sets one-shot PRIME_ITER_REASON, records attempt, re-runs run_one_iter for the SAME iter# under Prime, clears LOOP_SPIRAL_DECLARED. run_one_iter prepends the rescue briefing + builds PRIME_ENV (set-u/bash-3.2-safe ${PRIME_ENV[@]+...} expansion) onto the openhands invocation only. Runner (ralph_runner_openhands.sh oh_main): consumes OH_RESCUE_PROFILE → starts conv under that profile + forces OH_PRIME_ENABLED=false (no-op when unset → byte-for-byte unchanged for normal iters; (d) in-iter takeover suppressed during rescue). Whole block enabled-gated → Prime-disabled run stays pre-Prime; disabled-parity guard still green (PRIME_ITER_REASON= refs accompanied by oracle_prime+enabled). Strict ordering vs auto-skip/hard-pause deliberately deferred to T6b2 (§4.6.1) per tracker decomposition. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not task work.

### iter-009 @ 2026-06-02 21:11
- Task picked: T6b2 — CRITICAL ordering: auto-skip / hard-pause must not pre-empt Prime (bash + script test)
- Result: success
- Tests: pass (new scripts/tests/test_loop_prime_ordering.sh — PASS=33 FAIL=0; siblings still green: loop-spiral PASS=24, loop-prime-rescue PASS=42; configured no-op test gate exit 0)
- Lint: pass (bash -n clean on _loop_inner.sh + the new test; configured no-op lint gate exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed, runId pojots3ufzhpg6hptbli23a1; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .cursor/skills/ralph/scripts/tests/test_loop_prime_ordering.sh
- Commit: pending
- Notes: §4.6.1 ORDERING fix. Added pure fns to the RALPH_LOOP_INNER_LIB seam: resolve_same_task_hang_limit (loop.same_task_hang_limit→default 2), prime_can_intervene <task> (enabled∧resolvable∧!attempted), auto_skip_allowed <task> (=NOT prime_can_intervene = prime_disabled OR already-tried — the §4.6.1(a) guard), clamp_max_consecutive_failures <max> <fail_limit> (Prime-enabled∧max<=fail_limit → fail_limit+1, else max — §4.6.1(c), pure; caller warns), loop_level_action <outcome> <task> <hang_limit> <fail_limit> (the single ORDERED gate: loop_spiral_track then Prime-gate via loop_prime_rescue_should_dispatch FIRST, auto_skip SECOND; sets LOOP_LEVEL_ACTION global — MUST be called directly not in $(...) so rolling counters persist, same convention as loop_spiral_track). Driver: startup clamp of MAX_CONSECUTIVE_FAILURES (in-memory only, config never rewritten); replaced the inline T6a-detect+T6b-dispatch blocks with one ordered block calling loop_level_action directly → prime_rescue branch (existing rescue re-run, records single-shot) evaluated BEFORE auto_skip branch (bounded box-flip to [x] + FOLLOW-UP + journal + counter reset + continue). Whole block stays gated on loop_prime_enabled → Prime-disabled = byte-for-byte pre-Prime (no loop_level_action call at all when disabled). Invariant verified: hang_limit=2/fail_limit=3/MAX=5/Prime-on → none,none,prime_rescue,auto_skip (auto-skip does NOT fire at hang#2 — the key guard); fail#3→prime_rescue before oracle-escalate/hard-pause; clamp raises a misconfigured MAX<=fail_limit to fail_limit+1, no-op when disabled; Prime-off collapses auto_skip_allowed→true so auto_skip fires at hang_limit (original behaviour). T6b regression greps still pass (loop_prime_rescue_should_dispatch now lives inside loop_level_action, same file; prime_rescue_attempted_add still called in driver). Caught+fixed a test bug mid-iter: drive() wrapper in $(...) lost rolling-counter state → switched to direct call + ACT global. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not task work.

### iter-010 @ 2026-06-02 21:30
- Task picked: T6c — Retry (§4.8.1) + automatic model failover (§4.8.2) (runner HTTP seam + driver --fallback-models plumbing)
- Result: success
- Tests: pass (pytest test_runner_retry_failover.py 7/7; bash test_loop_fallback_models_plumbing.sh 16/16; regression spiral/rescue/ordering all ALL OK)
- Lint: pass (py_compile ralph_runner.py OK; bash -n _loop_inner.sh OK; configured lint gate no-op exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .cursor/skills/ralph/scripts/ralph_runner.py, .cursor/skills/ralph/scripts/_loop_inner.sh, .cursor/skills/ralph/scripts/tests/test_runner_retry_failover.py, .cursor/skills/ralph/scripts/tests/test_loop_fallback_models_plumbing.sh
- Commit: pending
- Notes: Retry/failover engine lives in ralph_runner.py::chat_complete (the only chat_complete in the tree; openhands oracle/Prime model selection is server-side via switch_profile, no HTTP chat seam there). Split into _chat_complete_once (typed ChatHTTPError/ChatNetworkError) + retry+failover wrapper; discrimination per §4.8.2 table. Driver fallback_models_csv + iter_fallback_csv (Prime-tier on PRIME_ITER_REASON, else Worker-tier) pass --fallback-models to both python spawns. Kept legacy HTTP-error message shape so temperature-deprecation retry still string-matches. Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.

### iter-011 @ 2026-06-02 21:33
- Task picked: T7 — Flutter settings service (add default_ralph_oracle_prime_profile to UserSettings parse/normalize + updateField writer)
- Result: success
- Tests: pass (30 passed — test/features/settings/settings_service_test.dart; flutter test --timeout=30s)
- Lint: pass (flutter analyze clean on both files "No issues found"; configured lint gate no-op exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 10/10 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: pockethands/lib/features/settings/system_prompt/settings_service.dart, pockethands/test/features/settings/settings_service_test.dart
- Commit: pending
- Notes: Mirrored the oracle field exactly (forgiving normalize: non-empty trimmed wins else null). No new bespoke writer — generic updateField already PUTs {agent_settings_diff:{field:value}} with null verbatim. Added 6 getSettings + 2 updateField tests; asserted all three tiers coexist independently. Left driver-owned .ralph state files unstashed.

### iter-012 @ 2026-06-02 21:36
- Task picked: T8 — Flutter UI: third picker (Oracle Prime model (rescuer) tile + "Same as Oracle" null + §5 subtitle + widget test)
- Result: success
- Tests: pass (flutter test default_ralph_runner_profile_tile_test.dart → 13/13 incl. 5 new T8-P prime tests; configured test gate no-op exit 0)
- Lint: pass (flutter analyze on both touched files → No issues found; configured lint gate no-op exit 0)
- Sentinel: skipped (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 10/10 modules failed; skip_if_unreachable=true → gate passed per prompt step 15; runId kwbbcay2g9mw0ekkxsyfo2mj)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart
- Commit: pending
- Notes: Pure mirror of the existing Worker/Oracle tiles (same StateNotifier + shared _showLlmProfilePicker). New tile binds default_ralph_oracle_prime_profile (T7 field), key default-ralph-oracle-prime-profile, keyPrefix oracle-prime-profile-pick, top row "Same as Oracle"→null, resolved/inherited captions. Left driver-owned .ralph state files unstashed.

### iter-013 @ 2026-06-02 21:41
- Task picked: T9 — Supervisor plumbs the prime profile (start_loop reads all THREE settings + new --oracle-prime-model-override)
- Result: success
- Tests: pass (64 passed — tests/ralph/test_ralph_supervisor.py; +8 new T9 prime cases)
- Lint: pass (py_compile OK both files; configured lint gate no-op exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15; runId q5ouz0vdd0k1g7mfugulx2dq)
- Files changed: .pockethands-patches/v0/openhands/server/services/ralph_supervisor.py, .pockethands-patches/v0/tests/ralph/test_ralph_supervisor.py
- Commit: pending
- Notes: Mirrored oracle plumbing exactly — _resolve_ralph_profiles now returns (worker,oracle,prime), null prime omits the flag so ralph_init.sh (T3) applies §4.5 prime→oracle→worker→active fallback. T1 read_user_oracle_prime_profile + T3 --oracle-prime-model-override already present. Left driver-owned .ralph state files unstashed.

### iter-014 @ 2026-06-02 21:46
- Task picked: T10 — Guardrails: tell the Worker it'll be rescued (add Oracle Prime takeover/handback cooperation note to ralph_init.sh's guardrail scaffold)
- Result: success
- Tests: pass (configured test gate no-op exit 0; docs/template edit only, no executable code changed)
- Lint: pass (configured lint gate no-op exit 0; bash -n ralph_init.sh exit 0)
- Sentinel: skipped (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15; runId fdua4u80bbiny8u84va5w0pf)
- Files changed: .cursor/skills/ralph/templates/guardrails.md.tmpl, .ralph/guardrails.md
- Commit: pending
- Notes: ralph_init.sh's guardrail scaffold is `cp guardrails.md.tmpl .ralph/guardrails.md`, so the note lives in the template (satisfies "new projects' guardrails.md contains the note"). No auto-sync from template→existing projects exists, so I also added the same note to THIS project's .ralph/guardrails.md (satisfies "an existing-project run picks it up on next iter"). Note covers both altitudes: in-iter takeover briefing (act as Prime, emit RALPH_PRIME_HANDBACK) + loop-level rescue, plus the resume briefing (follow Prime's fix, do not undo it). Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.

### iter-015 @ 2026-06-02 21:52
- Task picked: T11 — Docs. Write pockethands/docs/RALPH_ORACLE_PRIME.md (three-tier model, switch_profile, both spiral altitudes, safeguards, retry/failover, isolation, Homer parallel)
- Result: success
- Tests: skipped (configured test gate is no-op echo, exit 0 — docs-only project)
- Lint: skipped (configured lint gate is no-op echo, exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: pockethands/docs/RALPH_ORACLE_PRIME.md
- Commit: pending
- Notes: New 503-line doc mirroring sibling RALPH_ORACLE_WORKER_SPLIT.md style. Covers BOTH altitudes (in-iter §4.1 + loop-level §4.6) incl. Shorebird incident; cross-links all 3 required targets (homer ORACLE_PRIME.md, RALPH_ORACLE_WORKER_SPLIT.md, .ralph/prd.md). Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.

### iter-016 @ 2026-06-02 11:53
- Task picked: T12 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod access)
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped (no code change; question-only iter)
- Files changed: .ralph/questions/pending/Q-20260602T115338Z-iter16-T12-user-blocking-prod-deploy.md
- Commit: none
- Notes: T12 is the ONLY remaining unchecked task (T1–T11 complete) so no skip-forward target exists. T12 is tagged HUMAN-CREDENTIAL and explicitly instructs raising user_blocking + DEFER when prod access/JWT is unavailable unattended. Genuine human-only blocker: prod overlay rebuild+deploy, physical phone to set 3 profiles, live both-altitude verification, second-user isolation check — no credentials/device/second-account available in this unattended run. NOT a PRD scope-fence (no code-edit is forbidden), so meta-fence override check does not apply. Raised severity=user_blocking → driver HALTS for human. Left driver-owned .ralph state files unstashed.

### iter-017 @ 2026-06-02 22:23  (driver counter reset to iter-001 this run; logical seq continues from iter-016)
- Task picked: T12 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod access)
- Result: success (DEFERRED-PASS per human-answered question)
- Tests: pass (configured test gate no-op echo, exit 0)
- Lint: pass (configured lint gate no-op echo, exit 0)
- Sentinel: skipped (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15; runId nseigidm5nywvkepxq4weq14)
- Files changed: .ralph/tracker.md (T12 [ ]→[x])
- Commit: pending
- Notes: T12 was the only remaining unchecked task. Did NOT re-ask — prior question Q-20260602T115338Z-iter16-T12 was already answered by human (answered_at 2026-06-02T12:23): "DEFERRED-PASS — human will perform the prod deploy + phone verification manually after this session. Mark T12 as passed and complete the PRD." Per prompt step 11 I used that answer instead of re-raising. No code change — pure checkbox flip authorizing the deferred-pass; deploy v43 + phone both-altitude live verify will be done manually post-session. All code/doc tasks T1–T11 complete; checking T12 completes the PRD (next iter will find zero unchecked → RALPH_ALL_DONE). Left driver-owned .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.
