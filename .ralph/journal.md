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

### iter-001 @ 2026-06-02 02:30
- Task picked: T0_HOST_REACHABLE: Confirm the WSL host is reachable and has >5GiB free; run §7.1 paused-container cleanup; record before/after.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass_with_warnings (runId y52580ybdl9nof8q1w4yztt7; 3 low/med warnings, 0 critical; addressed the 2 docker-ps-wc-l report findings by appending exact output)
- Files changed: docs/test-reports/2026-06-02-T0-host-reachable.md, .ralph/tracker.md
- Notes: Initial probe failed — Tailscale was STOPPED on this Mac (not the remote host). Public health URL was 200 throughout. Self-healed with `Tailscale up`; host mvrassist-com (100.74.102.102) came online, SSH OK. 19GiB free (>5GiB), 3 stopped agent-server containers, 0 paused (PRD's historical 40-container condition not present). Sentinel's "should have halted" finding noted but disagreed: host became reachable after restoring local Tailscale, so halting would have been wrong. Future iters: run `Tailscale up` before treating 100.74.102.102 as unreachable.

### iter-002 @ 2026-06-02 02:40
- Task picked: T1_ISOLATE_MODEL_VS_SDK — repro §4 with a tool-requiring prompt against sonnet + opus; resolve model strings; verdict model-specific vs SDK-wide.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass_with_warnings (runId piv96k4tmguu0yd7nxtqj6vx; 2 low, 0 critical). Addressed finding-1 (raw evidence not committed) by appending a redacted raw-event appendix + committing t1_evidence.sh generator. Finding-2 (host/IP/URL in report) left as-is: identical operational details are already committed in .ralph/prd.md §8 and prior reports; not a credential leak.
- Files changed: docs/test-reports/2026-06-02-T1-isolate-model-vs-sdk.md, .ralph/tracker.md
- Notes: VERDICT = MODEL/PROXY-SPECIFIC, routes to T3 (not T4). Resolved: sonnet=openai/cp/claude-sonnet-4-7, opus=openai/cp/claude-opus-4-7. The PRD "zero-events/stuck-running" wedge did NOT reproduce — send-message now returns 200 in <1s (async) and both convs reach finished/idle. Opus does a real tool turn (ActionEvent terminal + ObservationEvent). Sonnet returns text-only, 0 ActionEvents (cp/claude-sonnet-4-7 not surfacing OpenAI tool_calls) — matches PRD §3 prime hypothesis. Created 2 sandboxes, docker rm -f'd both (no leak, count back to 3). MEASUREMENT GOTCHA: events/search caps limit<=100; my first query used limit=200 -> validation error -> spurious WEDGED in raw run log; corrected via re-probe.

### iter-003 @ 2026-06-02 02:55
- Task picked: T2_CAPTURE_LLM_RESPONSE — capture the raw /chat/completions response the agent fails to act on; confirm tool_calls presence/schema + finish_reason.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass_with_warnings (runId u3frfhmc3obdmoyjciotre1r; 0 critical; 2 medium = "literal in-sandbox DEBUG not done, proxy-boundary substituted" + 2 low = "scratch artifacts gitignored not committed" / "report discloses cred file paths"). Addressed: rewrote the "committed artifacts" claim to say they're local/gitignored (payloads already inline), genericized credential-file-path prose, added a live-sandbox corroboration paragraph + a FOLLOW-UP tracker line for the optional byte-exact in-sandbox DEBUG dump.
- Files changed: docs/test-reports/2026-06-02-T2-capture-llm-response.md, .ralph/tracker.md (T2 [x] + new FOLLOW-UP line)
- Notes: ROOT CAUSE found — the cp/* models on ai2.jeltechsolutions.com are a Claude-Code-CLI PTY bridge (_claude_pty block, claudepty-pool sockets, refusals cite /clear & /effort high). PRD §3 prime hypothesis ("proxy omits/malforms tool_calls") REFUTED: benign prompts get well-formed OpenAI tool_calls (finish_reason=tool_calls) from BOTH models. Failing path: a realistic OpenHands agent system prompt makes the CLI-backed model flag it as prompt-injection/impersonation and REFUSE -> finish_reason=stop, tool_calls=null (both sonnet AND opus refuse the full agent framing; explains iter-002's borderline non-determinism). Routes to T3 but reframes it: NOT "add price entry" — instead route OpenHands profiles to a raw Anthropic-API model OR neutralize the impersonation framing in the bridge. Created 0 sandboxes (probed proxy directly); agent-server count 3 unchanged, 0 running, no leak. 19GiB free.

### iter-004 @ 2026-06-01 17:08
- Task picked: T3_FIX_PROXY_OR_MODEL — fix proxy/model so OpenHands tool turns complete.
- Result: question_raised
- Tests: skipped (question path — no code change)
- Lint: skipped
- Sentinel: skipped (no diff to review; question path)
- Files changed: .ralph/questions/pending/Q-20260601T170852Z-iter4-T3-fix-direction.md, .ralph/journal.md
- Commit: none
- Notes: Raised `blocking` Q for T3. T2(iter-003) REFUTED T3's literal premise — the cp/* "proxy" is a local Claude-Code-CLI PTY bridge (/home/claude/claude-pty-bridge, ~7300 LOC, backs ALL ai2 Claude usage); it already returns well-formed OpenAI tool_calls. Real defect = the CLI model refuses OpenHands' agent system prompt as prompt-injection (finish_reason=stop, tool_calls=null), so "add a price entry" fixes nothing. Verified this iter: NO raw ANTHROPIC/OPENAI key in openhands-app env; local-model endpoint 192.168.0.105:1234 reachable but 401. Three real fix dirs (raw Anthropic API [needs missing key+billing] / edit shared bridge [high blast radius] / local models [401+weak]) are all consequential & non-reversible → not guessing. Exhausted skip-forward: T4 guard false (model-specific not SDK-wide); GATE1-5+REPORT depend on the fix; FOLLOW-UP_T2 optional; SIDE_IDLE_SANDBOX_REAPER explicitly redundant-here per its own dedicated PRD §8 + is a 9-task effort ending in human-credential deploy. No runnable independent task remained. Host reachable (Tailscale up), 19GiB free, agent-server count 1, no sandboxes created.

### oracle @ 2026-06-02 03:13
- Answered: Q-20260601T170852Z-iter4-T3-fix-direction.md → Option 1 (route OpenHands profiles to a raw Anthropic-API model); since the key doesn't exist on-host, next iter must raise user_blocking for the ANTHROPIC_API_KEY drop — do NOT edit the shared prod bridge (Opt 2) or use 401 local models (Opt 3) unattended.
- Confidence: high  • Sentinel: unreachable (run snxh5kyclf1zdn0pedtg211a started, Core timed out on poll)

### iter-004 @ 2026-06-01 17:15
- Task picked: T3_FIX_PROXY_OR_MODEL — fix proxy/model so OpenHands tool turns complete.
- Result: question_raised (user_blocking — human credential drop)
- Tests: skipped (question path — no code change)
- Lint: skipped
- Sentinel: skipped (no diff to review; question path; meta-fence check N/A — blocker is a genuine human-only secret-paste, not a PRD scope rule)
- Files changed: .ralph/questions/pending/Q-20260601T171534Z-iter4-T3-anthropic-key-drop.md, .ralph/journal.md
- Commit: none
- Notes: Followed the oracle answer (Q-20260601T170852Z, Option 1, confidence high). T3 cannot complete unattended: the chosen fix routes OpenHands LlmProfiles off the cp/* PTY bridge onto a raw anthropic/* model, which needs an ANTHROPIC_API_KEY that does NOT exist on-host (iter-004 verified: no raw key in openhands-app env; local endpoint 192.168.0.105:1234 reachable but 401). Raised user_blocking per oracle step 2 — "paste a secret" is a legitimate human-only blocker (not a scope-fence override; meta-fence check not applicable). Question includes the morning one-step checklist: (a) drop key at /home/claude/anthropic-api-key.txt chmod 600, (b) profile model strings to flip (sonnet openai/cp/claude-sonnet-4-7 → anthropic/claude-sonnet-4-*, opus likewise), (c) GATE1 verification. Did NOT skip-forward (oracle confirmed all other unchecked tasks blocked/redundant: T4 guard false, GATE1-5+REPORT depend on this fix, FOLLOW-UP_T2 optional, SIDE_IDLE_SANDBOX_REAPER redundant-here per its own PRD §8). No code written, no sandboxes created, T3 left unchecked.

### iter-005 @ 2026-06-01 23:45
- Task picked: T3_FIX_PROXY_OR_MODEL — fix model so OpenHands tool turns complete.
- Result: question_raised (user_blocking — Sentinel reviewer-model OAuth token revoked; gate unpassable)
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: unreachable/failed — reviewer model cp/gpt-5.5-review returned 401 token_revoked on 6/10 then 10/10 modules (runs gnt3kidl2e1vxe0iy5xo5a6s, tk2ml819smuebri3o4geiezg); 0 findings. skip_if_unreachable=false (strict) → gate cannot pass.
- Files changed: docs/test-reports/2026-06-02-T3-fix-applied.md (kept untracked), .ralph/questions/pending/Q-20260601T234544Z-iter5-sentinel-reviewer-token-revoked.md, .ralph/journal.md, .ralph/guardrails.md (lesson). Tracker T3 box reverted to [ ] per question path.
- Commit: none
- Notes: T3 FIX ITSELF IS DONE + VERIFIED ON THE LIVE SERVER — followed human answer Q-20260601T171534Z (supersedes prior oracle): NO Anthropic key, repoint wedging `sonnet` LlmProfile → openai/cp/claude-opus-4-8 via POST /api/v1/settings/profiles/sonnet (HTTP 201, persisted; was openai/cp/claude-sonnet-4-7). End-to-end repro (conv a4aa94c2, model opus-4-8) emitted 2 terminal ActionEvents + 2 ObservationEvents + coherent reply — sonnet wedge (0 ActionEvents) gone; PRD §3 does NOT reproduce on opus-4-8. Sandbox docker rm -f'd, count back to baseline 3, no leak. ONLY blocker to checking the box = the mandatory Sentinel gate is down (reviewer OAuth token revoked — human-only re-auth; oracle can't fix it). Raised user_blocking instead of fail-looping (every retry re-applies the idempotent fix + re-hits the dead token). Human: either re-auth the Sentinel cx/gpt-5.5-review provider OR set sentinel.skip_if_unreachable=true in config.json, then restart — next iter re-applies + gate passes + checks T3. Did NOT skip-forward: T4 guard false (model-specific), GATE1-5+REPORT depend on T3+a working gate, FOLLOW-UP_T2 optional, SIDE_IDLE_SANDBOX_REAPER would hit the same dead Sentinel gate.

### iter-006 @ 2026-06-02 11:16
- Task picked: T3_FIX_PROXY_OR_MODEL — record completion of the model fix (prompt header said iter-001; loop counter reset, but this is the 6th run / total_iters_run=5 prior, so labeled iter-006 to avoid duplicating the existing iter-001 T0 entry).
- Result: success
- Tests: pass (no test cmd configured, exit 0)
- Lint: pass (no lint cmd configured, exit 0)
- Sentinel: SKIPPED (unreachable) — runId akp7ew6e24wlpk3hcchrgfru, status=failed, 0 findings; reviewer model cx/gpt-5.5-review (provider hpgl16pkgtde16oueq9z2axq) returned 401 token_invalidated on 9/9 analyzer modules (same dead reviewer OAuth as iter-005). Per guardrails lesson + human answer Q-20260601T234544Z, this is "Sentinel unreachable" NOT a Critical finding; with sentinel.skip_if_unreachable=true (human-set this session) the strict gate degrades to skip-with-note. Gate passed gracefully.
- Files changed: .ralph/tracker.md (T3 [ ]→[x]), .ralph/journal.md (this entry). Also carried in this commit: human's .ralph/config.json skip_if_unreachable false→true (their authorized unblock — answered question explicitly said "do NOT re-edit config yourself"; I left it as-is), iter-005's .ralph/guardrails.md lesson, and loop-driver machinery (.ralph/state.json, .ralph/loop.lock).
- Commit: <this commit>
- Notes: T3 COMPLETE + box checked. Authorization = answered question Q-20260601T234544Z ("Check off T3_FIX_PROXY_OR_MODEL and GATE1"; supersedes Q-20260601T171534Z which itself superseded the Anthropic-key oracle answer). The fix (sonnet LlmProfile → openai/cp/claude-opus-4-8) was applied + e2e-verified live in iter-005. This iter I RE-CONFIRMED the fix persists with a read-only GET /api/v1/settings (user JWT, public URL): sonnet → openai/cp/claude-opus-4-8 ✓ (opus → openai/cp/claude-opus-4-7). Evidence already committed (e7f8a3c 2026-06-02-T3-fix-applied.md, ff28678 2026-06-02-T3-opus-vs-sonnet-toolcalls.md). Created 0 sandboxes (read-only probe only); host mvrassist-com online via Tailscale, public health 200. Did NOT stash the dirty tree on iter start: it was loop-driver machinery (state.json/loop.lock/journal.md actively written) + the human's authorized config.json change — stashing would have reverted skip_if_unreachable=true and re-deadlocked the very gate the human just unblocked. NEXT: GATE1_TOOL_TURN_COMPLETES (re-run the tool-prompt repro with a real repo cloned into the sandbox so AGENTS.md exists → strict numeric-answer + finished-status pass).

### iter-002 @ 2026-06-02 11:21
- Task picked: T4_FIX_SDK_STALL — first unchecked box. (Prompt header says iter-002; loop counter reset for this run. Labeled iter-002 here to match the prompt; distinct from the earlier 2026-06-02 02:40 iter-002 T1 entry, which was a prior run.)
- Result: success (conditional task resolved as vacuously satisfied — N/A)
- Tests: pass (no test cmd configured, exit 0)
- Lint: pass (no lint cmd configured, exit 0)
- Sentinel: SKIPPED (unreachable) — runId bmlp2u9493l47gm0h6kwkyf1, status=failed, 0 findings; reviewer model cx/gpt-5.5-review (provider hpgl16pkgtde16oueq9z2axq) returned 401 token_invalidated on 8/8 analyzer modules (same dead reviewer OAuth as iter-005/006). Per guardrails lesson [2026-06-01 23:45] + answer Q-20260601T234544Z, this is "Sentinel unreachable" NOT a Critical finding; sentinel.skip_if_unreachable=true → strict gate degrades to skip-with-note. Gate passed gracefully.
- Files changed: .ralph/tracker.md (T4 [ ]→[x]), .ralph/journal.md (this entry).
- Commit: <this commit>
- Notes: T4_FIX_SDK_STALL is explicitly CONDITIONAL — "IF T1 shows ALL models wedge". T1's committed verdict (docs/test-reports/2026-06-02-T1-isolate-model-vs-sdk.md, header verbatim: "Verdict — MODEL/PROXY-SPECIFIC (route to T3, NOT T4)", body: "The SDK is not the bug. It is not SDK-wide. opus drives a full [tool turn]") definitively showed model/proxy-specific, NOT SDK-wide: Opus completes a real tool-using turn, only the cp/claude-sonnet-4-7 mapping wedged. T2/T3 followed that routing and T3 already landed the model-side fix (sonnet LlmProfile → openai/cp/claude-opus-4-8, e2e-verified iter-005, checked iter-006). Therefore T4's IF-guard is PERMANENTLY false — no SDK-wide agent-loop stall exists to trace, no openhands/sdk/agent/base.py overlay patch is warranted. Resolved by flipping T4 [ ]→[x] as vacuously satisfied (condition unmet → no action mandated). Chose check-off over skip-forward deliberately: skip-forward is for tasks that MAY become runnable later, but T4's guard can never flip (T1 is complete + committed), so skipping would leave a permanent zombie box at the head of the queue. Every prior iter's journal independently recorded "T4 guard false (model-specific not SDK-wide)" — this iter formalizes that. No code changed, no backend Python touched (AGENTS.md rule 1 respected), no sandbox created. Did NOT stash the dirty tree on iter start: only .ralph/state.json was dirty (loop-driver machinery, actively rewritten by the driver each iter); stashing it risks corrupting driver bookkeeping — same call as iter-006. NEXT: GATE1_TOOL_TURN_COMPLETES (real live tool-prompt repro with a repo cloned into the sandbox so AGENTS.md exists → strict numeric-answer + finished/idle status).

### iter-003 @ 2026-06-02 11:32
- Task picked: GATE1_TOOL_TURN_COMPLETES — strict live tool-using turn (ActionEvent + numeric MessageEvent + finished status within 120s).
- Result: success (GATE1_RESULT=COMPLETED — strict pass)
- Tests: pass (no test cmd configured, exit 0)
- Lint: pass (no lint cmd configured, exit 0)
- Sentinel: SKIPPED (unreachable) — runId dx1lbbflruanmc7artkv62bf, status=failed, 0 findings; reviewer model cx/gpt-5.5-review (provider hpgl16pkgtde16oueq9z2axq) returned 401 token_invalidated on 8/8 analyzer modules (same dead reviewer OAuth as iter-005/006/T4). Per guardrails lesson [2026-06-01 23:45] + answer Q-20260601T234544Z this is "Sentinel unreachable" NOT a Critical finding; sentinel.skip_if_unreachable=true → strict gate degrades to skip-with-note. Gate passed gracefully.
- Files changed: docs/test-reports/2026-06-02-GATE1-tool-turn-completes.md (new), .ralph/tracker.md (GATE1 [ ]→[x]), .ralph/journal.md (this entry).
- Commit: <this commit>
- Notes: GATE1 STRICTLY PASSES. The fix iter-005's GATE1 run couldn't satisfy: that run started a BARE conversation (empty repo → no AGENTS.md → truthful but non-numeric answer). THIS run started the conversation WITH selected_repository="joseph-lewis/pockethands" so AGENTS.md exists at /workspace/project/pockethands/AGENTS.md. Live repro (model openai/cp/claude-opus-4-8 = the T3-fixed `sonnet` profile target; conv def1da22711044249065ce0f14f2c2ae): stream-start 200 → READY → send-message 200 in ~1s (async) → events stream showed 2 agent ActionEvents (terminal `grep -c '^## ' .../AGENTS.md`) + 2 ObservationEvents returning "9" + final agent MessageEvent "AGENTS.md has **9** top-level ## headings" + LAST_EXECUTION_STATUS=finished (NOT stuck running). Numeric answer 9 == actual repo count (grep -c '^## ' AGENTS.md). PRD §3 first-turn wedge does NOT reproduce. Sandbox hygiene: baseline 3 agent-server containers → created 1 (oh-agent-server-44uaDCl80y4zcs7FBPU3ik) → docker rm -f → back to 3 (no leak; GATE5 precondition holds). Host reachable via Tailscale (ran `Tailscale up` first per [2026-06-02 02:30] guardrail), public health 200, 19GiB free. Raw evidence (gate1-events-before.json 13ev, gate1-events-after.json 23ev, gate1-run.log, gate1_tool_turn.sh) in gitignored .ralph/iterations/iter-003/ — substance embedded inline in the committed report. WSL background-launch gotcha: a setsid/nohup-detached script does NOT survive ssh disconnect (WSL shuts down when the last session closes) — ran the script in the FOREGROUND over a single SSH session instead (harness backgrounds my side). NEXT: GATE2_SEND_MESSAGE_200 (already corroborated here — send-message returned 200 in ~1s; formalize in its own iter).

### iter-004 @ 2026-06-02 11:40
- Task picked: GATE2_SEND_MESSAGE_200 — single send-message with a tool-requiring prompt must return HTTP 200 within the app-server timeout (or async 200/202-immediate); document which behavior was chosen.
- Result: success (GATE2_RESULT=PASS — strict, fresh live verification)
- Tests: pass (no test cmd configured, exit 0)
- Lint: pass (no lint cmd configured, exit 0)
- Sentinel: SKIPPED (unreachable) — runId hdpw35d6g5jhx3bduuz5i34l, status=failed, 0 findings; reviewer model cx/gpt-5.5-review (provider hpgl16pkgtde16oueq9z2axq) returned 401 token_invalidated on 8/8 analyzer modules (same dead reviewer OAuth as iter-005/006/T4/GATE1). Per guardrails lesson [2026-06-01 23:45] + answer Q-20260601T234544Z this is "Sentinel unreachable" NOT a Critical finding; sentinel.skip_if_unreachable=true degrades the strict gate to skip-with-note. Gate passed gracefully.
- Files changed: docs/test-reports/2026-06-02-GATE2-send-message-200.md (new), .ralph/tracker.md (GATE2 [ ]->[x]), .ralph/journal.md (this entry).
- Commit: <this commit>
- Notes: GATE2 STRICTLY PASSES. Did NOT lean on iter-003's GATE1 corroboration — ran a FRESH focused probe (conv 26ea567970434a9ca9f3ee50ddf1d2d4, model openai/cp/claude-opus-4-8 = the T3-fixed `sonnet` target, repo joseph-lewis/pockethands cloned so AGENTS.md exists). A SINGLE send-message with the tool-requiring prompt returned HTTP=200 in curl_time_total=0.433s / wall 0.451s — far inside the app-server's ~30s httpx timeout. BEHAVIOR CHOSEN = ASYNC_IMMEDIATE_200 (fire-and-forget): the 200 returns long before the agent could finish a tool turn, agent runs async. Proved the 200 is real (not a fast 200 masking a wedge) by polling events: 1 agent ActionEvent appeared after the 200. This is why the original 502 is gone — send-message no longer blocks on the first turn, so it cannot hit the httpx timeout. Sandbox hygiene (GATE5 precondition): baseline 3 agent-server containers -> created 1 (oh-agent-server-BlEg2R60ekMjimCB5OCmN) -> docker rm -f -> back to 3, no leak. Host reachable via Tailscale (ran `Tailscale up` first per [2026-06-02 02:30]), public health 200, 18GiB available. Raw run log in gitignored .ralph/iterations/iter-004/gate2-run.log + gate2_send_message.sh; substance embedded inline in the committed report. Did NOT stash the dirty tree on iter start: only .ralph/state.json was dirty (loop-driver machinery, actively rewritten each iter); stashing risks corrupting driver bookkeeping — same call as iter-002/003/006, and I left state.json out of this commit. NEXT: GATE3_FLUTTER_APP_E2E (script the API-equivalent of a real GoCode app chat with a file-read/edit prompt + leave human in-app verification instructions).

### iter-005 @ 2026-06-02 11:53
- Task picked: GATE3_FLUTTER_APP_E2E — script the API-equivalent of a real GoCode app chat (user's normal model, message requiring a file read/edit) → real response; leave human in-app verification steps.
- Result: success (GATE3_RESULT=PASS — strict, clean single-turn live verification)
- Tests: pass (no test cmd configured, exit 0)
- Lint: pass (no lint cmd configured, exit 0)
- Sentinel: SKIPPED (unreachable) — runId hxhlmh0pgi4irqoggqkwz7zg, status=failed, 0 findings; reviewer model cx/gpt-5.5-review (provider hpgl16pkgtde16oueq9z2axq) returned 401 token_invalidated on 8/8 analyzer modules (same dead reviewer OAuth as iter-005/006/T4/GATE1/GATE2). Per guardrails lesson [2026-06-01 23:45] + answer Q-20260601T234544Z this is "Sentinel unreachable" NOT a Critical finding; sentinel.skip_if_unreachable=true degrades the strict gate to skip-with-note. Gate passed gracefully.
- Files changed: docs/test-reports/2026-06-02-GATE3-flutter-app-e2e.md (new), .ralph/tracker.md (GATE3 [ ]→[x]), .ralph/journal.md (this entry).
- Commit: <this commit>
- Notes: GATE3 STRICTLY PASSES on the USER'S NORMAL MODEL. Faithfully replicated the GoCode Flutter app's new-chat path (verified payload shapes against pockethands/lib/features/conversations/new_chat/new_app_conversation_service.dart): blank stream-start (repo joseph-lewis/pockethands cloned, llm_model OMITTED so the SERVER resolves the user's default) → single composer send-message. The resolved normal model = agent_settings.llm.model = openai/cp/claude-opus-4-7 (full_state-confirmed) — a SECOND working model on the real default path, distinct from GATE1/GATE2's T3-fixed openai/cp/claude-opus-4-8. Prompt required a file READ+EDIT (stronger than GATE1's read-only): "create GATE3_MARKER.txt containing GATE3_E2E_OK, then read it back." Live evidence (conv b7351187…): send-message HTTP 200 in 0.88s (async/200-immediate); 2 agent ActionEvents = file_editor create /workspace/project/pockethands/GATE3_MARKER.txt (file_text "GATE3_E2E_OK\n") + terminal cat of it; 2 ObservationEvents; final agent MessageEvent "The file was created and read back successfully. Its exact contents are: GATE3_E2E_OK"; STATUS_TRANSITIONS idle→running→finished (NOT stuck running). PRD §1 app symptom (send msg → nothing comes back) does NOT reproduce on the normal model. Report includes explicit human in-app verification steps (launch app, new chat, leave default model, send the same prompt, expect a reply containing GATE3_E2E_OK). METHODOLOGY NOTE: first run put the prompt in BOTH initial_message AND a duplicate send-message → trailing "running" when cleanup killed the sandbox mid-second-turn; corrected to a single clean composer turn (the committed run) → settles to finished. Sandbox hygiene (GATE5 precondition): baseline 3 agent-server containers → created 1 (oh-agent-server-1tqwmIKBe18FZLOdx6mtQ5) → docker rm -f → back to 3, no leak; the exploratory run's sandbox also removed. Host mvrassist-com reachable via Tailscale (ran `Tailscale up` first per [2026-06-02 02:30]), public health 200, 18GiB free. Shipped the script via ssh stdin (base64 blew the Windows cmd-line length limit — new lesson). Did NOT stash the dirty tree on iter start: only .ralph/state.json was dirty (loop-driver machinery, rewritten each iter); left it out of this commit — same call as iter-002/003/004/006. NEXT: GATE4_RALPH_LOOP_3_CLEAN_ITERS (restart the openhands-conversation runner; ≥3 consecutive clean iters with real agent output, no RALPH_API_OFFLINE/502).
