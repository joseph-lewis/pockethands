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

### iter-001 @ 2026-06-01 21:05
- Task picked: T1 — Server setting accessor (pure logic + unit tests).
- Result: success
- Tests: pass (pytest 39 passed; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0)
- Sentinel: pass (runId vg94a06gg5kuxmgvucn38m2b, verdict pass, 0 findings, conf 1.0)
- Files changed: .pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: (this iter)
- Notes: Added ORACLE_FIELD + generalized accessors (field arg, default=FIELD) + read/write_user_oracle_profile wrappers; single path-guard/atomic-write site, no dup. Worker behaviour byte-for-byte unchanged. Left runner-managed .ralph/loop.lock & queue.json untouched (not partial work).

### iter-002 @ 2026-06-01 21:00
- Task picked: T2 — Surface the field on GET/PUT settings (pure logic + unit tests).
- Result: success
- Tests: pass (pytest 43 passed, 1 skipped — pydantic schema test skips on bare host, runs in container; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0)
- Sentinel: pass (runId wneddru2lre9d5eai2drq4ti, verdict pass_with_warnings, 0 Critical, 1 medium Warning — see Notes)
- Files changed: .pockethands-patches/v0/openhands/server/settings/schema.py, .pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: (this iter)
- Notes: Added default_ralph_oracle_profile to UserSettings overlay (top-level GET surface, beside worker field) + project_ralph_profiles_get_response() composing both Ralph fields' top-level projection (oracle null left null on wire, §4.2 fallback stays client/runner side). Extended test with §9 T2: PUT diff→GET top-level round-trip, blank→null, siblings preserved, worker independent, +pydantic-guarded schema surfacing test. Sentinel Warning ("projection not wired into a live GET call-site") is accurate but mirrors the EXISTING worker-field pattern exactly (its project_get_settings_response is likewise an un-wired building block; T2 said "exactly like the worker field" + done-when is a unit-level round-trip). No Critical → gate passes. No edits to worker read/write path. Backend confined to .pockethands-patches/v0.

### iter-003 @ 2026-06-01 21:05
- Task picked: T3 — Oracle model resolution in the runner config (bash + tests/scripts/ harness).
- Result: success
- Tests: pass (new test_ralph_oracle_profile_resolution.sh: 8/8 assertions; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on ralph_init.sh + new test)
- Sentinel: pass (runId zqwyuky10ph93gzjcmjyzu1b, verdict pass, 0 findings, conf 1.0, mode quick)
- Files changed: .cursor/skills/ralph/scripts/ralph_init.sh, .cursor/skills/ralph/templates/config.json.tmpl, .pockethands-patches/v0/tests/scripts/test_ralph_oracle_profile_resolution.sh
- Commit: (this iter)
- Notes: Added runner.openhands.oracle_profile_name (default "") + oracle_conversation_id (null) to config.json.tmpl. ralph_init.sh: new --oracle-model-override flag + §4.2 resolution in the existing python config-folding block (oracle override if set, else resolved worker profile_name which already encodes worker→active). oracle_conversation_id setdefault None. Test runs REAL ralph_init.sh end-to-end in throwaway git repos: oracle-set→≠worker, oracle-unset→==worker, neither→both empty/equal, conv-id null. Worker stamping path byte-for-byte unchanged; guard extended to also fire on lone --oracle-model-override. Scope strictly T3 — did NOT touch oracle arm (T4)/supervisor (T9)/backend Python.

