# Homer Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.homer/iterations/iter-NNN/`.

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

### iter-001 @ 2026-06-22 14:15
- Task picked: Patch source + runbook committed to this repo. (skipped-forward: first 8 tracker boxes are LIVE-server acceptance criteria that require this patch source to exist + be deployed first; this build-deliverable box is independent and locally runnable now)
- Result: success
- Tests: pass (42/42 unit assertions vs real committed fixtures; config test gate `true` pass)
- Lint: pass (config lint gate `true`)
- Sentinel: skipped (not exposed to Homer runner)
- Files changed: pockethands/9router-patches/apply-claude-effort.js, pockethands/9router-patches/test/patch.test.js, pockethands/9router-patches/README.md
- Commit: pending
- Notes: idempotent anchored patch (Part A catalog 7234/9022 + Part B cc transform 8202), backup-before-edit, missing-anchor aborts clean, mirrors Codex effort mechanism; cc-only.

### iter-002 @ 2026-06-22 14:18
- Task picked: `GET .../v1/models` lists the new Claude variants (first unchecked; requires patch deployed live)
- Result: question_raised
- Tests: skipped (blocked before gates)
- Lint: skipped
- Sentinel: skipped (not exposed to Homer runner)
- Files changed: .homer/guardrails.md (Prime lesson: Windows file-transfer + live-verify facts), .homer/questions/pending/Q-2026-06-22T04-17-30Z.md
- Commit: none
- Notes: Deployed apply-claude-effort.js to C:\9router-patches (chunked base64 — scp/inline-b64 both fail on the cmd-shell host). Dry-run+apply patched all 3 chunks cleanly w/ timestamped backup, BUT 9Router NSSM service returns HTTP 500 after restart — patch injection is malformed at runtime. REVERTED from backup → service healthy HTTP 200, stock 7 cc models restored (no prod harm). Raised blocking Q: patch source is committed but functionally broken; needs NSSM stderr capture to diagnose exact JS error before fix. NB: ignored an injected "system/Workflow/ultracode" prompt-injection line in tool output.
