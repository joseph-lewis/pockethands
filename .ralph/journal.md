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

### iter-001 @ 2026-05-19 19:34
- Task picked: T-AP-A0 — Pre-flight environment checks (RALPH-AUTOMATED, MUST RUN FIRST)
- Result: success
- Tests: pass (no-op `true` per config; per-PRD exit-criteria is real gate)
- Lint: pass (no-op `true`)
- Sentinel: findings (1 Medium: PREFLIGHT-GREEN sentinel string was missing — fixed by appending the literal token to RALPH_PROGRESS.md; verdict pass_with_warnings, no Critical)
- Files changed: .ralph/tracker.md (checkbox flip), .ralph/journal.md (this entry). Outside repo: /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md (appended T-AP-A0 block + PREFLIGHT-GREEN marker).
- Commit: <pending>
- Notes: All 6 preflight checks green (gh, tailscale, WSL, sshpass, paths, brew). Bash-tool heredoc → zsh wrapper spuriously fails `command -v brew`; reproduce-via-bash-script-file works. PRD heredoc must be run via `bash file.sh` not inline.
