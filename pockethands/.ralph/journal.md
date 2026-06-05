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

### iter-027 @ 2026-06-06 02:10
- Task picked: "The **notify threshold** can be changed from the app OR the CLI and propagates..." (T-P6, tracker item #3) — SKIP-FORWARD from item #1.
- SKIP NOTE: item #1 (community MCP submit client) is blocked by a contradiction — a deliberate prior PRD `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED` (iters 001-011, 2026-05-28) DELETED the community submit client (T-RC-1 "Submit New form REMOVED", T-RC-2 "delete mcp_community lib+test dirs") and committed a route-gone regression test (test/mcp_community_routes_gone_test.dart) that locks out any `mcp-community` route. Rebuilding it (this PRD's G1) would require deleting that AC-encoding test — a hard-to-reverse cross-PRD reversal the oracle/user should bless. It also bundles T-P1+T-P2+T-P3 (too large for one iter). Per skip policy, picked the first INDEPENDENT runnable task (#3). Item #2 (admin review) is also community + depends on #1, so also skipped. A future iter, once runnable work is exhausted, should raise a `blocking` question about the community direction.
- Result: success
- Tests: pass (CLI node --test 330 pass +2 new; app scoped flutter test test/features/settings/notify → 79 pass)
- Lint: pass (flutter analyze → 10 PRE-EXISTING info-level lints in untouched Dart; 0 from this iter — change is CLI TS + a doc, no Dart)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — changed file tools/gocode-notify/ is outside the pockethands repo mount; skip_if_unreachable=true → pass)
- Files changed: tools/gocode-notify/test/config.test.ts, pockethands/docs/test-reports/2026-06-06-notify-threshold-parity.md
- Commit: (see next)
- Notes: T-P6 is verification-only; impl already shipped. Added explicit min_duration_seconds CLI round-trip parity tests + manual cross-device check doc.
