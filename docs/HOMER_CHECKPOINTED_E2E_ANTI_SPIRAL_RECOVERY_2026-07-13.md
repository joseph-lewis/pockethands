---
tags: [project-doc, openhandapp, homer, e2e, reliability, oracle-prime]
date: 2026-07-13
status: complete
---
# Homer Checkpointed E2E Anti-Spiral Recovery

## Summary
Homer spent roughly a day on the live-device R2.2b task because one tracker row
combined launch, transient UI, background continuity, terminal state, and five
entry points. Partial work never advanced the first unchecked row, while a
normal five-minute Flutter/Gradle startup was misclassified as a dead VM.

The recovery makes the scenario resumable and evidence-first: R2.2b is split
into bankable checkpoints, the Flutter harness waits through normal build
latency, and the loop durably escalates a non-advancing task to one real Prime
attempt before pausing with the task still unchecked.

## Root Cause
- R2.2b was too atomic for one agent iteration and offered no credit for
  independently proven phases.
- `flutter run` needed about 301 seconds to assemble/install, but VM discovery
  stopped after 60–105 seconds and later iterations relaunched a healthy build.
- The cross-iteration stuck state and Prime single-shot state could become stale
  when a supervisor amended the tracker or when the driver restarted.
- Recording Prime as attempted when it was merely scheduled could consume the
  rescue even if authentication, quota, cooldown, or the provider prevented its
  first model round.
- Legacy same-task auto-skip could check an unresolved acceptance task and
  manufacture completion.

## What Changed
- Split R2.2b into R2.2b.1–R2.2b.6 plus a final parent evidence gate.
- Kept the already-proven no-global-SnackBar checkpoint banked as R2.2b.2.
- Added dynamic tracker progress reconciliation so the dashboard reports 11/44
  after the split instead of retaining the obsolete 10/38 total.
- Counted an iteration as stuck when the same first-unchecked task remains,
  regardless of partial edits; only task advancement resets the ledger.
- Added task-scoped `prime_rescue_pending_sig`,
  `prime_rescue_attempted_sig`, and `prime_rescue_dispatch_failures`.
- Restored a pending Prime dispatch after driver/watchdog restart.
- Consumed the one-shot Prime attempt only after the iter log proves that a
  model round was served.
- Paused after three zero-round Prime dispatches, preserving the pending rescue
  for provider diagnosis instead of spinning.
- Disabled same-task auto-skip by default. It is now an explicit legacy opt-in
  through `loop.allow_auto_skip=true`.
- Cleared stuck, blocker, pending-Prime, attempted-Prime, and dispatch-failure
  state when the first unchecked task genuinely changes.
- Changed live-E2E project thresholds to three non-advancing attempts or
  45 minutes before escalation.
- Extended managed Flutter startup discovery to 600 seconds and treated a live
  launcher younger than 900 seconds as still starting.
- Added VM URI extraction for both HTTP and WebSocket announcements and reused
  a late URI without killing/relaunching the process.
- Added fresh-start logcat discovery: correlate the VM announcement to the
  PocketHands Android PID, reuse/create its ADB forward, and call `/getVM`.
- Persist `healthy:true` only after `/getVM` returns a VM response.
- Bound stale-process cleanup to a matching PID start identity, Flutter command,
  and target device, preventing a recycled PID from being killed.
- Restricted loop-level Prime failover to the configured Prime chain; an empty
  Prime fallback list no longer inherits worker fallbacks.
- Required both a Prime-tagged API dispatch and a completed model round before
  consuming the task's durable one-shot rescue.
- Replaced presentation-log matching with a structured
  `role=oracle_prime`, `outcome=ok`, iteration-matched call receipt.
- Made verifier REOPEN rescues durable and rejected `ALL_DONE` deterministically
  whenever any tracker row remains unchecked.
- Made explicit `oracle_prime.enabled=false` authoritative and enabled Prime
  explicitly for this recovery run.
- Preserved numeric Flutter state correctly, avoided rebinding foreign ADB
  forwards, and required scenario resume fields with stable correlation IDs.
- Added an iteration-scoped `select_task` receipt plus before/after tracker
  snapshots. A successful skipped-forward checkpoint now freezes the blocked
  first task's retry history instead of falsely counting as another attempt on it.
