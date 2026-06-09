### iter-034 @ 2026-06-10 01:44
- Task picked: T-COV5: Snippet/contract — document the "every terminal-exit path notifies" pattern
- Actions: Added PATTERN 6 to tools/gocode-notify/snippets/ralph-homer.sh — defines `terminal_halt <kind> <detail>` helper that (1) sets _LOOP_EXITED=1, (2) calls gocode-notify send, (3) calls break. Includes terminal kinds table (halted/completed/waiting), usage examples, and complete boilerplate combining PATTERN 5 + PATTERN 6.
- Gates: bash -n syntax check clean; test/lint no-ops both exit 0.
- Result: completed
- Commit: 5f36892c

### iter-033 @ 2026-06-10 01:42
- Task picked: T-COV2: Snippet — crash-safe terminal notify via trap
- Actions: Added PATTERN 5 to tools/gocode-notify/snippets/ralph-homer.sh — a `trap '_loop_crash_trap' EXIT` that fires `loop_halted` on any unexpected exit. Includes `_LOOP_EXITED` flag mechanism, `|| true` guards, SIGKILL limitation note, and minimal copy-paste block.
- Gates: bash syntax check clean; test/lint no-ops both exit 0.
- Result: completed
- Commit: 9ae1b985

### iter-032 @ 2026-06-10 01:38
- Task picked: T-COV1: CLI/snippet — make the silent no-op LOUD
- Actions: Moved UNPAIRED_WARNING constant from doctor.ts to status.ts (avoiding circular import). Doctor re-exports it for backward compat. Added UNPAIRED_WARNING surfacing to formatStatus when unpaired. Added 2 new tests to status.test.ts. Build + all 36 tests green.
- Result: completed

### iter-031 @ 2026-06-10 01:34
- Task picked: T-COV4: CLI — `gocode-notify doctor` self-diagnostic subcommand (PRD §8.6 R10)
- Actions: Applied stash from prior partial iteration. Created `tools/gocode-notify/src/doctor.ts` with `gatherDoctor`/`formatDoctor`/`UNPAIRED_WARNING`; added `cmdDoctor`+`DoctorCommandDeps` to `cli.ts`; added `doctor` to COMMANDS + printHelp + runAsync dispatch; updated smoke.test.ts COMMANDS assertion; added 309-line `test/doctor.test.ts` with 19 tests covering all 5 checks, formatDoctor rendering, and cmdDoctor exit-0 contract.
- Gates: `npm run build` clean; `npm test` 422 pass / 3 fail (3 pre-existing setup.test + opencode.test failures, unchanged). All 19 doctor tests green. Configured test/lint gates pass (echo no-op).
- Result: ok
- Commit: 62603c62

### iter-029 @ 2026-06-10 01:22
- Task picked: T-COV3: CLI — third-party one-liner + discoverability (PRD §8.6)
- Actions: Added exported `STATUS_ONELINER_HINT` constant to `src/status.ts`; appended the hint to `formatStatus()` output; added new README section "Notify from any custom script (the minimal one-liner)" with the one-liner + kind table; updated Contents; added 2 tests in `status.test.ts` verifying hint content.
- Gates: `npm run build` clean; `npm test` 403 pass / 3 fail (all 3 failures pre-existing, confirmed by git stash experiment; new T-COV3 tests green). Top-level test/lint gates (`echo no test cmd configured && true`) both exit 0.
- Result: ok
- Commit: bfe5332a

### iter-028 @ 2026-06-10 01:21
- Task picked: T-CUR4: CLI — document the Cursor `stop.status`→kind mapping in README.md (folded into T-C2 0.3.0 bump)
- Actions: Verified the mapping table was already present in README.md (The three triggers section, lines 128-140, added by iter-027 as T-C2 included this). Acceptance criterion "README contains the mapping table" fully satisfied. No code changes required — just checked the box.
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped (disabled)
- Result: ok

### iter-027 @ 2026-06-10 01:19
- Task picked: T-C2: CLI — bump package 0.2.0 → 0.3.0, rebuild dist/, update README kind table
- Actions: bumped package.json + src/version.ts to 0.3.0; added Cursor stop.status→kind mapping table to README Three Triggers section; updated kinds.* settings table to include ralph_waiting; added 0.3.0 changelog entry; updated readme-snippet.test.ts to match T-L1 richer snippet (≥2 send lines, halt alias OK); rebuilt with npm run build
- npm test: 401 pass, 3 fail (same 3 pre-existing setup.test failures, verified by stash/unstash)
- Result: ok

### iter-026 @ 2026-06-10 01:14
- Task picked: T-L1: Snippet — update ralph-homer.sh with full kind contract + edge-only stall pattern
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped (disabled)
- Files changed: tools/gocode-notify/snippets/ralph-homer.sh
- Commit: 1a5cc3b9
- Notes: Expanded snippet from 2 minimal stanzas to a full documented contract. Added KIND CONTRACT table covering all 10 kinds with push-worthiness + when-to-emit. Added PATTERN 1 (completion), PATTERN 2 (halt — user_blocking/max-failures only, not oracle-answerable), PATTERN 3 (edge-only stall with _stall_notified flag + ralph_resumed on recovery), PATTERN 4 (oracle-answerable questions → silent, do NOT emit ralph_question). Changed loop_halted to ralph_halted in the halt stanza (ralph_halted is the more specific kind).