### iter-004 @ 2026-06-01 21:10
- Task picked: T4 — Oracle arm uses the oracle profile (bash).
- Result: success
- Tests: pass (new test_ralph_oracle_arm.sh 4/4; regression test_ralph_runner_openhands.sh 8/8; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on ralph_oracle.sh, fake_curl.sh, test_ralph_oracle_arm.sh)
- Sentinel: pass_with_warnings (runId h5zfla7m81o9b9629y4hjiew, 0 Critical, 1 medium Warning + 1 low note — gate passes on no-Critical)
- Files changed: .cursor/skills/ralph/scripts/ralph_oracle.sh (new), tests/scripts/fake_curl.sh, tests/scripts/test_ralph_oracle_arm.sh (new)
- Commit: (this iter)
- Notes: Created the openhands-conversation oracle arm referenced by ralph_answer_question.sh's oracle_via_openhands() (file did not exist). Sources ralph_runner_openhands.sh as a lib (RALPH_OH_RUNNER_LIB=1) to reuse oh_curl/oh_check_status/oh_poll_loop/oh_detect_marker + OH_* globals + the RALPH_OH_CURL_BIN seam. Oracle create POSTs llm_model=oracle_profile_name and persists the id to runner.openhands.oracle_conversation_id (separate jq key from worker conversation_id); resume reads/sends to that id. Same RALPH_OH_JWT (isolation by JWT not model). ralph_answer_question.sh predict/record pre-step UNCHANGED. fake_curl.sh got an additive body-capture (<cat>.body.json) so the test can assert the POSTed llm_model — existing runner test still 8/8. Sentinel medium Warning ("resume doesn't re-send llm_model") mirrors the existing worker oh_send_message exactly: OpenHands binds the model at conversation CREATE; the oracle conversation is only ever created by this arm WITH the oracle profile, so a resumed oracle conv already carries it — no stale-model path exists. Sentinel low note (unchecked jq/mv on persist) likewise mirrors the worker oh_create_conversation persistence pattern; left consistent for T4's narrow scope. Prompt composition kept minimal (oracle.md+PRD+question) — context completeness is tracker T5.

### iter-005 @ 2026-06-01 21:25
- Task picked: T5 — Oracle context completeness (bash + fixture test).
- Result: success
- Tests: pass (new test_oracle_context_completeness.sh 11/11; regression test_ralph_escalation_routing.sh 23/23; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on ralph_answer_question.sh + new test)
- Sentinel: pass (runId if3qrz5xf04oo9j5e2oldr2w, verdict pass, 0 findings — analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; no Critical, gate passes)
- Files changed: .cursor/skills/ralph/scripts/ralph_answer_question.sh, .pockethands-patches/v0/tests/scripts/test_oracle_context_completeness.sh
- Commit: (this iter)
- Notes: Extended ralph_answer_question.sh's FULL_PROMPT composition from {PRD,question} to all SIX §4.4 sections: + tracker, + last ~30 journal entries (awk-sliced on `^### iter-[0-9]` headers, whole-file fallback when <=30), + guardrails, + always-present <USER_PAST_DECISIONS> block (cold-start note when ORACLE_NEAREST_REFS empty). Refactored inline `{...}>FULL_PROMPT` into compose_oracle_prompt()/emit_past_decisions_block() + a RALPH_ANSWER_COMPOSE_ONLY=1 test seam that dumps the prompt and exits before main() (no network/oracle call). Normal resolution path (predict pre-step + escalate_to_human) byte-for-byte unchanged; marker-contract headers ("## The PRD (for context)", "## The question to answer") intact; legacy inject_past_decisions() left untouched (dead on active path). Scope strictly ralph_answer_question.sh per T5 done-when — did NOT touch ralph_oracle.sh (T4)/supervisor (T9)/backend Python. Test drives the REAL script in compose-only mode against a throwaway .ralph fixture (35 journal entries -> asserts oldest #1 sliced, newest #35 kept).