- Added a durable task-signature circuit breaker after a served Prime rescue
  cannot advance the same task. `awaiting_input` is now a watchdog terminal halt,
  manual starts fail closed, and `--resume-blocked` grants one explicit retry.
- Split R2.2b.4 again into observable-baseline, background/lock, force-stop, and
  deep-link checkpoints after iteration 261 proved that lifecycle screenshots
  without a live correlated loop cannot satisfy the combined acceptance row.
- Fixed the Android `oh://` collision: conversation links are host-scoped to
  MainActivity while OAuth hosts remain on flutter_web_auth_2 CallbackActivity.
  Added an injectable app-links listener and focused routing regression tests.

## Architecture / Design Decisions
The tracker is the progress boundary. Long jobs persist a scenario phase and
may span iterations, but a task is complete only when its named physical-device
evidence passes. File edits alone do not reset the same-task ledger.

Prime uses a two-phase durable state:
1. `pending` means the next iteration owes the task a Prime rescue.
2. `attempted` means Prime actually served at least one model round.

This avoids both failure modes: losing a rescue on restart and repeatedly
charging Prime for the same task. Provider unavailability has its own bounded
counter and cannot masquerade as a failed task attempt.

Exhaustion is not evidence. Acceptance and live-E2E tasks remain unchecked on
failure. A diagnostic pause is preferable to a green but false tracker.

## Key Files
- `docs/GOCODE_LIVE_E2E_COMPLETION_RECOVERY_PRD_2026-07-11.md`
- `~/.cursor/skills/homer/scripts/_common.sh`
- `~/.cursor/skills/homer/scripts/_loop_inner.sh`
- `~/.cursor/skills/homer/scripts/homer_state_guard.py`
- `~/.cursor/skills/homer/tests/prime_rescue_persistence_test.py`
- `~/.cursor/skills/homer/tests/state_guard_test.py`
- Live worktree `scripts/e2e_harness.sh`
- Live worktree `tests/scripts/test_e2e_harness.sh`
- Live worktree `.homer/tracker.md`, `.homer/config.json`, and
  `.homer/e2e-runtime/scenario.json`

## Testing / Verification
- Shell syntax passed for `_common.sh`, `_loop_inner.sh`,
  `e2e_harness.sh`, and its regression test.
- Ten focused Python tests passed for state reconciliation and durable
  pending/attempted Prime behavior.
- Four harness regressions passed:
  - wait for an HTTP-form VM announcement and persist the WebSocket URI;
  - reuse a live startup when its VM URI appears late;
  - recover a fresh-start logcat-only URI through ADB forwarding and `/getVM`;
  - reject an announced URI whose `/getVM` endpoint is unreachable.
- Prime receipt tests reject worker-only attribution and incomplete
  Prime-tagged calls; only a Prime-tagged completed round consumes the rescue.
- The deterministic completion guard rejects agent-reported `ALL_DONE` while
  unchecked rows remain, independent of verifier availability.
- Task-ledger regressions cover task A remaining unchecked while an `ITER_OK`
  completes independent task B, genuine A failures, A advancement, legacy
  missing receipts, and invalid selection receipts.
- Python compilation and JSON validation passed.
- `homer_run.sh --dry-run` resolved the intended worktree, model, endpoint,
  33 unchecked tasks, and 44 total tasks.
- Seventeen focused global Homer tests passed, including one-shot circuit
  override, task-scoped persistence, state reconciliation, and watchdog refusal
  to revive `awaiting_input`.
- Forty-three focused Flutter deep-link/push tests passed, targeted analysis
  reported no issues, iOS plist validation passed, and Android's merged debug
  manifest built successfully.
- Sentinel was invoked, but its configured reviewer provider returned HTTP 401
  (`API key required for remote API access`), so no trusted Sentinel verdict was
  available.

## Dependencies / Side Effects
- New Homer runs inherit evidence-first no-auto-skip behavior. A deliberately
  skippable non-acceptance queue must opt in explicitly.
- The shared loop file has historical Ralph/Autopilot copies. This repair is
  authored and verified on the active Homer lineage; porting it to production
  Autopilot should be a targeted follow-up because runner mechanics differ.
- The live loop must be restarted to repin the updated scripts into
  `.homer/bin`; an already-running snapshot never picks up global script edits.
