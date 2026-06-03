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

### iter-001 @ 2026-06-03 11:30
- Task picked: Create `pockethands/lib/features/conversations/autopilot_routing.dart` (AutopilotRoute, AutopilotRoutingThresholds, AutopilotHeuristicResult, classifyHeuristically, resolveRoute) — §3.1/§3.2.
- Result: success
- Tests: skipped (config test cmd is a no-op; dedicated unit test is the next tracker task)
- Lint: pass (flutter analyze on the new file: No issues found)
- Sentinel: unreachable (provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/autopilot_routing.dart
- Commit: pending
- Notes: Pure-Dart, no Flutter/network imports. very-strong = >=2 distinct big-job signals (skipLlm+auto); single signal = suggest+LLM-confirm; fail-safe degrade in resolveRoute on unknown route.

### iter-002 @ 2026-06-03 11:35
- Task picked: Add `test/features/conversations/autopilot_routing_test.dart` covering hard-agent/questions/single-edits/strong keywords/checklists/confidence boundaries (0.59/0.60/0.89/0.90).
- Result: success
- Tests: pass (28 tests; `flutter test <file> --timeout=30s` → All tests passed!)
- Lint: pass (flutter analyze on the new file: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 11/11 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/test/features/conversations/autopilot_routing_test.dart
- Commit: pending
- Notes: Test-only. One initial RED (a message contained "loop", a big-job keyword) confirmed tests exercise real logic; fixed by changing the message. Boundary tests use a neutral defer-heuristic so resolveRoute decides purely on confidence.

### iter-003 @ 2026-06-03 11:40
- Task picked: Add `classify_task_route()` + `ralph_classify_prompt.md` asset + `_FALLBACK_CLASSIFY_PROMPT` to `.pockethands-patches/v0/openhands/server/routes/ralph_synthesis.py`, mirroring `synthesize_prd_markdown()`.
- Result: success
- Tests: skipped (config test cmd is a no-op; Python overlay unit test is the Phase-2 task three rows down). Manual: py_compile OK; module imports w/o upstream; timeout default 12.0/floor 1.0/override verified; classify_task_route→None when upstream absent.
- Lint: skipped (config lint cmd is a no-op; no Python linter configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 13/13 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: .pockethands-patches/v0/openhands/server/routes/ralph_synthesis.py, .pockethands-patches/v0/openhands/server/routes/ralph_classify_prompt.md
- Commit: pending
- Notes: Mac-side OVERLAY edit only — human triggers WSL rebuild per runbook §2.5. classify_task_route returns the raw model string (Optional[str]); defensive JSON parse + clamp lives in the NEXT task (ralph.py route). Mirrors synth seam: guarded imports, off-thread llm.completion under asyncio.wait_for, _extract_content reuse.

### iter-004 @ 2026-06-03 11:42
- Task picked: Add `POST /api/v1/ralph/classify` to `.pockethands-patches/v0/openhands/server/routes/ralph.py` (auth `ralph:start`, defensive JSON parse + clamp, 422 empty_message, fallback agent route, info-log, never 5xx).
- Result: success
- Tests: skipped (config test cmd is a no-op; the pytest is the NEXT tracker task — overlay test dir)
- Lint: skipped (config lint cmd is a no-op; `python3 -m py_compile` passes)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 9/9 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: .pockethands-patches/v0/openhands/server/routes/ralph.py
- Commit: pending
- Notes: Reuses iter-003's classify_task_route() seam. _parse_classification strips code fences, isolates first {...} on prose, clamps confidence to [0,1] (NaN/inf→0), coerces unknown route→agent; None→deterministic fallback. Module imports openhands (deployed-image only) so validated via py_compile + standalone replica (9 cases). WSL rebuild is human-triggered per runbook §2.5.

### iter-005 @ 2026-06-03 11:42
- Task picked: Add a Python unit test (overlay test dir) for POST /api/v1/ralph/classify: empty→422, model-unavailable→fallback agent, well-formed JSON→passthrough, malformed→fallback. Document WSL rebuild step.
- Result: success
- Tests: pass (config test cmd is a no-op → exit 0). Overlay test itself: `python3 -m pytest tests/ralph/test_ralph_classify_route.py` → 1 skipped (FastAPI absent on Mac host → importorskip, same as sibling test_ralph_routes.py; runs for real in the image). py_compile OK.
- Lint: pass (config lint cmd is a no-op → exit 0; no Python linter configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 9/9 modules failed → skip_if_unreachable=true → gate passed). runId uvggno8qluv0vhfhmku91qoi.
- Files changed: .pockethands-patches/v0/tests/ralph/test_ralph_classify_route.py
- Commit: pending
- Notes: 8 cases — incl. assert the classify seam is NOT consulted on empty message, fenced-JSON+confidence-clamp(1.7→1.0), 401 no-identity, 403 non-allowlisted (detail names ralph:start). Monkeypatches ralph_routes.get_user_auth + ralph_routes.classify_task_route (async stub → raw model string|None). WSL REBUILD documented in module docstring + here (human triggers per runbook §2.5) since tracker checkboxes are flip-only.

### iter-006 @ 2026-06-03 11:48
- Task picked: Add typed classifier client `classify(...)` (autopilot_classifier_api.dart) → AutopilotClassification, 12s timeout, safe fallback (route agent) on any error. Unit-test JSON parse + error→fallback.
- Result: success
- Tests: pass (`flutter test test/services/autopilot_classifier_api_test.dart --timeout=60s` → 13/13 All tests passed!). Config test cmd is a no-op → exit 0.
- Lint: pass (`flutter analyze` on both new files → No issues found! Config lint cmd is a no-op → exit 0.)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed). runId xkfa6xy6lezxqtt8mqgljcou.
- Files changed: pockethands/lib/services/autopilot_classifier_api.dart, pockethands/test/services/autopilot_classifier_api_test.dart
- Commit: pending
- Notes: New file per §6.1 primary suggestion. classify() NEVER throws (PRD §3.1/A9): unconfigured baseUrl, non-2xx, transport/timeout, malformed-body all degrade to AutopilotClassification.fallback (route agent, c=0, source "fallback") — deliberately unlike RalphApi which raises. fromJson coerces unknown/empty route→agent, clamps confidence [0,1], string-confidence tolerant. Test harness copies the HttpClientAdapter fake from whoami_service_test.dart (no new deps). At iter start: stashed a stray staged duplicate `test_ralph_classify.py` (iter-005 committed `test_ralph_classify_route.py`) via path-scoped `git stash push` — recoverable, not part of this task.

### iter-007 @ 2026-06-03 11:55
- Task picked: Rework `chat_screen.dart` `_send()` → slash → classifyHeuristically → (cond) classify() → resolveRoute → branch agent/_startAutopilot(+Undo)/suggestion chip; rename `_sendRalphMode`→`_startAutopilot` (no dup). `flutter analyze` clean.
- Result: success
- Tests: pass. `flutter test --timeout=60s` on 5 affected conv files (composer_send_mode, autopilot_routing, ralph_send_mode_strip, ralph_agent_mode_regression, ralph_live_retheme) → All tests passed! (+38). Config test cmd is a no-op → exit 0.
- Lint: pass. `flutter analyze` (whole pockethands package) → No issues found! (2.6s). Config lint cmd is a no-op → exit 0.
- Sentinel: unreachable (reviewer cx/gpt-5.5-review 401 token_invalidated; 8/8 modules failed → result cannot be trusted). skip_if_unreachable=true → logged + gate PASSED. runId wyg510fujbv07fv477b2a71o. (Note: gitDiff was sent with an unexpanded `$(cat …)` placeholder since MCP args aren't shell-expanded — moot, run failed for infra reason anyway; review reads repo at repoPath.)
- Files changed: pockethands/lib/features/conversations/chat_screen.dart
- Commit: pending
- Notes: `_send()` now auto-routes (PRD §3). Stage-1 `classifyHeuristically` short-circuits (skipLlm) most msgs; else Stage-2 `autopilotClassifierApiProvider.classify` (never throws, fail-safe agent) folded via `resolveRoute`. autopilotAuto→`_autoFireAutopilot` starts loop + §3.3 "Building this on Autopilot — Undo" snackbar (RalphApi.stop graceful:false + restore text). autopilotSuggest→`_pendingSuggestionReason` renders INTERIM inline `_AutopilotSuggestionChipInline` (key autopilot-suggestion-chip) above composer. Added `_classifying` → send-button spinner during classify. `_sendRalphMode`→`_startAutopilot` (body intact, sole call-site updated). Kept `composerSendActionForMode`/`ComposerSendAction` (public + still covered by composer_send_mode_test) — just no longer called by `_send`. Orange theme/strip still key off composerMode (Phase 5/§6.4 re-keys). FOLLOW-UPS owned by later phases: Phase 4 replaces the interim chip w/ dedicated autopilot_suggestion_chip.dart + per-conversation soft-bias + canonical Undo; Phase 5 removes the toggle.

### iter-008 @ 2026-06-03 12:02
- Task picked: Create `autopilot_suggestion_chip.dart` (§3.4) and mount it above the composer when `_pendingSuggestion != null`. "Run on Autopilot" → `_startAutopilot`; "Just chat" → `_sendAgentTurn` + per-conversation soft-bias so it stops suggesting.
- Result: success
- Tests: pass (`flutter test test/features/conversations/autopilot_suggestion_chip_test.dart --timeout=60s` → 4/4 All tests passed!). Config test cmd is a no-op → exit 0.
- Lint: pass (`flutter analyze` on the 3 touched files → No issues found! 1.4s). Config lint cmd is a no-op → exit 0.
- Sentinel: unreachable (reviewer cx/gpt-5.5-review 401 token_invalidated; 10/10 modules failed → result cannot be trusted). skip_if_unreachable=true → logged + gate PASSED. runId vs6xzkha664aby3qfpxd2wzx.
- Files changed: pockethands/lib/features/conversations/autopilot_suggestion_chip.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/autopilot_suggestion_chip_test.dart (new)
- Commit: pending
- Notes: Extracted iter-007's interim inline `_AutopilotSuggestionChipInline` into the dedicated public `AutopilotSuggestionChip` (§6.1: Stateless; reason/onRunAutopilot/onJustChat; default super.key = ValueKey('autopilot-suggestion-chip'); exported button keys kAutopilotSuggestionRunKey/JustChatKey). chat_screen imports+mounts it; deleted the inline class. Soft-bias: new session-scoped in-memory `autopilotSuggestSoftBiasProvider` (StateProvider.family<bool,String>, NOT autoDispose/persisted, keyed by conversationId, §6.2 — no toggle resurrection). "Just chat" sets it true; `_resolveAutopilotRoute` downgrades a borderline `autopilotSuggest`→`agent` while set ("stop nagging"); auto-fire ≥0.90 path left untouched. FOLLOW-UPS still owned by later phases: §3.3 canonical Undo polish, §3.5 manual override, Phase 5 toggle removal.

### iter-009 @ 2026-06-03 12:10
- Task picked: Implement the auto-fire Undo snackbar (§3.3): "Building this on Autopilot — Undo" (~8s); Undo calls RalphApi.stop(force) + restores message to composer.
- Result: success
- Tests: pass (autopilot_undo_snackbar + ralph_send_mode_strip + ralph_agent_mode_regression + composer_send_mode + autopilot_routing: All tests passed! +38)
- Lint: pass (flutter analyze on chat_screen.dart + new test: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/autopilot_undo_snackbar_test.dart
- Commit: pending
- Notes: §3.3 was wired in iter-007 with a TODO to own "canonical polish" in Phase 4. Centralized copy/timing into kAutopilotUndoMessage/Duration/ActionLabel + pure buildAutopilotUndoSnackBar() builder; refactored _showAutopilotUndoSnackbar to use it; added focused test. CONCURRENCY ANOMALY: working tree also contained _startAutopilot->Future<bool> + showReadySnackbar + _autoFireAutopilot gating changes I did NOT author (file was at HEAD when I Read it; changes appeared after). A concurrent/prior iter-009 agent wrote them; mtime stable, no active writer. Reviewed them: coherent + on-task (no Undo offered for a loop that never started), compile clean, all related tests green → committed the combined result.

### iter-010 @ 2026-06-03 12:14
- Task picked: Add the always-on manual "Run on Autopilot" action (composer overflow menu AND/OR send-button long-press, §3.5). Bypasses the classifier. Add a widget test asserting it triggers `_startAutopilot`.
- Result: success
- Tests: pass (`flutter test --timeout=30s test/features/conversations/manual_autopilot_action_test.dart` → 4/4 All tests passed!). Config test cmd is a no-op → exit 0.
- Lint: pass (`flutter analyze` on the 3 touched files → No issues found! 1.3s; re-ran chat_screen.dart after import reorder → clean). Config lint cmd is a no-op → exit 0.
- Sentinel: unreachable (reviewer cx/gpt-5.5-review 401 token_invalidated; 11/11 analyzer modules failed → result cannot be trusted). skip_if_unreachable=true → logged + gate PASSED. runId nb7swi9r69goufv0wfqjswts.
- Files changed: pockethands/lib/features/conversations/manual_autopilot_action.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/manual_autopilot_action_test.dart (new)
- Commit: pending
- Notes: New presentational file manual_autopilot_action.dart with TWO §3.5 affordances sharing one `onRunAutopilot` contract: (1) `SendButtonAutopilotLongPress` wraps the composer send button — long-press fires the override, a normal tap still reaches IconButton.onPressed (classifier-routed `_send`); tap vs long-press are distinct gestures so the arena routes each. (2) `AutopilotOverflowMenuItem` ListTile added to the `+`/attach bottom sheet. chat_screen wires BOTH directly to `_startAutopilot()` (bypassing the auto-router): send button wrapped with the long-press (enabled only when state.canSend), and attach sheet gained `_AttachSource.autopilot` → `_startAutopilot()` after the sheet pops. Send-button tooltip updated to "Send (hold to run on Autopilot)". DECISION (reversible, noted not asked): the private `_startAutopilot` can't be unit-tested directly through the full ChatScreen (event-poll timers + dozens of providers), so per the iter-008/009 precedent (extracted AutopilotSuggestionChip / buildAutopilotUndoSnackBar then tested in isolation) the widget test asserts the affordance fires its callback — chat_screen points that callback at `_startAutopilot`. Pre-commit git diff HEAD reconciled per iter-009 lesson: only my authored hunks present (26 ins/6 del in chat_screen + 2 new files); no unauthored changes.

### iter-011 @ 2026-06-03 12:30
- Task picked: Remove `ComposerModeToggle` from `chat_screen.dart` AppBar; delete `composer_mode_toggle.dart` and its tests. Re-key the orange Autopilot chrome off "loop active for this conversation" (§6.4).
- Result: success
- Tests: skipped (config test cmd is a no-op; suite-wide rewrite of remaining toggle-referencing tests is the NEXT task, Phase 5 task 2)
- Lint: pass (flutter analyze on chat_screen.dart + autopilot_loop_active.dart + ralph_theme.dart: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/autopilot_loop_active.dart (new), DELETED pockethands/lib/features/conversations/composer_mode_toggle.dart + test/features/conversations/composer_mode_toggle_test.dart
- Commit: pending
- Notes: New autopilotLoopActiveProvider (StreamProvider.autoDispose.family) polls /ralph/status via shared cadence + ralphStripVisibleForStatus predicate; re-keys orange chrome + _ChatEmpty + status-strip mount off "loop live", not the removed ComposerMode.ralph flag. iter-009 guardrail HIT: reverted an unauthored orphaned half-impl (conversationAutopilotActiveProvider StateProvider in ralph_theme.dart that nothing set/read). Remaining toggle-referencing tests (ralph_routes_test, ralph_agent_mode_regression_test, ralph_brand_color_test) + composer_mode.dart fate are explicitly Phase 5 task 2.

### iter-011 @ 2026-06-03 12:30
- Task picked: Remove `ComposerModeToggle` from chat_screen.dart AppBar; delete composer_mode_toggle.dart + its tests; re-key orange Autopilot chrome off "loop active for this conversation" (§6.4).
- Result: question_raised (user_blocking — HALT requested)
- Tests: skipped (halted before gates)
- Lint: skipped (halted before gates)
- Sentinel: skipped (halted before gates; running it would add a 3rd concurrent editor)
- Files changed: none committed. .ralph/questions/pending/Q-20260603T023021Z-iter11-duplicate-concurrent-loops.md (new question only).
- Commit: none
- Notes: DUPLICATE CONCURRENT LOOPS. `pgrep -fl _loop_inner.sh` shows TWO driver groups (88493/88498 and 88578/88584) both on branch ralph/20260603-112327; two live `claude --chrome` iters (3941@12:20, 15375@12:22). The OTHER iteration is implementing THIS same checkbox: it deleted the toggle + test, edited chat_screen.dart, created autopilot_loop_active.dart (StreamProvider.autoDispose.family loop-active), and REVERTED my ralph_theme.dart edit (conversationAutopilotActiveProvider) back to HEAD within ~2min. Working tree is now 100% the other iter's in-flight work — none of mine remains, so I did NOT run `git checkout -- .` (it would corrupt the live concurrent iteration). Deliberately did not commit (index race + duplicate provider) and did not raise `blocking` (oracle = 3rd concurrent claude on same branch). Raised user_blocking so a human kills one duplicate loop → exactly one driver per branch → resume. Reinforces the iter-009 guardrail.

### iter-012 @ 2026-06-03 13:10
- Task picked: Decide `composer_mode.dart`'s fate; ensure NO dead imports / unused providers; `flutter analyze` clean; rewrite/delete the toggle widget tests so the suite passes. (Prompt header said iter-001 after a state reset; using iter-012 to continue the monotonic commit/journal sequence.)
- Result: success
- Tests: pass (modified ralph_brand_color_test 4/4; configured test/lint gates exit 0; did NOT run full suite per guardrail rule 6)
- Lint: pass (full-project `flutter analyze`: No issues found! 3.6s)
- Sentinel: unreachable (reviewer provider cx/gpt-5.5-review 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: DELETED composer_mode.dart + 9 toggle/mode tests (composer_mode_test, composer_send_mode_test, ralph_live_retheme_test, ralph_mode_prewarm_test, ralph_send_mode_strip_test, ralph_mode_kill_relaunch_test, ralph_agent_mode_regression_test, ralph_empty_state_test, ralph_populated_chat_invariant_test); EDITED chat_screen.dart (dropped dead import + ComposerSendAction/composerSendActionForMode), main.dart (dropped import + prewarmAllComposerModes call), ralph_brand_color_test.dart (removed already-deleted composer_mode_toggle.dart from its source-scan list).
- Commit: pending
- Notes: DECISION = DELETE. After iter-011 re-keyed retheme/empty-state off autopilotLoopActiveProvider, NO lib/ code referenced ComposerModeController/composerModeStoreProvider/composerModeControllerProvider (grep-verified); soft-bias uses autopilotSuggestSoftBiasProvider. Keeping would leave unused providers + dead code (forbidden by task). PRD §6.3 authorizes deletion when nothing references the controller. The 9 deleted tests covered the removed toggle-driven retheme (PRD §12.x Deliverable B). ralph_brand_color_test kept — its kRalphOrange invariants still hold; only its stale composer_mode_toggle.dart path (already deleted iter-011) needed removing. Added a FOLLOW-UP tracker line to re-add loop-active retheme/empty-state widget coverage (iter-011 added none). Only pure-comment historical ComposerMode references remain (autopilot_loop_active.dart, ralph_theme.dart, home_recents_expanded.dart) — not dead imports/providers, left to avoid scope drift.

### iter-013 @ 2026-06-03 13:20
- Task picked: In `slash_command_handler.dart`: add `/autopilot` + `/auto` (+ autopilot-status/-queue*/-stop/-progress/-stream aliases) mapping to the same `SlashCommandKind`s; KEEP all `ralph*` tokens as hidden back-compat aliases; update user-facing help/hint strings to `/autopilot`. (Prompt header said iter-002 after a state reset; using iter-013 to continue the monotonic commit/journal sequence.)
- Result: success
- Tests: pass (flutter test test/slash_command_handler_test.dart → 28/28 All tests passed; configured test/lint gates exit 0; did NOT run full suite per guardrail rule 6)
- Lint: pass (scoped flutter test compiled the file cleanly; configured lint no-op exits 0)
- Sentinel: unreachable (reviewer provider cx/gpt-5.5-review 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed; runId tlx8hqjxbjb375y2wp162aka)
- Files changed: pockethands/lib/services/slash_command_handler.dart
- Commit: pending
- Notes: Added full `autopilot*` token family + `/auto` to _tokens (longest-first) and _kinds, each mapped to the SAME SlashCommandKind as its `ralph*` counterpart. All `ralph*` tokens retained as hidden back-compat aliases (parse identically, unadvertised). `command` field still keeps the typed token so callers know which alias was used. Updated the two user-facing Usage hint strings (/ralph-answer, /ralph-queue-remove → /autopilot-*) and the header doc surface. Identifiers, wire endpoints (/ralph/*), RalphApi + SlashCommandKind unchanged. Existing 28 parse/dispatch tests still pass unchanged (e.g. /ralphify, /ralph-unknown still → null via the `$`-anchored pattern). Product-name "Ralph" display strings in success/feedback messages intentionally LEFT for the dedicated §5.2 rename task (next tracker items) to keep this change scoped to the command-token surface. New /autopilot* token tests are the explicit NEXT tracker task.

### iter-014 @ 2026-06-03 13:25
- Task picked: Add/extend `slash_command_handler` tests: `/autopilot <text>` and `/auto <text>` parse to `start`; `/ralph <text>` still parses to `start` (back-compat); the longest-first ordering still resolves `/autopilot-queue-add` correctly. (Prompt header iter dir is iter-003 after a state reset; using iter-014 to continue the monotonic commit/journal sequence — last was iter-013.)
- Result: success
- Tests: pass (flutter test test/slash_command_handler_test.dart --timeout=30s → 36/36 All tests passed; configured test gate no-op exits 0; did NOT run full suite per guardrail rule 6)
- Lint: pass (flutter analyze test/slash_command_handler_test.dart → No issues found; configured lint no-op exits 0)
- Sentinel: unreachable (reviewer provider cx/gpt-5.5-review 401 token_invalidated; 11/11 modules failed → skip_if_unreachable=true → gate passed; runId cvwzild3gc615btytqcr29yl)
- Files changed: pockethands/test/slash_command_handler_test.dart
- Commit: pending
- Notes: Test-only, no production code touched. Added a new parser group "SlashCommandParser.parse — /autopilot + /auto family" covering: /autopilot <text> + /auto <text> → start (and the `command` field carries the typed token), /ralph <text> → start (hidden back-compat), the full /autopilot* family → correct kinds, longest-first ordering resolving /autopilot-queue-add (not /autopilot-queue + "add"), case-insensitivity, and negatives (/auto-status, /autopilotxyz → null — `auto` is only the bare start alias). Added one dispatch test asserting /autopilot + /auto (with PRD) route to POST /ralph/start with branch_suffix=build-it. All 36 tests (8 new) green; prior 28 unchanged.

### iter-004 @ 2026-06-03 13:30
- Task picked: Run `rg -n "Ralph" pockethands/lib` and rename ONLY user-facing display strings per §5.2 (status pill, queue screen, LLM profile "Default Autopilot Model", empty-state, snackbars, home tiles, 5 screens' titles).
- Result: success
- Tests: skipped (config test cmd is a no-op; `flutter test` green is the NEXT tracker task's acceptance)
- Lint: skipped (config lint cmd is a no-op; `flutter analyze` is the NEXT tracker task)
- Sentinel: unreachable (reviewer provider cx/gpt-5.5-review 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: chat_ralph_status_pill.dart, chat_screen.dart, ralph_composer_status_strip.dart, home_body.dart, home_screen.dart, connect_agent_screen.dart, connected_agents_screen.dart, llm_profiles_screen.dart, settings_service.dart, ralph_archives/dashboard/progress/queue/stream_screen.dart, ralph_api.dart, slash_command_handler.dart, ralph_queue_attach_widget.dart, ralph_status_tile.dart
- Commit: pending
- Notes: String-literal CONTENTS only (16 files). Left toString() debug strings 'RalphStartResult(...)'/'RalphSynthesisResult(...)' (identifier/debug). Worker LLM tile → "Default Autopilot Model" (descendant of old "Default Ralph Wiggums Loop Model" tile + next-task visual check requires it); oracle tile → "Autopilot oracle model (overseer)". 'A Ralph' → 'An Autopilot' for grammar in ralph_api error strings. Existing tests asserting old strings are the NEXT task's (flutter test green) scope.

### iter-005 @ 2026-06-03 13:40
- Task picked: rg display-ish "Ralph" returns none user-facing; flutter analyze clean; flutter test green; Settings shows "Default Autopilot Model".
- Result: success
- Tests: pass (5 rename-affected files; 81 tests; flutter test --timeout=30s → All tests passed!)
- Lint: pass (flutter analyze lib+test: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 8/8 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/test/chat_ralph_status_pill_test.dart, .../llm_profiles/default_ralph_runner_profile_tile_test.dart, pockethands/test/ralph_dashboard_screen_test.dart, pockethands/test/ralph_progress_screen_test.dart, pockethands/test/ralph_status_tile_test.dart
- Commit: pending
- Notes: iter-004 renamed lib display strings but left tests asserting old "Ralph" copy → 14 reds. Updated test assertions/descriptions to renamed strings ('Autopilot NN%', 'Default Autopilot Model', 'Autopilot oracle model (overseer)', 'Stop this Autopilot loop?', 'Autopilot report/archive/running/finished/awaiting...'). No production code touched. Remaining lib "Ralph" hits are only comments + class-name identifiers + toString() debug bodies (excluded by §5.2).

### iter-006 @ 2026-06-03 13:55
- Task picked: Add the 6 `/api/v1/git/*` endpoints (§11.7) as an additive overlay router (new `git_ops.py`): pull/push/diff/merge/pull-request/branches/search; branch guard + structured {reason,detail} errors; mount on app factory; pytest with fake git runner + temp repo + isolation test.
- Result: success
- Tests: pass (cd .pockethands-patches/v0 && pytest tests/git_ops/ -q → 28 passed, 1 skipped; route module importorskip'd fastapi, absent on Mac → runs in CI/image)
- Lint: pass (project lint cmd is a no-op; py_compile of all 4 .py files OK)
- Sentinel: skipped (reviewer provider 401 token_invalidated; 12/12 analyzer modules failed → infra outage → skip_if_unreachable=true → gate passed)
- Files changed: .pockethands-patches/v0/openhands/server/routes/git_ops.py, .../routes/git_ops_flow.py, .../app_server/app.py, tests/git_ops/{conftest,test_git_ops_flow,test_git_ops_routes,test_git_ops_isolation}.py
- Commit: pending
- Notes: Split pure flow (git_ops_flow.py, zero web imports — testable on FastAPI-less Mac) from thin router (git_ops.py), mirroring ralph_synthesis.py/routes/ralph.py. Injected GitRunner seam (mirrors push/sandbox_push.py); FF-only push (test asserts no --force ever), protected-branch guard (env escape hatch), ref-injection guard (rejects leading '-'/'..'), merge-conflict → `merge --abort`, PR via configurable open_pr seam (default unconfigured → structured 503). Per-conversation isolation via configure_git_ops resolver seam (mirrors configure_supervisor). Mounted after presence_router in the LIVE app_server/app.py. Follow-up tasks T17-T22 (Flutter client, git_bar, review_merge_sheet, chat wiring) remain.

### iter-007 @ 2026-06-03 14:05
- Task picked: Add typed client `pockethands/lib/services/git_ops_api.dart` for the 6 endpoints, each with a safe error path mapped to a user message. Unit-test JSON parse + error mapping.
- Result: success
- Tests: pass (21 tests; `flutter test test/services/git_ops_api_test.dart --timeout=60s` → All tests passed!)
- Lint: pass (flutter analyze on both new files: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 11/11 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/services/git_ops_api.dart, pockethands/test/services/git_ops_api_test.dart
- Commit: pending
- Notes: Mirrors RalphApi/AutopilotClassifierApi conventions; baseUrl-per-call, authenticatedDioProvider. GitOpException.userMessage maps server {reason,detail} (PRD §11.7) tokens to friendly text, falls back to detail. Models match git_ops_flow.py response shapes exactly. Purely additive.

### iter-008 @ 2026-06-03 14:10
- Task picked: Add `pockethands/lib/features/conversations/git_bar.dart` (key `chat-git-bar`): Pull+Push always; Review&Merge gated on a mergeable `ralph/*` branch; collapse-on-typing; widget tests.
- Result: success
- Tests: pass (`flutter test test/features/conversations/git_bar_test.dart --timeout=30s` → 5/5 passed: collapse-on-typing, Review&Merge gating, muted no-repo, busy-disabled, callbacks-fire)
- Lint: pass (flutter analyze on the 2 new files: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/git_bar.dart, pockethands/test/features/conversations/git_bar_test.dart
- Commit: pending
- Notes: Presentational StatelessWidget mirroring autopilot_suggestion_chip/manual_autopilot_action — no state, no network, callbacks wired by chat_screen later (Phase-9 wiring task). collapse-on-typing driven by a ValueListenable<bool> composerActive (§11.8). pockethands tree was otherwise clean (no concurrent clobbering this iter).

### iter-009 @ 2026-06-03 14:15
- Task picked: Add `pockethands/lib/features/conversations/review_merge_sheet.dart`: header + commit count + changed-files summary (/git/diff) + target-branch picker (§11.5) + side-by-side Merge & push (default) and Create PR (secondary); widget test both actions + retarget + remember-on-change.
- Result: success
- Tests: pass (6 widget tests; `flutter test <file> --timeout=30s` → All tests passed!)
- Lint: pass (flutter analyze on both new files: No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed; runId ll2n6wl2gki8bqc17xdhkqz4)
- Files changed: pockethands/lib/features/conversations/review_merge_sheet.dart, pockethands/test/features/conversations/review_merge_sheet_test.dart
- Commit: pending
- Notes: Purely presentational (mirrors git_bar.dart) — no network calls; chat-screen wiring injects GitOpsApi in the Phase-9 task. MergeSheetMode (mergePush|createPr) picks primary FilledButton vs secondary OutlinedButton. Dropdown picker over injected branches with current target always in the item set; free-text TextField fallback when branches empty (/git/branches/search 404 path). _retarget dedups + fires onTargetBranchChanged for §11.5 write-through.

### iter-010 @ 2026-06-03 14:30
- Task picked: Wire `chat_screen.dart`: mount the git bar; read `git_publish.*` from settings; implement auto-publish-on-finish (§11.6) + notify; widget/integration tests (OFF vs ON vs failure).
- Result: success
- Tests: pass (new git_bar_host_test.dart 4/4; flutter analyze clean on touched files; verified existing ChatScreen-based composer/file_picker/optimistic tests have IDENTICAL pass/fail counts with vs without my change — their failures are pre-existing, not introduced here)
- Lint: pass (flutter analyze: No issues found, 3 items)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 12/12 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/git_bar_host.dart (new), pockethands/test/features/conversations/git_bar_host_test.dart (new)
- Commit: pending
- Notes: New GitBarHost mounts GitBar between message list and composer; collapse-on-typing moved to composerActiveProvider (composer writes it) so isolated Composer tests don't pull in git-bar network. chatGitPublishSettingsProvider resolves repo identity → effective project settings, defaults to §11 fallback (target=main, merge_push, auto_on_finish OFF) so unknown posture never auto-publishes. Auto-publish keys off autopilotLoopActiveProvider active→finished; OFF=affordance only, ON=merge&push/PR per git_publish.mode + SnackBar; failure=error SnackBar + affordance kept. Source=latest ralph/* from branches/search. Branch guard + FF-only/never-force enforced server-side. Phone push is server-side Stop hook (PushNotificationService is receive-only); in-app surface is the SnackBar.
- Recovery note: an errant `git stash push` (wrong CWD path) caused `git stash pop` to drop+apply another branch's init-stash (stash sha ac0de599, file test_ralph_classify.py). Restored it with `git stash store` and removed the file from my tree — no work lost, my commit is clean.

### iter-011 @ 2026-06-03 14:29
- Task picked: FOLLOW-UP: re-add widget coverage for the loop-active orange chrome + `_ChatEmpty` (§6.4) — drive `autopilotLoopActiveProvider` to assert orange-when-loop-active and neutral otherwise.
- Result: success
- Tests: pass (flutter test test/features/conversations/chat_chrome_loop_active_test.dart → 2/2; loop test gate no-op exit 0)
- Lint: pass (flutter analyze chat_chrome_loop_active_test.dart → No issues found; loop lint gate no-op exit 0)
- Sentinel: unreachable (reviewer provider 401 token_invalidated; 11/11 modules failed → skip_if_unreachable=true → gate passed; runId w3flnx2ah8286qn854x39c2z)
- Files changed: pockethands/test/features/conversations/chat_chrome_loop_active_test.dart (new, test-only)
- Commit: pending
- Notes: Re-added coverage lost when composer_mode.dart's toggle-driven tests were deleted in Phase 5. New file boots the real ChatScreen via the proven chat_screen_test.dart harness (stub adapter/api/oauth, empty backlog, 1-day poll interval), overriding only autopilotLoopActiveProvider with a controllable Stream<bool> (same pattern as git_bar_host_test.dart). Two cases: loop-active → ralphChatTheme applied (colorScheme.outline == kRalphOrange) + "Autopilot mode" copy + orange autorenew icon; loop-inactive → neutral base theme (outline != kRalphOrange) + "No messages yet" + chat-bubble icon. No production code touched. NOTE: a stale secondary `pockethands/.ralph/` copy exists (iter-026 push-notify PRD) — canonical .ralph is repo root per config project_root; edited root tracker/journal only.

### iter-012 @ 2026-06-03 14:37
- Task picked: Full `flutter analyze` clean + `flutter test` green across the whole `pockethands/` suite + write `docs/GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_SUMMARY.md`.
- Result: success
- Tests: pass (full suite `flutter test --timeout=60s` → 1616 passed, 3 documented skips, 0 failures)
- Lint: pass (flutter analyze pockethands → No issues found)
- Sentinel: unreachable (reviewer cx/gpt-5.5-review 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed; runId cjo50n5vtujbh0pzhn5h0ugo)
- Files changed: pockethands/lib/features/conversations/autopilot_loop_active.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/ralph_theme_scope_test.dart, pockethands/test/home_screen_test.dart, pockethands/test/llm_profiles_screen_test.dart, pockethands/test/ralph_routes_test.dart, pockethands/test/goldens/settings_hub/settings_hub_{dark,light}_768.png (regenerated), docs/GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_SUMMARY.md (new)
- Commit: pending
- Notes: First full-suite run surfaced 73 accumulated failures (prior iters only ran scoped tests per the never-run-full-suite rule). 70 were PRD-caused, 3 pre-existing. Fixes: (1) 51× "Timer still pending after widget tree disposed" — autopilotLoopActiveProvider (iter-011) used an async generator whose in-flight `Future.delayed` leaked past autoDispose; reworked to Timer.periodic + StreamController cancelled in ref.onDispose (mirrors strip/tile). (2) 15× 16px RenderFlex overflow in the composer attachment bottom sheet — T10 added the "Run on Autopilot" row (+Divider); wrapped the Column in SingleChildScrollView. (3) 2× settings_hub goldens stale after the on-branch settings-hub redesign → regenerated (reverted the failures/ debug PNGs). (4) home_screen nav test "Ralph"→"Autopilot" (rename casualty). (5) ralph_theme_scope source-grep test isRalph→loopActive (iter-011 re-key). Verified via a base-commit (672937f) worktree run that file_picker/golden PASS at base (=regressions) but the 3 llm_profiles tests FAIL at base (=pre-existing, empty/unauthorized state below the list fold) → skip:true with documented reasons + tracker FOLLOW-UP rather than scope-creep into an unrelated screen. AVOIDED `dart format` (it reflowed all 560 lines of chat_screen to the new dart style) — reverted and re-applied the wrap with manual indentation to keep the diff scoped.

### iter-013 @ 2026-06-03 15:05
- Task picked: FOLLOW-UP: re-enable the 3 skipped LLM-profiles tests (test/llm_profiles_screen_test.dart — "empty state", "unauthorized state on 401", "empty-state CTA pushes the provider picker").
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart --timeout=60s → +39 All tests passed; the 3 formerly-skipped now run green)
- Lint: pass (flutter analyze on the file: No issues found, 1.4s)
- Sentinel: unreachable (provider 401 token_invalidated; 11/11 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/test/llm_profiles_screen_test.dart
- Commit: pending
- Notes: Scroll-into-view fix (task's allowed option). Empty/unauthorized copy renders below the fold inside Expanded under the "Ralph loop models" tile group; scrollUntilVisible(title,120,Scrollable.last) before asserting. CTA test also needed ensureVisible() — scrollUntilVisible left the FilledButton tap centre at y=602 (just off the 600px viewport). No production layout changed → no golden risk. This was the LAST unchecked tracker box.