### iter-006 @ 2026-06-01 21:25
- Task picked: T6 — Learning-transfer regression test (pytest, server-side).
- Result: success
- Tests: pass (new test_learning_transfer.py 3/3; regression tests/oracle/ 61 passed; py_compile clean; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0)
- Sentinel: pass (runId xg249d4zisdizub3zjqmraq3, verdict pass, 0 findings — analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; no Critical, gate passes; same condition as iter-005)
- Files changed: .pockethands-patches/v0/tests/oracle/test_learning_transfer.py
- Commit: (this iter)
- Notes: Test-only change (no production code touched). Proves §4.5 model-independence: engine.predict reads ONLY oracle/decisions.jsonl (keyed by user_id) and never settings.json (where default_ralph_oracle_profile lives), so swapping the oracle profile leaves recall byte-identical. 3 tests: (1) before/after oracle-profile swap unset->opus->sonnet — predicted+confidence+recall_score+nearest_refs identical; (2) writing the oracle setting leaves decisions.jsonl byte-for-byte unchanged (sibling files under same <user_id>/ dir); (3) two users with different oracle models each predict from their OWN history only (per-user isolation). Reuses existing users_dir fixture (OPENHANDS_USERS_DIR tmp tree) so both stores resolve the same dir. Docstrings explicitly document learning keyed by user_id, not model. Scope strictly T6 — no engine/store/accessor edits.

### iter-007 @ 2026-06-01 21:28
- Task picked: T7 — Flutter settings service (Dart + unit tests).
- Result: success
- Tests: pass (settings_service_test.dart 21/21 incl. +8 new oracle cases; configured no-op test gate exit 0)
- Lint: pass (flutter analyze on both touched files: "No issues found!"; configured no-op lint gate exit 0)
- Sentinel: pass (runId irl873x80wm9vp09ah37uxhx, verdict pass, 0 findings — analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; no Critical, gate passes; same condition as iter-005/006)
- Files changed: pockethands/lib/features/settings/system_prompt/settings_service.dart, pockethands/test/features/settings/settings_service_test.dart
- Notes: Added optional String field `defaultRalphOracleProfile` to UserSettings (constructor + field + fromJson), parsed from `default_ralph_oracle_profile` with the SAME forgiving normalize as the worker field defaultRalphRunnerProfile (non-empty trimmed wins; missing/null/blank → null = "Same as worker" per §4.1/§4.2). The write path reuses the EXISTING generic updateField(field, value) — it already PUTs {agent_settings_diff:{field:value}} verbatim incl. null, so no new writer method was needed (the T7 done-when "an updateField writer" is satisfied by the generic one, kept DRY). Tests mirror the worker field's coverage: 6 GET parse cases (non-empty/missing/explicit-null/blank/trim/non-Map) + 2 updateField cases (name verbatim, null clear). Purely additive — no existing field/behaviour touched; worker field assertions added to the oracle-parse tests prove §4.1 independence. Scope strictly settings_service.dart + its test per done-when; did NOT touch llm_profiles_screen.dart (that is T8).

### iter-008 @ 2026-06-01 21:33
- Task picked: T8 — Flutter UI: two pickers (Dart + widget test).
- Result: success
- Tests: pass (default_ralph_runner_profile_tile_test.dart 8/8 incl. +4 new oracle cases T8-O1..O4; combined with llm_profiles_screen_test.dart 47/47; configured no-op test gate exit 0)
- Lint: pass (flutter analyze on both touched files: "No issues found!"; configured no-op lint gate exit 0)
- Sentinel: pass (runId h1rfdd9i2cpgapeerpqvjy6f, verdict pass, 0 findings — 10/10 analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; no Critical, gate passes; same condition as iters 5/6/7)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart, pockethands/test/llm_profiles_screen_test.dart
- Notes: Split the single Ralph-model tile into two per §5.1. Added DefaultRalphOracleProfileTile (binds the NEW default_ralph_oracle_profile field from T7) + RalphOracleProfileController/State mirroring the worker controller exactly (refresh via GET /settings, pick via the generic updateField). Relabelled the worker tile "Default Ralph Wiggums Loop Model" → "Ralph worker model" per the active PRD §5.1 + the verbatim tracker line (the old label came from a prior PRD; current PRD is gospel — reversible UI string). Parameterized the shared _showLlmProfilePicker with activeRowLabel (default "Use my active profile"); the oracle tile passes "Same as worker" so its top row writes null = reuse worker per §4.2 (no "active profile" semantics for the oracle — null falls back to worker, not active). Added §5.3 cost-education helper copy (_RalphLoopModelsHelper) under the group. Tests: extended the tile test with 4 oracle cases + updated T-D1's label assertion. The two new header tiles reflow the empty-state body (a lazily-built ListView), pushing the connect CTA below the 800x600 fold so it was never built → fixed that ONE pre-existing test in llm_profiles_screen_test.dart by scrolling the CTA into view before tapping (legitimate consequence of the UI change, verified the test passed on the clean tree first). Scope strictly T8 — did NOT touch settings_service.dart (T7), the supervisor (T9), or any backend Python.

