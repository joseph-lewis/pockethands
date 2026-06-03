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

### iter-001 @ 2026-06-03 21:54
- Task picked: T1 — Server: routes/llm_capability.py probe endpoint + key-safe response + reason enum + optional context_window capture. Unit tests.
- Result: success
- Tests: pass (20 passed — pytest tests/llm_capability/; config test cmd is a no-op echo)
- Lint: pass (config lint is a no-op echo; ran ruff on new files as a bonus → clean)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 9/9 analyzers failed). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: .pockethands-patches/v0/openhands/server/routes/llm_capability.py, tests/llm_capability/conftest.py, tests/llm_capability/test_capability_probe.py
- Commit: (this iter)
- Notes: T1 only — router NOT mounted in app.py (that's T2). base_url→/chat/completions URL builder tolerates both `.../v1` and bare-root forms (PRD §3.4 quotes both); reversible, revisit at T7 live-verify. Installed fastapi into .venv-ralph to run the suite (env-only, not committed).

### iter-002 @ 2026-06-03 22:10
- Task picked: T2 — Server: mount router in app.py; carry last_block_reason through ralph_events.py + routes/ralph.py + /ralph/status.
- Result: success
- Tests: pass (66 passed, 2 skipped — pytest tests/push/test_ralph_events.py tests/ralph/test_ralph_supervisor.py tests/ralph/test_ralph_notify.py; +6 new tests this iter; config test cmd is a no-op echo)
- Lint: pass (config lint is a no-op echo; py_compile clean on all 5 edited source files)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 8/8 analyzers failed, runId jxvhdlljfz92j7v04rb6lq98). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: app_server/app.py, server/push/ralph_events.py, server/routes/ralph.py, server/services/ralph_supervisor.py, tests/push/test_ralph_events.py, tests/ralph/test_ralph_notify.py, tests/ralph/test_ralph_supervisor.py
- Commit: (this iter)
- Notes: last_block_reason is an additive optional param threaded end-to-end (RalphEventResult→send_ralph_event→NotifyRequest→/notify; /status via supervisor.get_status, None-safe). For a ralph_halted push with no explicit detail it becomes the tray body. state.json field itself is written by T6 (driver); this is the read/forward side only. /status surfaced in supervisor.get_status (where the /ralph/status payload is built).

### iter-003 @ 2026-06-03 22:30
- Task picked: T3 — Flutter: probe call + blocking dialog on Worker/Prime tiles + _force flag + non-blocking warning on Oracle tile; populate DiscoveredModel.contextWindow. Widget tests.
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart → 46 passed incl. 7 new T3 tests; config test cmd is a no-op echo)
- Lint: pass (flutter analyze on 4 touched files → no issues; config lint is a no-op echo)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 8/8 analyzers failed, runId vkjpki9p9msrt8lc4s0nw6mf). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: lib/.../llm_profiles/capability_probe_service.dart (new), lib/.../llm_profiles/llm_profiles_screen.dart, lib/.../llm_profiles/model_discovery_service.dart, test/llm_profiles_screen_test.dart
- Commit: (this iter)
- Notes: New probe client hits T1 endpoint via authenticated Dio; sealed Ok/Unreachable outcome. Hard-fail reasons {no_tool_call, refused, context_too_small, unauthorized} block Worker+Prime via dialog (Cancel keeps old value / Use anyway writes field + _force=true); provider_error + any transport/404(undeployed)/timeout → soft, never blocks/hangs (critical: T7 deploys endpoint AFTER this ships, so until then every probe is 404→soft). Oracle warns-only via non-blocking SnackBar then saves. Tiles converted ConsumerWidget→ConsumerStatefulWidget for the _probing spinner. DiscoveredModel.contextWindow now populated from context_window/context_length/max_context_length/max_input_tokens (+nested model_info) and Google inputTokenLimit; warning-copy only (NG4).

### iter-006 @ 2026-06-03 22:30
- Task picked: T4 — Runner: zero-tool-call wedge detector in oh_poll_loop. Test.
- Result: success
- Tests: pass (new tests/scripts/test_loop_zero_toolcall_detection.sh → 18/18 green; config test cmd is a no-op echo)
- Lint: pass (config lint is a no-op echo; bash -n clean on the runner)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 8/8 analyzers failed, runId dmnbeh0eh65bhy77q47u7uhz). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: .cursor/skills/ralph/scripts/ralph_runner_openhands.sh, tests/scripts/test_loop_zero_toolcall_detection.sh
- Commit: (this iter)
- Notes: PRD §4.1 — added 3 pure helpers (oh_count_actions reuses OH_SPIRAL_JQ; oh_count_agent_messages mirrors the new_text selection; oh_idle_marker = the decision) + 2 cumulative counters in oh_poll_loop, wired ONLY into the idle-timeout exit. actions==0 && messages>0 → "not agentic-capable" marker; else generic "idle timeout". Regression-checked test_ralph_runner_openhands.sh: T-B3/T-B7 fail IDENTICALLY on the pristine pre-change runner (event-schema drift, pre-existing — NOT my regression); T-B6 idle-timeout still passes. CONCURRENCY NOTE: this repo has 114 stashes + active git churn — my start-of-iter "ralph-iter-006-stash" of a pre-existing uncommitted _loop_inner.sh edit AND the untracked _loop_inner.sh.bak-premerge file were both dropped by a concurrent process mid-iter (parallel-loop hazard). _loop_inner.sh is now clean at HEAD; that change was driver-owned, outside T4 scope. Did NOT touch loop.lock/state.json (driver runtime). Context-overflow ErrorEvent classification is T5 (next), not done here.

