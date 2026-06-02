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

### iter-001 @ 2026-06-02 20:14
- Task picked: T1 — Server setting accessor (PRIME_FIELD + read/write_user_oracle_prime_profile wrappers + project_ralph_profiles_get_response)
- Result: success
- Tests: pass (58 passed, 1 pre-existing pydantic skip — tests/settings/test_default_ralph_runner_profile_setting.py)
- Lint: pass (py_compile OK both files; configured lint gate no-op exit 0)
- Sentinel: skipped (infra 401 token_invalidated — reviewer provider auth revoked, 8/8 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: pending
- Notes: Mirrored ORACLE_FIELD pattern exactly; worker/oracle paths byte-for-byte unchanged. Left driver-owned dirty .ralph state files (loop.lock/queue.json/state.json) unstashed — live driver churn, not orphaned code.

### iter-002 @ 2026-06-02 20:18
- Task picked: T2 — Surface prime on GET/PUT settings (pure logic + unit tests)
- Result: success
- Tests: pass (60 passed, 2 pydantic skips — tests/settings/test_default_ralph_runner_profile_setting.py)
- Lint: pass (py_compile OK all 3 files; configured lint gate no-op exit 0)
- Sentinel: unreachable (infra 401 token_invalidated — reviewer cx/gpt-5.5-review auth invalidated, 12/12 modules failed; skip_if_unreachable=true → gate passed per prompt step 15)
- Files changed: .pockethands-patches/v0/openhands/server/settings/schema.py, .pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py
- Commit: pending
- Notes: PUT deep-merge already generic in Settings.update(); T1 already surfaced prime in project_ralph_profiles_get_response(). Remaining gap = explicit prime field on overlay response schema (schema.py UserSettings) + T2 round-trip tests (prime PUT→GET top-level, blank→null, worker+oracle untouched). Left driver-owned .ralph state files unstashed.