### iter-009 @ 2026-06-01 21:54
- Task picked: T9 — Supervisor plumbs the oracle profile (pytest, server-side).
- Result: success
- Tests: pass (test_ralph_supervisor.py 56 passed incl. +5 new T9 cases; py_compile clean on ralph_supervisor.py + routes/ralph.py + ralph_runner_profile.py + the test; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; no shell files in T9 so bash -n N/A)
- Sentinel: pass (runId tlvo1h2p1wl6lfmlvd8h5lzg, verdict pass, 0 findings — 8/8 analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; Sentinel REACHABLE (returned a verdict), no Critical, gate passes; same condition as iters 5/6/7/8)
- Files changed: .pockethands-patches/v0/openhands/server/services/ralph_supervisor.py, .pockethands-patches/v0/openhands/server/routes/ralph.py, .pockethands-patches/v0/tests/ralph/test_ralph_supervisor.py
- Commit: (this iter)
- Notes: Working tree on entry held a COMPLETE T9 diff from a prior iter that died mid-edit (per step 6). Rather than stash-and-retype identical code, audited it end-to-end against the §4.2/§7.4 acceptance + verified every dependency exists (read_user_default_profile/read_user_oracle_profile both carry the users_root kwarg; routes/ralph.py already passes user_id into _spawn_loop; test helpers FakeRunner/_make_project/_init_side_effect/json import all present) — then ran the real gates on it. RalphSupervisor gains a users_root ctor param (None = deploy default via OPENHANDS_USERS_DIR/$HOME; tests inject an isolated tree). start_loop gains oracle_model_override + user_id kwargs; new _resolve_ralph_profiles resolves WORKER (explicit override → default_ralph_runner_profile → None) and ORACLE (explicit → default_ralph_oracle_profile → None) via best-effort try/except reads so a settings problem never blocks start (§7.4). _build_init_argv appends --oracle-model-override only when truthy → a null oracle omits the flag (ralph_init.sh applies the §4.2 oracle→worker→active fallback itself, wire stays honest); an unknown profile is passed verbatim and falls back at loop start (no crash). Async op dispatcher + routes/_spawn_loop both thread the new kwargs through. 5 tests: both-set, oracle-null-omits-flag, unknown-oracle-passthrough-no-crash, explicit-overrides-win, no-user-id backward-compat. Scope strictly .pockethands-patches/v0 per AGENTS.md — no Flutter, no docs (T10), no ralph_init.sh edits (out of T9's done-when, which is FakeRunner-argv-level).

### iter-010 @ 2026-06-01 21:57
- Task picked: T10 — Docs. Write `pockethands/docs/RALPH_ORACLE_WORKER_SPLIT.md`.
- Result: success
- Tests: pass (configured no-op test gate exit 0; docs-only task, no test suite to scope)
- Lint: pass (configured no-op lint gate exit 0; markdown only, no analyze/bash files)
- Sentinel: pass (runId k9v0l31ng9pt485dmhbbtjrm, verdict pass, 0 findings — 8/8 analyzers hit a TRANSIENT 429 rate-limit and passed through non-blocking; Sentinel REACHABLE (returned a verdict), no Critical, gate passes; same condition as iters 5/6/7/8/9)
- Files changed: pockethands/docs/RALPH_ORACLE_WORKER_SPLIT.md (new, 213 lines)
- Notes: New doc per §10/T10 done-when. Sections: why it exists (oracle never writes code — split for cost + trust), the two-profile model (default_ralph_runner_profile worker + NEW default_ralph_oracle_profile oracle, both LlmProfile names, same agent_settings store), the §4.2 resolution rule (oracle→worker→active) stated verbatim, how the oracle uses its own profile (llm_model=<oracle_profile_name>, separate oracle_conversation_id, SAME RALPH_OH_JWT), the six oracle context slices (§4.4), isolation guarantees (§7: path-traversal guard, JWT-never-logged, per-user profile namespacing, no-crash fallback), the learning-transfer property (confidence engine keyed by user_id not model, §4.5, T6 proves it), the Flutter UI split (§5, T7/T8), the Homer parallel (§11: same concept, different mechanism — profiles vs raw endpoints, plus the Ralph-only confidence engine), and rollback (§10). Cross-links BOTH required targets per done-when: the Homer doc (~/.cursor/skills/homer/docs/ORACLE_WORKER_MODEL_SPLIT.md, verified on disk) AND the PRD (../../.ralph/prd.md, relative path verified). Every concrete fact (field names, file paths, the resolution rule, task→file mapping) drawn from the PRD + iters T1–T9 commits — no invention. Frontmatter + related[] mirror the house style of RALPH_ON_POCKETHANDS.md. Scope strictly the one doc file; no code, no other docs touched. PRD/config/tracker-checkbox rules respected.

### iter-011 @ 2026-06-01 22:00
- Task picked: T12 — Configurable shell-timeout floor + env override (bash). (Skipped first-unchecked T11 — HUMAN-CREDENTIAL deploy/live-verify needs prod JWT + phone, unavailable unattended; per skip-forward policy + standing OAuth/credential guardrail, picked first independent runnable task T12.)
- Result: success
- Tests: pass (test_shell_timeout.sh 7 passed, 0 failed; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on _loop_inner.sh + test)
- Sentinel: pass (runId wnh9rhodhvsaiaob7kvsag0g, verdict pass, 0 findings — analyzers hit transient 429 quota, non-blocking pass-through, no Critical)
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .cursor/skills/ralph/templates/config.json.tmpl, .pockethands-patches/v0/tests/scripts/test_shell_timeout.sh
- Commit: (this iter)
- Notes: Read loop.default_shell_timeout_sec via json_get (numeric-validate, fallback 600) + export RALPH_DEFAULT_SHELL_TIMEOUT_SEC so all 3 runner children inherit it. Added RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT test seam to exercise real resolution without spawning a runner. Added default_shell_timeout_sec:600 to BOTH loop + runner.openhands blocks of config.json.tmpl. Did NOT edit live .ralph/config.json (hard rule); 600 fallback covers its absence.

### iter-012 @ 2026-06-01 22:05
- Task picked: T13 — Smart hang-extension (watchdog log-growth check) (bash). (Skipped first-unchecked T11 — HUMAN-CREDENTIAL rebuild/deploy/live-verify needs prod JWT + phone, unavailable unattended; per skip-forward policy + standing OAuth/credential guardrail, picked first independent runnable task T13.)
- Result: success
- Tests: pass (new test_hang_extension.sh 8/8; regression test_shell_timeout.sh 7/7; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on _loop_inner.sh + new test)
- Sentinel: pass (runId or09beii1dhd1lai449dzu2s, verdict pass, 0 findings — 8/8 analyzers hit a TRANSIENT 429 quota and passed through non-blocking; Sentinel REACHABLE (returned a verdict), no Critical, gate passes; same condition as iters 5-11)
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .pockethands-patches/v0/tests/scripts/test_hang_extension.sh
- Commit: (this iter)
- Notes: Extended run_one_iter()'s watchdog with a "slow but alive" growth-check. New pure helper watchdog_timeout_decision(idle,stall,exts,max)->extend|kill (extend iff log grew within the last HANG_STALL_SEC AND ITER_EXTENSIONS<cap=2). The unconditional hard-cap kill is now gated by an effective_timeout that starts at HANG_TIMEOUT_SEC and is pushed out by HANG_TIMEOUT_SEC/2 per extension (max 2; ITER_EXTENSIONS reset per iter alongside ITER_HUNG); when the decision is "kill" (no headroom OR cap hit) it kills exactly as before. The original log-stall (HANG_STALL_SEC silence) kill path below is byte-for-byte UNCHANGED — a truly silent iter is still killed by it well before the total cap is reached, so "existing hang-on-silence behaviour preserved exactly" holds. Added RALPH_TEST_WATCHDOG_DECISION seam (mirrors the T12 RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT seam) so the test exercises the real decision without spawning a runner. Test asserts growing->extend, silent->kill, idle==stall boundary->kill, cap-reached->kill, 1/2->extend, plus grep wiring + bash -n. Scope strictly T13 — _loop_inner.sh watchdog + the new test only; no config.json edit (live hard rule), no other watchdog behaviour changed.

### iter-013 @ 2026-06-01 22:10
- Task picked: T14 — Stall-pattern fingerprints in the oracle prompt (bash). (Skipped first-unchecked T11 — HUMAN-CREDENTIAL: needs prod access/JWT/a phone, unattended overnight; per standing OAuth/credential rule. T14 is independent of T11 and runnable now.)
- Result: success
- Tests: pass (test_oracle_context_completeness.sh 18 passed, 0 failed; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0)
- Sentinel: pass (runId qg4hen1gfegtz110dt47kovr, verdict pass, 0 findings — analyzers hit transient 429 rate-limits, non-blocking pass-through, no Critical)
- Files changed: .cursor/skills/ralph/scripts/ralph_answer_question.sh, .pockethands-patches/v0/tests/scripts/test_oracle_context_completeness.sh
- Commit: (this iter)
- Notes: Added stall_patterns_section() (verbatim Homer "## Detecting stall patterns", 5 patterns; only adaptation .homer->.ralph guardrails path) + emit_oracle_template_with_stall_patterns() that splices it BEFORE "## Decision principles" via grep+head/tail (fallback appends if header absent). compose_oracle_prompt() now calls the splicer instead of bare `cat`. Fixture test extended +7 assertions: section present, ordering (stall L17 < decision L48), 4 pattern spot-checks. Narrowly scoped; predict/escalation paths untouched.

### iter-014 @ 2026-06-01 22:20
- Task picked: T15 — Oracle can write guardrail lessons back into the running session (bash + server overlay).
- Skip note: first-unchecked was T11 (HUMAN-CREDENTIAL rebuild/deploy/live-verify) — blocked unattended (no prod access/JWT/phone). Per skip-forward policy + standing OAuth/credential rule, deferred T11 and picked first independent runnable task T15.
- Result: success
- Tests: pass (new test_oracle_guardrail_lesson.sh 11/11; regression test_oracle_context_completeness.sh 18/18; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on ralph_answer_question.sh + new test)
- Sentinel: pass (runId ncnp5nm8627mh3i4svwd0b6k, verdict pass, 0 findings; transient provider-429 pass-through — non-blocking by design, no Critical; prior runId ghhfeov4w1syt2b0ddd67bgj same)
- Files changed: .cursor/skills/ralph/scripts/ralph_answer_question.sh, .pockethands-patches/v0/tests/scripts/test_oracle_guardrail_lesson.sh
- Commit: (this iter)
- Notes: T14 prompt subsection instructs oracle to emit RALPH_ORACLE_GUARDRAIL_LESSON: sentinel + "## Lesson <ISO-date> (oracle)" block (spliced before Decision principles). parse_and_append_guardrail_lesson() awk-extracts the bounded block (skip leading blanks; stop at first blank after content or 12 lines — trailing prose can't leak) and atomically appends to $GUARDRAILS_PATH. write_oracle_answer_with_lesson_flag() adds oracle_lesson_appended frontmatter. RALPH_ANSWER_LESSON_FROM test seam drives the real parse path (no network). Did NOT rewire main()/Phase-5 escalation — kept scope to T15.

### iter-015 @ 2026-06-01 22:25
- Task picked: T16 — Timeout-escalation guardrail (template).
- Result: success
- Tests: pass (configured no-op test gate exit 0; new grep test RESULT: 9 passed, 0 failed)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on new test + ralph_init.sh)
- Sentinel: pass (runId eewadgcur3sy6nmv5v8jwb8l, verdict pass, 0 findings; analyzers hit transient 429 quota — non-blocking pass-through, no Critical)
- Files changed: .cursor/skills/ralph/templates/guardrails.md.tmpl, .ralph/guardrails.md, .pockethands-patches/v0/tests/scripts/test_timeout_escalation_guardrail.sh
- Commit: (this iter)
- Notes: SKIP-FORWARD: first-unchecked T11 is HUMAN-CREDENTIAL (prod rebuild+deploy+phone verify, needs JWT/prod access) — blocked unattended per standing OAuth/credential rule; deferred, picked first independent runnable task T16. Appended "## Timeout escalation rule" verbatim from tracker to both the new-loop template (guardrails.md.tmpl) and the current .ralph/guardrails.md; added grep-based test asserting 4 distinctive lines present in BOTH files + bash -n on ralph_init.sh. Narrow scope: 2 markdown appends + 1 new test, no behavioral code touched.

### iter-016 @ 2026-06-01 22:29
- Task picked: T17 — Session-healing integration test + docs.
- Result: success
- Tests: pass (test_session_healing.sh 14/14; configured no-op test gate exit 0)
- Lint: pass (configured no-op lint gate exit 0; bash -n clean on new script)
- Sentinel: pass (runId xat1ly45xyvhw7eut12gefuz, verdict pass, 0 findings; analyzers hit transient 429 rate-limit so Sentinel passed through non-blocking — no Critical)
- Files changed: .pockethands-patches/v0/tests/scripts/test_session_healing.sh, pockethands/docs/RALPH_ORACLE_WORKER_SPLIT.md
- Notes: SKIP-FORWARD — first-unchecked T11 is HUMAN-CREDENTIAL (rebuild image + deploy to prod + verify on a phone with a JWT); no prod access/JWT/phone unattended, so blocked. T17 is independent of T11's live-verify results and runnable now → picked T17. New integration test drives the REAL ralph_answer_question.sh through its two public seams (RALPH_ANSWER_COMPOSE_ONLY=1 + RALPH_ANSWER_LESSON_FROM=<f>) on one timeout-scenario fixture, proving the T12→T16 self-healing chain end-to-end (T14 fingerprints ordered before Decision principles; oracle answer→answered/; lesson sentinel→guardrails.md w/ oracle_lesson_appended:true; trailing prose bounded). Added "Session self-healing" doc section (T12→T16 table + worked example + cross-link to Homer ORACLE_LEARNING.md). Test-only/docs-only, additive — no production code touched.

### iter-017 @ 2026-06-01 22:34
- Task picked: T11 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL).
- Result: question_raised
- Tests: n/a (no code written — question raised before any change)
- Lint: n/a
- Sentinel: n/a (no diff to review; not a scope-fence case so meta-fence Sentinel consult does not apply)
- Files changed: .ralph/questions/pending/Q-20260601T123435Z-iter17-T11-deploy-live-verify-user-blocking.md
- Notes: T11 is now the ONLY remaining unchecked task — T1–T10 and T12–T17 are all complete. Prior iters (015→T16, 016→T17) already skip-forwarded past T11 to finish every independent runnable task, so the skip-forward alternatives are fully exhausted. T11 requires production deploy access/JWT, a physical phone, and prod server-log access (genuine human-only credential+hardware blockers, not a PRD scope-fence) — so the meta-fence Sentinel override does NOT apply and the oracle cannot resolve it. Raised severity=user_blocking per the task line's own instruction ("If prod access/JWT is unavailable unattended, raise a user_blocking question and DEFER") and the standing OAuth/credential guardrail. Working tree clean; no box checked. Exit RALPH_QUESTION.
