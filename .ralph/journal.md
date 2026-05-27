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

### iter-002 @ 2026-05-28 09:49
- Task picked: T-LE-S1. Add tests/auth_aliases/__init__.py + conftest.py with fake_users_root fixture (mirror tests/gitlab_oauth/conftest.py)
- Result: success
- Tests: pass (no test cmd configured — exit 0; throwaway fixture smoke test = 4 passed, deleted pre-commit)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId rsiovl39r689zn3zqdj2j25q, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/__init__.py, .pockethands-patches/v0/tests/auth_aliases/conftest.py
- Commit: (this iter)
- Notes: Pure test scaffolding, no production edits. fake_users_root seeds tmp ~/.openhands/users/{github:42229769,gitlab:7891011}/ (chats/,llm_profiles/,rules/,settings.json) per recon shape; sets HOME+OPENHANDS_USERS_DIR+OPENHANDS_JWT_SECRET. Also added fake_openhands_home, identity_aliases_path, jwt_secret + canonical github/gitlab JWT fixtures (PRD §2.2 claim shape), and GitLab+GitHub httpx MockTransport mocks on a shared _MockOAuthHTTP base. Verified fixtures via throwaway smoke test then removed it. Test secret is an obvious non-secret placeholder.
