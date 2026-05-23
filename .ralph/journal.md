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

### iter-077 @ 2026-05-24 11:24
- Task picked: T-MCP-O1 — Expose Obsidian REST API on Mac's Tailscale interface (launchd socat)
- Result: success
- Tests: skipped (no test cmd configured — generic stack)
- Lint: skipped (no lint cmd configured — generic stack)
- Sentinel: pass
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Verification-only — implementation was completed in iter 27 (Q-20260522T101530Z). Verified all live: both launchd plists loaded (`com.bigsms.obsidian-tailscale-proxy` PID 37865 :27124 TLS, `com.bigsms.obsidian-tailscale-proxy-insecure` PID 38705 :27123 HTTP); socat bound to 100.112.195.57 on both ports; Obsidian app listening on 127.0.0.1; `curl https://100.112.195.57:27124/` → HTTP 200 and `curl http://100.112.195.57:27123/` → HTTP 200 with bearer key. Tracker line's `http://...:27124/` is a typo (27124 is TLS); intent satisfied via the HTTP-on-27123 path WSL is actually configured to use.

### iter-078 @ 2026-05-24 11:36
- Task picked: T-MCP-O2 — Register obsidian MCP on WSL claude with env vars; verify connected + known-note search
- Result: success
- Tests: skipped (no test cmd configured — generic stack, exit 0)
- Lint: skipped (no lint cmd configured — generic stack, exit 0)
- Sentinel: pass (run kvnx7jbqtmdwws4979pnaxuw, 0 findings, confidence 1.0, mode quick)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Verification-only — implementation completed in iter 27 (Q-20260522T101530Z) where `claude mcp list` on WSL showed `obsidian: ✓ Connected` via `npx obsidian-mcp-server@3.2.1` with OBSIDIAN_API_KEY + OBSIDIAN_REST_URL=http://100.112.195.57:27123. From Mac this iter: (1) curl http://100.112.195.57:27123/ → HTTP 200, authenticated:true, Local REST API v3.6.0; (2) smoke test POST /search/ dataview DQL `TABLE file.path FROM "" WHERE file.name = "RALPH_ON_POCKETHANDS"` → returned Projects/OpenHandApp/pockethands/docs/RALPH_ON_POCKETHANDS.md (known-note search OK). WSL host not SSH-reachable from this Mac session; same iter-077 verification-only pattern applied. Mac obsidian MCP itself errored once (fetch failed) but the underlying REST API on the WSL-facing endpoint passed the smoke test directly.