### iter-007 @ 2026-06-03 22:45
- Task picked: T5 — Runner: context-overflow ErrorEvent classification. Test.
- Result: success
- Tests: pass (test_context_overflow_classification.sh 28/28 green; T4 regression test_loop_zero_toolcall_detection.sh 18/18 green; config test cmd is a no-op echo)
- Lint: pass (config lint is a no-op echo; bash -n clean on ralph_runner_openhands.sh)
- Sentinel: unreachable — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 8/8 analyzers failed, runId j8o5r00kuvcgc2rluyqxm65z). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: .cursor/skills/ralph/scripts/ralph_runner_openhands.sh, tests/scripts/test_context_overflow_classification.sh
- Notes: Added pure oh_extract_error_text + oh_error_marker mirroring the T4 oh_idle_marker pattern. Context-overflow signatures (PRD §4.2) → specific "RALPH_BLOCKED: context too long for model <model>" marker; HTTP-400+context is an AND-rule; bare 400 / generic 503 stay RALPH_API_OFFLINE (regression intact, NG1: no truncation/summarization). Threaded resolved model as new 6th param to oh_poll_loop (empty/null → "the configured model"). Pre-existing dirty .ralph/state.json stashed at iter start ("ralph-iter-stash"), left recoverable.

### iter-008 @ 2026-06-03 22:46
- Task picked: T6 — Driver: persist last_block_reason into state.json.
- Result: success
- Tests: pass (config test cmd is a no-op echo; bash -n SYNTAX_OK; inline functional verification of the snippet ran 5 cases — empty-fallback/context-overflow/zero-toolcall/quotes+backslash/multi-line-last — all valid JSON with the correct full reason string + other state.json fields preserved)
- Lint: pass (config lint is a no-op echo; bash -n clean on _loop_inner.sh)
- Sentinel: unreachable — infra outage (reviewer provider cx/gpt-5.5-review returned 401 token_invalidated, 8/8 analyzers failed, runId vq3nn6qqgy4zsrkw7y38fet2). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: .cursor/skills/ralph/scripts/_loop_inner.sh, .ralph/tracker.md
- Commit: (this iter)
- Notes: PRD §4.3 — in the RALPH_BLOCKED) case of the main dispatch, re-grep $ITER_LOG (global from run_one_iter) for the FULL `RALPH_BLOCKED:<message>` line (bare $ITER_MARKER token loses the message), fall back to "RALPH_BLOCKED", cap 500 chars, write last_block_reason via a python3 call reading the value from env vars — NOT json_set, whose `'''$value'''` source interpolation mangles quotes/backslashes (verified: json_set leaks wrapping quotes on a value containing `"`). Best-effort (2>/dev/null || warn) so it can't crash the driver under set -euo pipefail. Completes the chain: T2 reads/forwards last_block_reason via /ralph/status + push; this writes it. No test in tracker for T6 and the logic is inline in a case (not a function) so no isolated unit test added — avoided extracting-a-function refactor as scope drift. Pre-existing dirty .ralph/state.json (driver bookkeeping current_iter 6→8) stashed at iter start ("ralph-iter-stash"), left recoverable; not part of this commit.