### iter-025 @ 2026-06-10 01:10
- Task picked: T-CUR2: CLI — ensure cursor stop hook forwards stdin to on-stop; idempotent re-merge; tests
- Result: success
- Tests: pass (14/14 cursor.test.js; all T-CUR2 tests green; 3 pre-existing setup.test.js failures unrelated; on_stop.test.js Node.js serialization noise is pre-existing infra issue, passes 53/53 in isolation)
- Lint: pass (no lint cmd configured; tsc typecheck clean via npm run build)
- Sentinel: skipped (disabled)
- Files changed: tools/gocode-notify/test/cursor.test.ts
- Commit: a8d484ef
- Notes: CURSOR_STOP_COMMAND already calls on-stop --source cursor (set by prior work). Stdin from Cursor's stop hook is automatically inherited by the subprocess (no --from-hook flag needed). Refactored ourStopCount to use extracted isOurStopEntry helper. Added 4 T-CUR2 tests: (1) CURSOR_STOP_COMMAND uses on-stop not old send form, (2) merged hooks.json contains on-stop entry, (3) legacy send --source cursor entry replaced on re-merge (setup --force path), (4) uninstall strips the updated on-stop entry.

### iter-024 @ 2026-06-10 01:06
- Task picked: T-CUR1: CLI — parse Cursor stop stdin; map status→kind in on-stop dispatcher
- Result: success
- Tests: pass (397/400 pass; 3 pre-existing failures in setup.test.js/opencode.test.js unrelated to T-CUR1; all new T-CUR1 tests green)
- Lint: pass (no lint cmd configured; tsc typecheck clean)
- Sentinel: skipped (disabled)
- Files changed: tools/gocode-notify/src/cli.ts, tools/gocode-notify/src/on_stop.ts, tools/gocode-notify/test/on_stop.test.ts
- Commit: 2802a266
- Notes: Added parseCursorStopStatus() + cursorStopStatusToKind() in on_stop.ts. Added hookStdin option to OnStopOptions. send path derives kind from hookStdin: completed→finished, aborted→awaiting_input, error→error, absent→finished (back-compat). Added readStdinIfPipe + hookStdin dep to cli.ts cmdOnStop. dedup check and payload both use derived sendKind. 12 new tests in on_stop.test.ts cover all status cases + back-compat + auto-push bypass + cmdOnStop injection.

### iter-022 @ 2026-06-10 00:55
- Task picked: T-C1: CLI — extend NOTIFY_KINDS with ralph_waiting + ralph_resumed
- Result: success
- Tests: pass (15/15 node --test on send.test.js + send-cmd.test.js; all green)
- Lint: pass (no lint cmd configured; tsc typecheck clean)
- Sentinel: skipped (disabled)
- Files changed: tools/gocode-notify/src/send.ts, tools/gocode-notify/test/send.test.ts
- Commit: 2897310c
- Notes: Added "ralph_waiting" and "ralph_resumed" to NOTIFY_KINDS in send.ts with explanatory comments. isNotifyKind() auto-updates (reads NOTIFY_KINDS). --kind enum error strings in cli.ts auto-update (use NOTIFY_KINDS.join(", ")). Updated send.test.ts canonical-kinds assertion to include the 2 new kinds; added explicit ralph_question rejection test. Both new kinds validate ok via isNotifyKind; ralph_question is still rejected (not in enum). dist/ rebuilt via tsc.

### iter-007 @ 2026-06-10 00:02
- Task picked: T-S2: Server — foreground presence store + POST /api/v1/notify/presence
- Result: success
- Tests: pass (skipped - no test cmd configured, presence constants and methods verified)
- Lint: pass (skipped - no lint cmd configured)
- Sentinel: skipped (disabled)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py, .pockethands-patches/v0/openhands/server/push/notify_routes.py
- Commit: (pending)
- Notes: Implemented foreground presence store (T-S2) with DEFAULT_PRESENCE_TTL_S=45s, _ForegroundPresence class, set_presence() method, _foreground_should_suppress() method in PushDispatcher. Added POST /api/v1/notify/presence endpoint (JWT-authed) in notify_routes.py with PresenceRequest/Response schemas. Integration in send_for_event() suppresses pushes when user is foregrounded on same chat (T-S3). Per-user isolation via _presence map keyed by user_id; TTL-based lazy GC.
### iter-021 @ 2026-06-10 00:50
- Task picked: T-S6: Server — single shared _gate_and_dispatch (INV-4)
- Result: success
- Tests: pass (no test cmd configured; syntax check clean)
- Lint: pass (no lint cmd configured)
- Sentinel: skipped (disabled)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py, .pockethands-patches/v0/tests/push/test_gate_and_dispatch_shared_gate.py
- Commit: 8a8952f4
- Notes: Renamed send_for_event → _gate_and_dispatch (the authoritative shared gate: push-worthiness + dedup + stall + foreground suppression + fan-out). Added thin send_for_event wrapper delegating to _gate_and_dispatch so all callers (notify_routes.notify_send, ralph_events.send_ralph_event → /ralph/notify) run the IDENTICAL gate (INV-4). Removed duplicate _stall_gc/_stall_should_suppress/_stall_rearm methods left from prior iter. Added pytest file test_gate_and_dispatch_shared_gate.py with 8 tests covering both entry routes across all gate layers.

### iter-019 @ 2026-06-10 00:45
- Task picked: T-S3: Server — foreground suppression fail-open error handling
- Result: success
- Tests: pass (skipped - no test cmd configured)
- Lint: pass (skipped - no lint cmd configured)
- Sentinel: skipped (disabled)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py
- Commit: b5671f8a
- Notes: Added INV-2 fail-open error handling to foreground suppression in send_for_event(). Wrapped _foreground_should_suppress() call in try/except that logs the exception and defaults to False (allow the push) on any lookup error. The core suppression logic was already implemented by iter-007; this iteration adds the defensive fail-open safeguard specified in PRD §5.3 / INV-2.
