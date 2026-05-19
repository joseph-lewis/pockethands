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

### iter-002 @ 2026-05-19 19:43
- Task picked: T-AP-A1 — Create private GitHub repo for PocketHands
- Result: success
- Tests: pass (no-op `true` per config; PRD A1 exit-criteria is the real gate — verified below)
- Lint: pass (no-op `true`)
- Sentinel: findings (3 Medium, no Critical; pass_with_warnings). Findings flagged that the supplied diff did not contain A1 work — true, because A1's only on-disk effects are (a) `.git/config` `origin =` line (config, not tracked) and (b) append to the EXTERNAL progress log `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` (outside repo). `git diff HEAD` is empty by design for this task. Box-flip + journal entry in this commit are the in-tree audit trail.
- Files changed: .ralph/tracker.md (T-AP-A1 box flip), .ralph/journal.md (this entry). Outside repo: /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md (appended AP-A1-COMPLETE block), .git/config (origin remote added).
- Commit: <pending>
- Notes: `gh repo create joseph-lewis/pockethands --private --source . --remote origin --push=false` → https://github.com/joseph-lewis/pockethands. Exit-criteria verified: `gh repo view ... visibility -q .visibility` == PRIVATE; `git remote get-url origin` returns the https URL; AP-A1-COMPLETE token appended to RALPH_PROGRESS.md. No push performed (--push=false; T-AP-A4 will push after A2/A3).

### iter-003 @ 2026-05-19 19:45
- Task picked: T-AP-A2 — Update `.gitignore` to exclude Ralph + secrets
- Result: success
- Tests: pass (no-op `true` per config; per-PRD exit-criteria is real gate — verified below)
- Lint: pass (no-op `true`)
- Sentinel: pass (verdict=pass, confidence=1.0, 0 findings, mode=quick, 30.2s)
- Files changed: .gitignore (3 lines → 50 lines, verbatim PRD §4 T-AP-A2 heredoc), .ralph/tracker.md (T-AP-A2 box flip), .ralph/journal.md (this entry). Outside repo: /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md (appended AP-A2-COMPLETE block).
- Commit: <pending>
- Notes: Exit-criteria verified — `wc -l .gitignore` = 50 (≥40 ✅); `git check-ignore -v .ralph/state.json` → `.gitignore:4:.ralph/state.json` ✅; `git check-ignore -v pockethands/ios/Runner/GoogleService-Info.plist` → `.gitignore:21:GoogleService-Info.plist` ✅. New ignores cover: Ralph runtime state (questions/, sibling .ralph.flutter-done/*), secrets (.env globs, openhands-app.env, ai2-bootstrap.key, JWTs, .pem, *-key.txt, Firebase configs), local temp/scratch, Flutter/Dart standard, macOS/IDE.

### iter-004 @ 2026-05-19 19:48
- Task picked: T-AP-A3 — Write the root `AGENTS.md` per PRD §4 T-AP-A3 (verbatim heredoc)
- Result: question_raised
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true`)
- Sentinel: findings (verdict=fail, 1 HIGH, 1 Low, mode=quick, 50.3s, runId h6urkt40xdzdbe4auk4hskr0). HIGH finding `yfha00x3dkrmrk3e2ko0vmaf` (conf 0.99): AGENTS.md commits live credentials — sshpass password `Saigon123` and AI2 admin password `BIGpop989` — while the file body itself states "Never commit secrets." Verbatim PRD heredoc internally contradicts itself.
- Files changed: NONE in repo (reverted). Outside repo: /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md (AP-A3 block changed from `-COMPLETE` to `-DEFERRED-PENDING-QUESTION`). New pending question: .ralph/questions/pending/Q-20260519T095250Z-iter4-AGENTS-md-secrets.md.
- Commit: <none>
- Notes: Hard-to-reverse (T-AP-A4 pushes to remote next iter); universal guardrail + iter prompt hard rule + the AGENTS.md body itself all forbid committing secrets, but PRD says verbatim. Question presents 4 options; default guess = Option 2 (redact values, keep structure, point to chmod-600 sidecar). Working tree clean after revert.
