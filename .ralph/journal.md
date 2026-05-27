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

### iter-001 @ 2026-05-28 09:39
- Task picked: T-LE-S0. Recon — read overlay auth files, produce login-with-either recon doc
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId mm7egcr57llv3l2uk5fq3g2s, verdict=pass, 0 findings)
- Files changed: docs/test-reports/2026-05-28-login-with-either-recon.md
- Commit: (see below)
- Notes: Read-only recon, NO production edits. Documented (a) _mint_jwt(numeric_id,login)->str sub=github:<id> HS256/30d; (b) state_cookie.py API (mint/verify, generic over user_id, no kind concept — UNCHANGED-able); (c) JWT sub flows verbatim into get_user_id(); (d) ZERO auth_provider* path usage (grep-confirmed). CRITICAL landmine flagged: get_instance()/get_for_user() hard-reject non-"github:" subs — downstream tasks must widen for gitlab-primary canonicals. WSL fixture live-inspect DEFERRED (standing E2E guardrail + AGENTS rule 1); shape derived from code+PRD. whoami endpoint is greenfield; T-LE-F8 is implement-not-noop.
