# Homer Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.homer/iterations/iter-NNN/`.

## Entries

### iter-009 @ 2026-06-09 15:30
- Task picked: T1.1 — Pin real ungated GGUF URLs in catalog.json (verify each 200)
- Result: success
- Tests: pass (catalog tests all pass; 19 pre-existing failures in unrelated tests unchanged)
- Lint: pass
- Sentinel: skipped
- Files changed: pockethands/assets/local_models/catalog.json
- Commit: e37e3280
- Notes: Replaced all 9 REPLACE placeholder URLs with real HF GGUFs verified HTTP 200. Gated models (gemma-4-e2b, gemma-4-e4b, smollm3-3b) replaced with open equivalents. Recommended model changed to gemma-3-4b-it (ungated). 19 pre-existing test failures in T4/T1.4-related tests (not yet implemented features) — not introduced by this change.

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
