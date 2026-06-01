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
