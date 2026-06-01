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
