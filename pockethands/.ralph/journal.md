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

### iter-028 @ 2026-06-06 02:32
- Task picked: "*(If shipped)* a **warm sandbox pool** shaves cold start...; Otherwise: a deferral design note." (T-P5, tracker item #4) — SKIP-FORWARD from items #1 and #2.
- SKIP NOTE: items #1 (community submit client) and #2 (admin approve/reject) are blocked by the SAME cross-PRD contradiction iter-027 logged — `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED` deliberately deleted the community feature (T-RC-2..T-RC-9) and committed a green guard test `test/mcp_community_routes_gone_test.dart` that locks out `mcp-community` routes; the server overlay this PRD cites (`.pockethands-patches/v0/`) is absent from this client repo. Rebuilding would fail the test gate + undo a product decision. Both #1 and #2 are community → skipped. Per skip policy picked the first INDEPENDENT runnable box (#4). #4 satisfiable by a "deferral design note" (T-P5/N4) since the pool is server-side (overlay out of this repo) + its airtight isolation gate can't be proven here + the cold-start UX already ships (SandboxWarmupController). Added a guardrail lesson so the next iter raises a `blocking` question once runnable work is exhausted (remaining #5/#6 aggregate the un-built community surfaces).
- Result: success
- Tests: pass (scoped flutter test test/mcp_community_routes_gone_test.dart → +2 All tests passed; docs-only change touches no Dart)
- Lint: pass (flutter analyze → 10 PRE-EXISTING info-level lints in untouched files; 0 from this iter — markdown-only change)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Sentinel Core container can't read repo from disk; skip_if_unreachable=true → pass)
- Files changed: pockethands/docs/WARM_SANDBOX_POOL.md
- Commit: (see next)
- Notes: T-P5 deferral note — documents safe owner-bind-on-claim design + the §4 isolation gate that must pass before any future server-overlay PRD ships the pool. Isolation never traded for speed (N4).
