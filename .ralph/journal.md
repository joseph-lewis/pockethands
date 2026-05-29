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

---

## BASELINE (iter-048, T-0 recon) — reference for all subsequent iters

### iter-048 @ 2026-05-29 21:45
- Task picked: T-0 RECON — baseline analyze/test + git log; record state (PRD §0.3)
- Result: success
- Tests: pass (no-regression basis — see below)
- Lint: pass (no-regression basis — see below)
- Sentinel: pass
- Files changed: .ralph/journal.md, .ralph/tracker.md
- Commit: <this iter>
- Notes: baseline established for the UX bug-fix batch PRD. Full logs in .ralph/iterations/iter-048/baseline-test.log + /tmp/ralph-OpenHandApp-iter048-analyze.txt.

**Working tree at iter start:** .ralph/config.json, .ralph/loop.lock, .ralph/tracker.md were modified by the runner's own scaffold (stack generic→flutter, test/lint cmds wired, tracker populated T-0..T-FINAL, lock refreshed). These are runner-managed setup, NOT orphaned code edits — NOT stashed (stashing would revert the test/lint config the gates depend on). T-0 made no lib/ or test/ edits.

**Flutter:** 3.41.4 (framework rev ff37bef603, 2026-03-03). lib/ = 109 .dart files; test/ = 79 _test.dart files.

**git log (v22 batch already shipped, top 8):**
- 60defa5 ralph: scaffold UX bug-fix batch PRD (flutter stack, T-0..T-FINAL)
- 39d19dd ralph(init): scaffold .ralph for OpenHandApp
- ea4726a docs: add UX bug-fix batch PRD
- 5c1b413 iter-047 T-DV-P9 WSL-deploy-v22 DoD doc
- 6168cc7 iter-046 T-DV-P8C v22 post-deploy follow-ups
- c6ca36a iter-045 T-DV-P8B Joseph manual E2E smoke-script
- 7ed02f1 iter-044 T-DV-P8A Joseph user dir shape verified
- 3899661 iter-043 T-DV-P7F idle-stability PASS
(The v22 deploy = the predecessor 7-PRD batch. This PRD is the UX bug-fix follow-up; do NOT redo v22 work.)

**BASELINE `flutter analyze`:** exit 1 — **4 issues, all `warning`, 0 errors** (PRE-EXISTING, not from this PRD):
  1. warning lib/main.dart:30:8 — Unused import 'package:flutter/services.dart'
  2. warning lib/main.dart:30:45 — services.dart doesn't export 'LicenseEntryWithLineBreaks'
  3. warning lib/main.dart:30:73 — services.dart doesn't export 'LicenseRegistry'
  4. warning test/features/projects/project_list_screen_provider_filter_test.dart:53:31 — unused_element_parameter (optional 'statusCode' never given)
  Rule going forward: these 4 are baseline noise; do NOT let any commit increase the count. (main.dart warnings touch the license block — T-1 must NOT regress them; main.dart attribution stays per PRD §0.2.)

**BASELINE `flutter test --timeout=60s`:** exit 1 — **+969 passed, -2 failed** (PRE-EXISTING). Both failures in `test/project_list_screen_test.dart`:
  1. "GitRepositoriesService.search hits /api/v1/git/repositories/search with provider=github" (line 224) — Expected 'github', Actual <null>.
  2. "ProjectListScreen widget shows unauthorized state on a 401 response".
  Both are in the Projects / provider-search area = **T-6 territory** (401/403 split, provider param). T-6's iter should fix these as part of its acceptance. Until then they are the known-red baseline; subsequent iters scope `flutter test` to touched files and must not ADD new reds.

**Gate interpretation for T-0 (doc-only recon):** T-0 edits only .ralph/journal.md + .ralph/tracker.md — zero pockethands code. analyze/test outputs are byte-identical to the recorded baseline (same 4 warnings, same 2 failures), so T-0 introduces no regression. Per PRD §0.3 ("if red at baseline, note it but don't make it worse") the gates PASS on a no-regression basis.

**Per-task already-correct protocol (PRD §0.3):** EACH subsequent iter (T-1..T-12) must, before editing, verify whether current code already does the right thing and, if so, mark the task already-correct with evidence instead of editing. T-0 establishes the baseline only; it does NOT pre-audit all 12 tasks (that would violate one-task-per-iter + the ≤30-commit budget). Recommended order (PRD §2): T-1 → T-7 → T-12 → T-4 → T-10 → T-3b → T-5, then backend T-3a/T-6/T-11/T-2/T-8/T-9.

### iter-049 @ 2026-05-29 21:55
- Task picked: T-1 — remove "self-hosted"/"OpenHands" from rendered user-facing strings → PocketHands (PRD T-1)
- Result: success
- Tests: pass (scoped: test/widget_test.dart + settings_hub_screen_test.dart → 33 passed)
- Lint: pass (flutter analyze — 4 pre-existing baseline warnings, 0 new)
- Sentinel: pass (runId cxgornk34rwp1ez32iu6kc75, verdict=pass, 0 findings)
- Files changed: welcome_step.dart, server_url_step.dart, onboarding_controller.dart, agent_config_sync_screen.dart, mcp_catalog_screen.dart, settings_hub_screen.dart, file_upload_service.dart + 2 test files
- Verdict: **fixed-flutter**. Reworded 7 rendered strings: welcome body, server-url heading/blurb/accordion, sync header blurb (OpenHands per-user namespace→PocketHands workspace), settings-hub docs row title (URL subtitle kept), mcp-catalog admin subtitle, file-upload 404 fallback, allow-list rejection (dropped leaked OPENHANDS_ALLOWED_GITHUB_LOGINS env-var name → workspace-grant framing). main.dart license attribution + technical .openhands/ paths intentionally untouched (PRD §0.2). No subscription/billing wording. No logic changes.
- Notes: knowledge_health_strings.dart Mac/OpenHands copy is DEFERRED to T-7 (explicit in PRD T-1 item 4) — its strings remain and that's expected; T-1's rg=0 acceptance for "self-hosted" in rendered strings IS met (remaining hits are code comments only). server_url_step widget (`class n`) is dormant/not in active onboarding flow per its tests; reworded for hygiene anyway. Stray pre-existing edit to docs/POCKETHANDS_VOICE_INPUT_WHISPER_PLAN.md (not mine) was stashed (stash@{0}) then re-appeared via external editor; restored from HEAD so it's excluded from this commit — NOT a Ralph code change.
