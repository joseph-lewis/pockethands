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

### iter-003 @ 2026-07-10 10:27
- Task picked: T1 — Server: targets manifest endpoint (S1) + unit tests (fixture repos: flutter+shorebird 3-flavour, native android 2-flavour, plain web, mixed).
- Result: success
- Tests: pass (python3 -m pytest tests/install_targets/ -q from .pockethands-patches/v0 → 10 passed)
- Lint: pass (flutter analyze → No issues found)
- Sentinel: skipped (disabled by default config)
- Files changed: .pockethands-patches/v0/openhands/server/routes/install_targets_flow.py, .pockethands-patches/v0/tests/install_targets/conftest.py, .pockethands-patches/v0/tests/install_targets/test_install_targets_flow.py, .homer/tracker.md, .homer/guardrails.md
- Commit: 19327184
- Notes: Oracle Prime took over mid-iter after worker spiraled re-reading prd.md; Prime confirmed T1 code+tests were already complete/green from a prior uncommitted iter, worker resumed to run gates + commit.

### iter-004 @ 2026-07-10 10:31
- Task picked: T2 — Server: icon endpoint (S2) + unit tests (largest-PNG IHDR rule, launcher-name preference, flavour override beats main, favicon fallback, 404 path).
- Result: success
- Tests: pass (python3 -m pytest tests/install_targets/ -q from .pockethands-patches/v0 → 24 passed, incl. 14 new)
- Lint: pass (flutter analyze → No issues found)
- Sentinel: skipped (disabled by default config)
- Files changed: .pockethands-patches/v0/openhands/server/routes/install_icon_flow.py (new), .pockethands-patches/v0/tests/install_targets/test_install_icon_flow.py (new), .pockethands-patches/v0/openhands/server/routes/install_targets_flow.py (additive `RepoTree.read_bytes` helper)
- Commit: (pending)
- Notes: Ported Fastlane's `icon.ts` largest-PNG-by-IHDR + launcher-name-preference + flavour-override-beats-main strategy as a new pure flow module (no web-framework imports, mirrors T1's `install_targets_flow.py` pattern). Added `RepoTree.read_bytes` since the existing `read_text` UTF-8-decodes with `errors='replace'`, which corrupts binary PNG bytes. No router wiring yet (T1 set the precedent of pure-flow-module-first; router mounting will follow in a later client-facing task per the PRD's server/client split).
```
