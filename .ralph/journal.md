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
