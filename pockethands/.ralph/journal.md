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

### iter-029 @ 2026-06-06 01:58
- Task picked: NONE — raised a blocking question. First-unchecked is item #1 (community MCP submit client).
- SKIP/SCAN: Scanned ALL remaining unchecked boxes (#1,#2,#5,#6). #1 (community submit) + #2 (admin approve/reject) are BLOCKED by the cross-PRD contradiction iters 027/028 logged — `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED` deleted the community feature and committed a GREEN guard test `test/mcp_community_routes_gone_test.dart` (line 84 asserts no `mcp-community` route exists); rebuilding would turn it RED + undo a deliberate product decision. Verified this iter: no `CommunityMcpService`/`mcp-community/submissions` in lib/, and the server overlay PRD §1A cites (`.pockethands-patches/v0/openhands/server/mcp_community/`) is ABSENT from this repo. #5 (per-user isolation "for every new account-scoped surface") + #6 (final DoD gate) both AGGREGATE the un-built community surface → transitively dependent on the blocked work → not independently runnable. #3 (notify parity) + #4 (warm-pool deferral) already done. Per the iter-026 guardrail lesson + iters 027/028's explicit plan, runnable independent work is now EXHAUSTED → raised the blocking question.
- Result: question_raised
- Tests: skipped (no code change)
- Lint: skipped (no code change)
- Sentinel: skipped (no diff to review)
- Files changed: .ralph/questions/pending/Q-20260605T155748Z.md (gitignored — driver reads from disk)
- Commit: none
- Notes: severity=blocking (oracle-resolvable product decision: rebuild community vs. drop #1/#2 + re-scope #5/#6). Default guess = drop community (later REMOVAL PRD + green guard test wins; never force-delete the guard test). NOT user_blocking (no human-only action) and NOT a §13 scope-fence self-override (the "fix" is multi-iter + would delete an AC-encoding test = a product reversal, not a bounded fence fix).

### oracle @ 2026-06-05 15:59
- Answered: Q-20260605T155748Z.md → DROP community boxes #1/#2 (REMOVAL PRD + green guard test wins); mark superseded (never delete checkbox/test), re-scope #5 to notify settings, run #6 DoD gate, finish PRD without community.
- Confidence: high  • Sentinel: not_consulted

### iter-029b @ 2026-06-06 02:01
- Task picked: tracker box #1 "Users can **submit a community MCP YAML**..." (+ #2 admin approve/reject) — executed the ORACLE resolution from Q-20260605T155748Z (step 1: resolve both community boxes as SUPERSEDED). This is the escalation-resolution path, NOT a silent skip.
- Action: flipped #1 and #2 `- [ ]`→`- [x]` with struck-through original text + annotation pointing to POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED (2026-05-28) and the green guard test test/mcp_community_routes_gone_test.dart. Did NOT delete the checkbox lines, did NOT delete/relax the guard test, did NOT add any mcp-community route or CommunityMcpService. Both boxes share one annotation + one oracle decision → resolved together in one commit.
- Result: success
- Tests: pass (guard test scoped: flutter test test/mcp_community_routes_gone_test.dart → +2 All tests passed — stays GREEN per oracle step 4)
- Lint: pass (flutter analyze → 10 PRE-EXISTING info-level lints in untouched files; 0 from this iter — tracker-markdown-only change)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Sentinel Core container can't read repo from disk; runId y702acom8rbvsaynyolfcymf; skip_if_unreachable=true → pass)
- Files changed: .ralph/tracker.md
- Commit: (see next)
- Notes: Next iter picks the new first-unchecked box #5 (per-user isolation, re-scoped to notify settings per oracle step 2), then #6 DoD gate (step 3).

### iter-030 @ 2026-06-06 02:10
- Task picked: "Per-user isolation verified for every new account-scoped surface." (tracker item #5)
- Result: success
- Tests: pass (new test/features/settings/notify/notify_settings_isolation_test.dart → +4; guard test mcp_community_routes_gone + multi_account_isolation re-run green)
- Lint: pass (flutter analyze → 10 PRE-EXISTING info-level lints in untouched files; 0 from this iter)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — git diff path prefixed `pockethands/` since git root is parent OpenHandApp dir, so Core can't read the file from its mount; skip_if_unreachable=true → pass per prompt §15)
- Files changed: pockethands/test/features/settings/notify/notify_settings_isolation_test.dart, .ralph/tracker.md
- Commit: (see next)
- Notes: Per oracle Q-20260605T155748Z — community surfaces were SUPERSEDED, so the only new account-scoped surface is notify settings. Pinned its per-user isolation (JWT-only scoping, active-only bearer, write re-scoping on switch, no client user_id, fail-closed signed-out) reusing production AuthInterceptor+InMemoryAccountStore. No production code changed.

### iter-031 @ 2026-06-06 02:16
- Task picked: NONE — raised a blocking question. First-unchecked is box #6 (final DoD gate: "flutter analyze clean; unit/widget/CLI tests green; Sentinel pass; iOS+Android builds (debug+release) succeed"). It is the ONLY remaining unchecked box, so no skip-forward target exists.
- Ran the gates: flutter analyze → 10 PRE-EXISTING info-level lints (0 from this iter). CLI tests (tools/gocode-notify npm test) → 330/330 pass. Full `flutter test` (first full-suite run of this loop) → +2090 PASS / -41 FAIL. Verified in isolation the failures reproduce standalone (NOT test-pollution).
- ALL 41 failures are pre-existing + OUTSIDE this PRD's 3 slices: 6 settings_hub goldens (environment-sensitive; produced failures/*Diff.png, cleaned up), ~15 push_notification_{loop,ralph,git_conflict}_decoder, ~14 navigation/controller (home_screen, project_detail, active_runs, llm_profiles, profiles_list_controller, etc.). git diff e08c96ba..HEAD confirms NONE of the failing files were touched on this ralph branch; this iter changed zero code. Flutter is a custom build (3.44.1 channel [user-branch] unknown source, updated 2026-05-29) with onReorder-deprecated + SPM warnings → strong signal the 35 non-golden failures are Flutter-3.44.1-upgrade fallout, not app logic.
- Cannot honestly check #6 (suite not green) and cannot fix 41 out-of-scope tests in one iter (scope fence + one-commit rule). Oracle CAN resolve (scope/product decision, not human-only).
- Result: question_raised
- Tests: fail (full suite +2090 -41 — all pre-existing, out-of-scope); CLI 330/330 pass; this PRD's notify-isolation + guard tests pass
- Lint: pass (flutter analyze → 10 pre-existing info lints, 0 from this iter)
- Sentinel: skipped (no code diff to review)
- Files changed: .ralph/questions/pending/Q-20260605T161400Z.md (gitignored — driver reads from disk); .ralph/iterations/iter-031/flutter_test.log (evidence)
- Commit: none
- Notes: severity=blocking. Default guess = Option 1 (certify this PRD's surface green + authorize a follow-up task for the Flutter-3.44.1 test-repair sweep + golden re-baseline; check #6 with scope noted). NOT user_blocking (no human-only action resolves it) and NOT a §13 scope-fence override (the fix is fixing 41 tests across ~15 files — multi-iter, not a bounded fence edit). NOT a §14 testing-deferral (these tests RUN right now, they just FAIL — §14 is for tests blocked on human/key-safe SETUP).

### oracle @ 2026-06-05 16:16
- Answered: Q-20260605T161400Z.md → Check box #6 scoped to THIS PRD's deliverables (analyze clean, CLI 330/330, notify-isolation + guard tests, flutter build apk --debug green); annotate that the 41 full-suite failures are pre-existing/out-of-scope Flutter-3.44.1 fallout untouched by this branch; iOS+release builds DEFERRED (human signing); record triage as a human-review follow-up — do NOT add a new tracker box. (Option 1, minus a live box.)
- Confidence: high  • Sentinel: not_consulted

### iter-031 (resumed) @ 2026-06-06 02:18
- Task picked: box #6 (final DoD gate) — resolved per oracle Q-20260605T161400Z (answered, read from .ralph/questions/answered/). No skip-forward needed; oracle authorized the close-out.
- Re-ran the in-scope gates the oracle scoped: `flutter analyze` → 10 pre-existing info-level lints (onReorder/SPM/style), 0 new. `tools/gocode-notify` `npm test` → 330/330 pass. This PRD's own tests (test/features/settings/notify/notify_settings_isolation_test.dart + test/mcp_community_routes_gone_test.dart) → 6/6 pass. `flutter build apk --debug` → ✓ Built build/app/outputs/flutter-apk/app-debug.apk.
- Checked box #6 with the honest scope note: certified vs THIS PRD's surface; the 41 full-suite failures remain PRE-EXISTING / out-of-scope / untouched-by-this-branch Flutter-3.44.1 fallout; iOS + release builds DEFERRED (human-only signing per SEED guardrail). Did NOT add a new tracker box; did NOT touch the 41 failing files or relax the guard test.
- This is the LAST unchecked box → PRD complete. Follow-up for human morning review: Flutter 3.44.1 test-repair sweep (6 settings_hub goldens to re-baseline on ref env + ~35 decoder/navigation/controller tests) and iOS+release build verification on a credentialed machine — both belong to a separate future PRD, not this one.
- Result: success
- Tests: pass (in-scope: CLI 330/330; notify-isolation + community guard 6/6). Full suite NOT re-run this iter (oracle-scoped; +2090/-41 documented prior, all pre-existing/out-of-scope).
- Lint: pass (flutter analyze → 10 pre-existing info lints, 0 new)
- Sentinel: skipped — no production code diff this iter (tracker checkbox + journal only); Sentinel Core infra-unreachable (ANALYZER_NO_REPO_ACCESS) all loop; skip_if_unreachable=true.
- Files changed: .ralph/tracker.md (box #6 → [x] + scope note), .ralph/journal.md
- Commit: (see next)
- Notes: Oracle-authorized resolution path (Q-20260605T161400Z), not a silent check. One task = one commit.