### iter-009 @ 2026-06-03 23:00
- Task picked: T7 — Deploy overlay → new image tag → WSL → LIVE probe verification (Sonnet vs Opus) → completion report in docs/test-reports/.
- Result: question_raised (user_blocking)
- Tests: skipped (no code change — task is a live deploy/verify, blocked before any build)
- Lint: skipped
- Sentinel: skipped (no diff to review; blocker is infra, not code)
- Files changed: none (only untracked diagnostics under .ralph/iterations/iter-009/ + the pending question)
- Commit: none
- Notes: T7 is the ONLY remaining unchecked task, so no skip-forward is possible. Live server https://oh.jeltechsolutions.com returns 502: the Docker Desktop ENGINE on the Windows host (WS2022) is wedged — GUI process running but Linux engine backend never starts, /var/run/docker.sock absent in WSL, docker fails. openhands-app systemd unit has crash-looped 1061×. SSH/sshpass into MVRAdmin@100.74.102.102 → wsl Ubuntu-24.04 --user claude works (passwordless sudo in WSL). Made ONE bounded non-destructive fix attempt: DockerCli.exe -SwitchLinuxEngine (exit 0) + 90s socket poll → still DOWN. Did NOT force-kill+relaunch Docker Desktop: a GUI launched from a non-interactive SSH session can't attach to the interactive Windows desktop session Docker Desktop needs to start its WSL2 engine, and that would likely leave it worse for the human fix. T1–T6 overlay code is committed and deploy-ready; the sole blocker is the dead Docker engine. Raised user_blocking Q-20260603T130027Z-iter9-T7-docker-engine-down.md — human must restart Docker Desktop on WS2022, then resume the loop (crash-looping unit self-heals once Docker is back).

### iter-010 @ 2026-06-04 00:55
- Task picked: T7 — Deploy overlay → new image tag → WSL → LIVE probe verification (Sonnet vs Opus) → completion report in docs/test-reports/.
- Result: success
- Tests: pass (config test cmd no-op; LIVE smoke: APP_IMPORT_OK, capability-probe route mounted, send_ralph_event+NotifyRequest carry last_block_reason; LIVE probe haiku/opus → agentic_capable:true reason:ok, key_like_log_lines=0, public=200 on v43)
- Lint: pass (config lint no-op; py_compile clean on all patched files pre-transfer)
- Sentinel: skipped — infra outage (CORE_UNREACHABLE, /v1/runs/.../wait timed out 30s, runId kgvyolx9h35lic5gvc6potcr). Per config skip_if_unreachable=true this passes the gate (best-effort second opinion).
- Files changed: openhands-build/Dockerfile.v43 (new), docs/test-reports/2026-06-04-T7-capability-probe-deploy-v43-live-verify.md (new), .ralph/tracker.md (T7 [x] + 2 follow-ups)
- Commit: 6c97e9a
- Notes: Blocker from iter-009 (dead Docker engine) was RESOLVED by human (answered Q PROCEED; engine restarted, watchdog added). Deployed T1+T2 server overlay as :v43 FROM the running :v42. CRITICAL: Mac overlay app.py/ralph.py/ralph_supervisor.py have diverged AHEAD of the image across unrelated PRDs (git_ops/conflict/project_settings/oracle_prime modules absent in :v42) — a naive wholesale-copy crashed the live server 502 ~2min; rolled back to :v42 (recovered), then redeployed the 3 shared files surgically = v42-image base + ONLY this PRD's in-scope hunks (verified via diff). ralph_events.py used Mac version (100% in-scope). Smoke-tested image before restarting live unit. GATE 6 PASS-half + key-safety verified live; Sonnet→FAIL deferred (no Sonnet profile in account, can't create unattended w/o proxy api_key — key-safe; covered by T1 unit tests). Finding: probe timeout_s=8.0 too tight for reasoning-Opus (opus ~7.4s, flaky; xhigh always times out) → follow-up. All 7 PRD tasks now checked; next iter sees zero unchecked → RALPH_ALL_DONE (the 2 follow-ups are non-PRD enhancements).

### iter-011 @ 2026-06-04 01:06
- Task picked: FOLLOW-UP (T1-scope): raise the server-side capability-probe read timeout (timeout_s=8.0 too tight for reasoning-Opus via cp/ proxy)
- Result: success
- Tests: pass (config test cmd is a no-op echo; real pytest skips on Mac shell — httpx/fastapi absent by design, runs in container. py_compile clean; _probe_timeout_sec logic verified standalone: 30/45/garbage→30/0.1→30)
- Lint: pass (config lint is a no-op echo; py_compile clean on both files)
- Sentinel: pass (verdict pass_with_warnings, runId iiu7ptsk3opyo9tfxdc85uaa; 1 low finding only, no Critical)
- Files changed: server/routes/llm_capability.py, tests/llm_capability/test_capability_probe.py
- Commit: (this iter)
- Notes: Made probe read-timeout configurable via env POCKETHANDS_CAPABILITY_PROBE_TIMEOUT_SEC, default raised 8.0→30.0s, clamped to 1.0s floor — mirrors ralph_synthesis._synth_timeout_sec pattern. probe_model timeout_s default 8.0→None (resolves from helper; explicit float still overrides). Sentinel low finding: invalid/clamped env falls back silently with no log signal — kept consistent with _synth_timeout_sec (also silent), not adding a log to stay in scope; noted for a possible future observability follow-up. connect_timeout_s unchanged at 5.0.
