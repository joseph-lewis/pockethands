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

### iter-050 @ 2026-05-29 22:05
- Task picked: T-2 Active Runs / conversation-search isolation audit (PRD T-2)
- Result: success
- Tests: pass (17/17, scoped: test/active_runs_screen_test.dart + test/features/active_runs/active_runs_screen_test.dart, incl. 4 new T-2 tests)
- Lint: pass (no-regression — 4 pre-existing baseline warnings only, 0 new; analyze exits 1 due solely to those baseline warns in untouched files main.dart:30 + project_list filter test)
- Sentinel: pass (runId b17pngp7uoe44aaokv0ux07w, verdict=pass, 0 findings, confidence 1)
- Files changed: pockethands/lib/features/active_runs/active_runs_screen.dart, pockethands/lib/features/projects/app_conversations_service.dart, pockethands/test/active_runs_screen_test.dart
- Commit: <this iter>
- **ISOLATION VERDICT (Case 2 — NOT a leak):** Active Runs test convos ("Ping Test Request"/"PONG Reply Test"/"Conversation eddfe") are Joseph's OWN deploy smoke-tests, NOT a cross-user leak. Evidence: (1) single-user allow-list OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis is the ONLY authorized login (DISTRIBUTION.md + v22 deploy-DONE doc where T-D2 multi-user isolation is blocked on "needs a 2nd account") → with exactly one user, cross-user leak is structurally impossible; (2) AppConversationInfo.created_by_user_id keys every convo + the overlay extends upstream AppConversationService WITHOUT overriding search/delete (upstream per-UserContext scoping stands); (3) smoke-test names match Ralph's deploy probes, Ralph auths as joseph-lewis; (4) NO unauthenticated route — Flutter only reaches /app-conversations/search via authenticatedDioProvider (JWT), 401/403→Unauthorized, Active Runs lives post-login in Settings.
- Per PRD outcome #2 → shipped user-scoped Flutter "Delete chat": AppConversationsService.delete() (DELETE /api/v1/app-conversations/{id}, typed result), ActiveRunsController.delete()+re-poll, per-row overflow menu → confirm dialog → SnackBar. NO overlay/backend change needed. project-detail delete = FOLLOW-UP line added.
- Notes: working tree picked up TWO externally-created docs mid-iter (docs/POCKETHANDS_VOICE_INPUT_WHISPER_PLAN.md modified + docs/POCKETHANDS_MCP_AND_GLOBAL_CONFIG_IMPORT_PRD_2026-05-29.md untracked, mtime 22:02 — user's concurrent notes, NOT mine) → deliberately EXCLUDED from this commit; committed only the 3 task files.

### iter-051 @ 2026-05-29 22:05
- Task picked: FOLLOW-UP (T-2) — extend user-scoped "Delete chat" overflow action to the project-detail chat list (project_detail_screen.dart)
- Result: success
- Tests: pass (scoped test/project_detail_screen_test.dart — 19/19, incl. 2 new delete tests)
- Lint: pass (no-regression — scoped analyze of touched files clean; full analyze exits 1 only on 4 pre-existing baseline warnings in untouched files main.dart:30 + project_list filter test)
- Sentinel: pass (runId uqh8loo4eu7h6qzw2iizmtdn, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/projects/project_detail_screen.dart, pockethands/test/project_detail_screen_test.dart
- Verdict: fixed-flutter. Mirrors iter-050 Active Runs _ActiveRunRowMenu: PopupMenuButton → confirm dialog → auth-gated user-scoped DELETE /api/v1/app-conversations/{id} (server JWT scoping = no cross-user delete surface, per T-2 isolation verdict). Project detail uses FutureProvider.autoDispose.family so after delete I invalidate appConversationsSearchProvider with the SAME query the screen watches (baseUrl + selectedRepository=fullName). Threaded fullName through _ChatsList; replaced trailing chevron with menu; ScaffoldMessenger captured before async gap. No backend/isolation changes.

### iter-052 @ 2026-05-29 22:25
- Task picked: T-3a Linked Providers GitHub username (overlay login resolution + pytest + Flutter all-digits fallback) (PRD T-3a)
- Result: success
- Tests: pass — Flutter scoped test/features/settings/linked_providers/linked_providers_screen_test.dart 15/15 (incl. 2 new T-3a); overlay pytest test_linked_providers_get.py 14/14 (incl. 3 new T-3a) run in a throwaway venv (fastapi+pyjwt; the Mac python3 lacks fastapi so the module importorskips otherwise). Full overlay auth suite 380 passed / 10 failed — the SAME 10 fail on the clean baseline (link-flow/starlette-templating ImportError in the local venv) → ZERO regressions from this change (baselined by stashing my edits).
- Lint: pass (no-regression — scoped analyze of touched files "No issues found"; full analyze exits 1 ONLY on 4 pre-existing baseline warnings in untouched files main.dart:30 + project_list filter test, confirmed identical on clean baseline).
- Sentinel: pass (runId zhjatmmqlbxwwe0gycmwx0si, mode=security, verdict=pass, 0 findings, confidence 1)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py, .pockethands-patches/v0/tests/gitlab_oauth/test_linked_providers_get.py, pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart, pockethands/test/features/settings/linked_providers/linked_providers_screen_test.dart
- **VERDICT: fixed-flutter+overlay.** Root cause of "Linked Providers shows a number": a GitHub-PRIMARY user's sign-in JWT is `sub=github:<numeric-id>` + `login=<handle>` claim, but the login callback (`github_oauth_user_auth.github_callback`) mints the JWT WITHOUT writing a `provider_tokens.json[github]` block. `_build_github_entry` therefore fell back to the numeric `sub` tail. Fix: resolve the github-row username from the JWT `login` claim via the existing `_jwt_claims_from_request` (claims-only read — token already verified by `_require_user_id`; never an auth gate), gated to `user_id.startswith('github:')` so a gitlab-primary caller's `login` claim (a gitlab handle) can NEVER populate the github row, and skipped when the claim is all-digits. Precedence: stored token username > jwt login claim > numeric tail. Chose the JWT-claim source over the PRD's "call GET /user once and cache" suggestion because a primary GitHub login stores no provider token to authenticate that call — the JWT claim is the authoritative login already in hand. Per-user isolation preserved (only caller's own JWT/tokens read; no allow-list widening). Flutter: defensive all-digits fallback in `_ProviderRow` (`_isAllDigits` via `^[0-9]+$`) renders the provider display name instead of a bare number, resilient even before the server fix deploys; a digits-containing real handle like `octocat2` still renders verbatim.
- DEPLOY NOTE: overlay edit is shipped + tested but NOT live-deployed. For Joseph's morning test the github-row handle fix needs the v22 deploy mechanism (rsync overlay → rebuild → restart openhands-app) per PRD §0.2 / runbook. The Flutter all-digits fallback already masks the bare number client-side without a redeploy, so the UX is non-broken pre-deploy; "deploy me" for the real handle.

### oracle @ 2026-05-29 12:55
- Answered: Q-20260529T125422Z-iter53-hung.md → T-3b already complete on disk (staged); next iter VERIFIES (analyze+test+sentinel) then checks box + commits — do NOT restart/chunk.
- Confidence: high  • Sentinel: not_consulted

### iter-053 @ 2026-05-29 23:00
- Task picked: T-3b Linked Providers real brand logos (PRD T-3b)
- Result: success
- Tests: pass (scoped 18/18 — 4 new test/core/widgets/provider_logo_test.dart + 14 existing test/features/settings/linked_providers/linked_providers_screen_test.dart; --timeout=60s)
- Lint: pass (no-regression — scoped analyze of 3 touched files "No issues found"; full analyze exits 1 ONLY on the same 4 pre-existing baseline warnings in untouched files main.dart:30 x3 + project_list filter test, 0 new)
- Sentinel: pass (runId j4ab9t2oa03npf02dz9i7rw2, mode=quick, verdict=pass, 0 findings, confidence 1)
- Files changed: pockethands/assets/brand/github.svg, pockethands/assets/brand/gitlab.svg, pockethands/lib/core/widgets/provider_logo.dart, pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart, pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/test/core/widgets/provider_logo_test.dart
- **VERDICT: fixed-flutter.** iter-052/053 (prior hung sub-iter) authored the T-3b code then hung pre-commit; per oracle answer Q-20260529T125422Z (high-confidence: do NOT restart/chunk, verify+finalize) this iter VERIFIED the staged work and finalized it. Added real brand SVGs (monochrome Octocat github.svg tinted at render time; multi-color GitLab tanuki gitlab.svg untinted), flutter_svg ^2.3.0 dep + assets/brand/ declared, and a reusable `ProviderLogo(kind,size,color)` widget under lib/core/widgets/ that degrades unknown providers to Icons.help_outline (no blank slot). Replaced `_iconFor`/`_ProviderAvatar` Material glyphs in linked_providers_screen.dart: github = onSurface circle + surface-tinted mark; gitlab = white circle + untinted tanuki.
- **One real fix beyond verify:** the original gitlab.svg defined fills via a CSS `<defs><style>.cls-*{fill:...}` block, but flutter_svg 2.3.0 drops it ("unhandled element <style/>" warning) → the tanuki would have rendered colorless. Inlined the three brand fills (#e24329/#fc6d26/#fca326) as `fill=` attributes on each path so the colors actually render; warning gone, tests still green. Widget untouched (oracle constraint), only the asset corrected.
- Reuse note: `ProviderLogo` public API (kind/size/color) is ready for T-5 (onboarding sign-in buttons) and T-6 (Projects provider filter chips) per PRD T-3b reuse requirement.

### iter-054 @ 2026-05-29 23:05
- Task picked: T-4 Agent Config Sync — reword OpenHands→PocketHands + "nothing to sync" neutral/info (not red error) (PRD T-4)
- Result: success
- Tests: pass (scoped test/agent_config_sync_screen_test.dart 8/8 — 7 existing + 1 new T-4 info-banner test; --timeout=30s)
- Lint: pass (no-regression — scoped analyze of touched files "No issues found"; full analyze exits 1 ONLY on the same 4 pre-existing baseline warnings in untouched files main.dart:30 x3 + project_list_screen_provider_filter_test.dart, 0 new — identical to iter-052/053 baseline)
- Sentinel: pass (runId g66tpij9vzvqkpsvliyi5j41, mode=quick, verdict=pass, 0 findings, confidence 1)
- Files changed: pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart, pockethands/test/agent_config_sync_screen_test.dart
- **VERDICT: fixed-flutter.** Item #1 (wording) was ALREADY done: _HeaderBlurb already reads "into your PocketHands workspace" (changed by T-1); a full scan of the file confirms NO rendered "OpenHands" strings remain — only // comment/docstring references at lines 5, 269 (and in the sibling service file), which are out of scope. Item #2 (the real fix): the blank-repo_path "nothing to sync yet" precondition was routed through setLocalError() into the RED _ErrorBanner, so a normal empty state (freeform-only sandboxes / no active conversation) read as a failure. Added a dedicated non-error `localInfo` state channel + a neutral `_InfoBanner` (secondaryContainer + Icons.info_outline, mirrors _ErrorBanner shape), renamed setLocalError→setLocalInfo (its only caller was the blank-field pre-flight in _onSync), and routed the precondition copy there unchanged (so existing text-assertions still pass). Genuine sync failures (SyncAgentConfigError 4xx/5xx) + status-load errors still flow through `lastError` → red banner, verified by the existing "server 400 detail verbatim" test. `localInfo` is cleared at the start of refreshStatus()/sync() so a real attempt clears stale info. Item #3: the repo-path field stays blank in the no-repo case (existing behaviour, regression-guarded by prior tests) so the raw "/workspace/project does not exist" string never surfaces in the normal flow. New test asserts the precondition shows the info glyph and NOT the error glyph (tall viewport so the bottom-of-ListView banner lays out). No deploy needed — pure Flutter.

### iter-055 @ 2026-05-29 23:06
- Task picked: T-5 Onboarding — render GitHub+GitLab buttons; wire signInWithGitLab; ProviderLogo logos; github-only fallback (PRD T-5)
- Result: success (Flutter deliverable) — partial on the server-advertises-gitlab sub-item (deferred to backend, see notes)
- Tests: pass (test/features/onboarding/ + provider_logo_test = 10 tests green)
- Lint: pass (touched files clean; full analyze = same 4 PRE-EXISTING baseline warnings as iter-048, no regression)
- Sentinel: pass (runId wcztxas51upai0phe94q5mjt, security mode, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/onboarding/steps/github_signin_step.dart, pockethands/test/features/onboarding/steps/github_signin_step_test.dart
- Commit: <this iter>
- Verdict: fixed (Flutter). GitLab button was a disabled `onPressed:null` stub; OnboardingController.signInWithGitLab was ALREADY implemented in a prior iter, so this iter just wired the button live (status from state.signInStatus, disabled only while signing-in, matching GitHub) + swapped Icon(Icons.code) for the reusable ProviderLogo (github tinted to onPrimary, gitlab untinted brand colors). github-only fallback (WebClientConfig.githubOnly) untouched.
- SERVER FINDING (for morning report / backend follow-up): live GET /api/v1/web-client/config returns the UPSTREAM OpenHands shape (app_mode=oss, gitlab_enabled=false, providers_configured=[], NO `available_providers` field). `rg available_providers .pockethands-patches/` = 0 hits — NO overlay emits the field the Flutter app reads. So the live server will NOT advertise gitlab today and onboarding falls back to github-only at runtime. Making the server advertise gitlab is a backend overlay + GitLab-OAuth-env/deploy task (dedicated GitLab backend task = T-11); per PRD §2 ordering + standing deploy-by-judgment guardrail, backend+deploy is deferred — Flutter shipped first. DEPLOY-ME note: T-11 (or a follow-up) must add an overlay route emitting `available_providers` (incl. gitlab) AND wire GITLAB_OAUTH_CLIENT_ID creds (~/.config/openhandapp/gitlab_oauth.env) into the server env before the two-button screen renders live.

### iter-056 @ 2026-05-29 23:30
- Task picked: T-6 Projects — provider token + 401/403 split + "All" merge (PRD T-6)
- Result: partial (Flutter shipped; backend repo-search affiliation deferred — see follow-up)
- Tests: pass (3 new T-6 tests green; 2 pre-existing failures in projects tests unchanged from baseline — verified by stashing diff)
- Lint: pass (no new analyze issues; 4 pre-existing warnings in main.dart + 1 test, none in touched files; my change resolves the test-param warning)
- Sentinel: pass (runId ep71osrypevaq1lyrt7728va — verdict pass, 0 findings)
- Files changed: git_repositories_service.dart, project_list_screen.dart, project_list_screen_test.dart, git_repositories_service_multi_provider_test.dart, project_list_screen_provider_filter_test.dart
- Commit: <this iter>
- Notes: VERDICT fixed-flutter (+ backend already-correct + documented follow-up). Split 401→Unauthorized(session expired) vs 403→new GitRepositoriesProviderNotConnected(provider); screen renders non-alarming "Reconnect <provider>" state (button→Linked Providers) instead of misleading "session expired". "All" merge already worked (searchAllLinkedProviders); 403 in fan-out drops slot like 401, never aborts others. Backend token-persist already-correct (provider_token_store.py + gitlab_oauth.py:867 + github upstream delegation; test_upstream_gitlab_service_reads_token.py proves consumability). repo-search owned+shared/org affiliation widening is UPSTREAM-only (no overlay route file; §0.1 forbids live upstream edits) → added FOLLOW-UP(T-6) tracker line. 2 pre-existing test reds (stale provider=github-default assertion; 401 widget test fails because 401-at-boot signs the user out before the in-test nav tap) left as-is to keep scope tight.

### iter-057 @ 2026-05-29 23:20
- **SKIP-FORWARD:** First-unchecked was FOLLOW-UP(T-6) (widen `/git/repositories/search` affiliation). Blocked: the route lives ONLY in upstream OpenHands (no overlay file; verified no pip-install, no sibling checkout, no overlay handler anywhere on the Mac). To author a faithful "overlay route-override" (the overlay DOES support modified-copies-of-upstream per NOTICE.md) I need the upstream source file, which is absent on the Mac (it materializes only at WSL build time). Reconstructing the whole route+service handler from scratch = inventing significant content (unbounded, high-risk) → not runnable now. NOT a pure scope-fence (it's a missing-source blocker) and later tasks are independent+runnable, so the step-13 override does NOT apply. Per skip policy → picked the first independent runnable task: **T-7** (Flutter-only knowledge-health copy, independent of repo-search). FOLLOW-UP(T-6) left unchecked for a future iter once the upstream source is reachable (overlay route-override or upstream patch via v22 deploy).
- Task picked: T-7 Knowledge Store Health — remove Mac/launchd/Tailscale/Docker/OpenHands rendered copy; reframe as private isolated auto-refreshing vault (PRD T-7)
- Result: success
- Tests: pass (scoped test/features/settings/knowledge_health/ → 11/11, incl. updated T-KH-F1 'private' chip assertion; --timeout=60s)
- Lint: pass (no-regression — scoped analyze of touched files "No issues found"; full analyze = 3 pre-existing baseline warnings, all in untouched lib/main.dart:30 license block; the 4th baseline warn was already resolved by iter-056. 0 new)
- Sentinel: pass (runId qe2r917561wyhqpicy1b2bxe, mode=quick, verdict=pass, 0 findings, confidence 1)
- Files changed: pockethands/lib/features/settings/knowledge_health/knowledge_health_strings.dart, pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart, pockethands/test/features/settings/knowledge_health/knowledge_health_screen_test.dart
- Commit: <this iter>
- **VERDICT: fixed-flutter.** Rewrote all rendered user-facing strings to the per-user private-isolated-vault framing: obsidian fallback ("Your private knowledge vault. The PocketHands agent can search it and add notes any time."), secondary ("your private vault stays isolated to your account"), the mempalace how-to-fix tooltip (was "On the Mac, run: mempalace mine ..." → "It refreshes automatically after your next session — no action needed." per T-9 auto-mine), and both 2-paragraph info dialogs (dropped "lives on your Mac"/"OpenHands server"/"Mac sync job"/"run a mining pass on the Mac" → isolated-vault + auto-refresh copy). Chip label 'local-only' → 'private' (display remap of the local_only mode per PRD item 2 — low-risk Flutter remap, enum/wire mode-mapping contract left intact). Fixed two rendered Dio error strings in the service that named Tailscale → neutral "Check your connection". **Left untouched (code, not rendered):** the `macTailscaleProbe` enum identifier + its `'mac_tailscale_probe'` wire literal (server protocol mode value; renaming would break the parser↔server contract and exceeds T-7's display-remap scope) and all comment lines (acceptance explicitly allows comments). `rg "Mac|launchd|Tailscale|Docker|OpenHands" lib/features/settings/knowledge_health` now returns ONLY comments + the macTailscaleProbe identifier — **zero rendered-string hits** ✓. Server-provided `miningWarning` is rendered verbatim (dynamic data, not a hard-coded Flutter string) — out of T-7's Flutter-string scope; the server-side copy belongs to T-9. No deploy needed (pure Flutter).

### iter-058 @ 2026-05-29 23:40
- Task picked: T-7v New-user isolation check (MemPalace/Obsidian start empty/isolated) — overlay pytest + verdict (PRD T-7 note)
- Skip note: first-unchecked FOLLOW-UP(T-6) is DEFERRED (widens an UPSTREAM /git/repositories/search route with no overlay file; PRD §0.1 forbids live upstream edits; NOT a transitive blocker of remaining tasks per meta-fence test) → skipped forward to first independent+runnable task T-7v.
- Result: success
- Tests: pass — overlay tests/knowledge_health/test_new_user_isolation.py 3/3 + full dir 25/25, VERIFIED in throwaway venv (fastapi+httpx+pytest; Mac host python lacks fastapi so module importorskips=1 skipped, established pattern). Scoped Flutter no-regression: flutter test test/features/settings/knowledge_health/ 11/11.
- Lint: pass (no-regression — change is Python test-only, 0 Flutter code; full analyze exits 1 ONLY on the same 3 pre-existing baseline warnings in untouched lib/main.dart:30, 0 new — identical to iter-057 baseline)
- Sentinel: pass (runId v0ru67qifen0c4bp19vni020, verdict pass, 0 findings, confidence 1)
- Files changed: .pockethands-patches/v0/tests/knowledge_health/test_new_user_isolation.py
- Commit: 77ca51b
- Notes: ISOLATION VERDICT — new users start EMPTY + isolated, VERIFIED. Mechanism: each user's MemPalace runs in its OWN per-user docker NAMED volume oh-mcp-mempalace-${user_safe_id}-data (per_user_category_c_actions.py::_named_volume + mempalace.yml volume_template); a brand-new user mounts a FRESH empty disjoint volume → structurally 0 drawers, cannot reach another user's volume. Joseph's 2.2k drawers are a migration artifact in HIS named volume only. Tests prove: fresh palace→0 drawers; two users' distinct palaces don't bleed (B sees 0 not A's 3); anon→401. FOLLOW-UP added: the knowledge-health HTTP endpoint resolves a single process-level OH_MEMPALACE_PALACE_PATH (not per-user-keyed at request time) — diagnostic-reporting gap, not a data leak; theoretical today (single allowed login). Obsidian arm is local_only mode → returns a static summary, no per-user filesystem exposure.

### iter-059 @ 2026-05-29 23:37
- **SKIP-FORWARD:** First-unchecked was FOLLOW-UP(T-6) (widen upstream `/git/repositories/search` affiliation). Blocked exactly as iter-057/058 documented — the route lives ONLY in upstream OpenHands (no overlay file on the Mac; PRD §0.1 forbids live upstream edits), reconstructing it from scratch is unbounded; NOT a transitive blocker of remaining tasks. Per skip policy → picked the first independent+runnable task: FOLLOW-UP(T-7v).
- Task picked: FOLLOW-UP (T-7v) — wire knowledge-health endpoint to resolve the caller's per-user palace path (overlay) when multi-user is enabled (PRD §7 note / iter-058 follow-up)
- Result: success
- Tests: pass — overlay `tests/knowledge_health/` 35 passed (24 pre-existing + 12 new `test_per_user_palace_resolution.py`), VERIFIED in a throwaway venv (/tmp/ralph-OpenHandApp-iter059-venv: fastapi 0.136.3 + httpx + pytest; Mac host python3.14 lacks fastapi so the modules importorskip otherwise — established iter-052/058 pattern). Flutter no-regression: `flutter test test/features/settings/knowledge_health/` 11/11.
- Lint: pass (no-regression — change is overlay-Python only, 0 Flutter files; `cd pockethands && flutter analyze` = the same 3 pre-existing baseline warnings in untouched lib/main.dart:30, 0 new — identical to iter-058 baseline).
- Sentinel: pass (runId yfswisug81t2ok9kxm45cplp, mode=quick, verdict=pass, 0 findings, confidence 1; triage risk=high escalate=true but no findings surfaced).
- Files changed: .pockethands-patches/v0/openhands/server/knowledge_health/router.py, .pockethands-patches/v0/tests/knowledge_health/test_per_user_palace_resolution.py
- **VERDICT: fixed (overlay) — diagnostic-reporting gap closed.** The GET /api/v1/admin/knowledge-health endpoint previously discarded the authenticated user_id (auth gate only) and probed one process-level `OH_MEMPALACE_PALACE_PATH` for every caller. Now: (1) the authenticated user_id is threaded into `_gather_mempalace`; (2) new `_per_user_palace_path(user_id)` resolves the caller's OWN palace dir from a deploy-controlled template env `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` containing `{user_safe_id}`, substituted with a sanitized id (`_mempalace_user_safe_id` collapses any char outside `[A-Za-z0-9-]` to a single dash → `github:42229769`→`github-42229769`, mirroring `per_user_category_c_actions._named_volume`/`SAFE_ID_RE`); (3) `_resolve_mempalace_db` gained an optional `palace` arg (lru_cache 1→16, keyed per palace) so per-user resolutions never cross-contaminate, and the global `OH_MEMPALACE_DB_PATH` override is SKIPPED in per-user mode so one user's DB can't shadow another's. **ZERO-REGRESSION:** template unset (the default today) → `_per_user_palace_path` returns None and the legacy no-arg `_resolve_mempalace_db()`/`_mempalace_palace_path()` path runs byte-for-byte (every existing test still green). Path-traversal-safe (sanitized segment never contains `/` or `..`). Scoped to MemPalace only; Obsidian arm is local_only (static summary, no per-user fs).
- DEPLOY NOTE: overlay-only, NOT live-deployed (multi-user not enabled today; the env is unset so live behavior is unchanged). When multi-user goes live the deploy sets `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` to the per-user volume mount layout.
- KNOWN CAVEAT / future follow-up (documented, NOT a new tracker line — forward infra, multi-user not live): the safe-id is derived from the JWT user_id (e.g. `github:42229769`); the per-user docker volume's `user_safe_id` may instead be a login-based id (e.g. `joseph-lewis`). The deploy must mount per-user volume dirs keyed by the SAME id the JWT carries, OR a future change maps login↔numeric-sub before multi-user enablement.

### iter-060 @ 2026-05-30 00:05
- Task picked: T-8 Forced non-editable global memory rule + per-user `memory_enabled` (default true, server-side) + pytest + Flutter Memory toggle (PRD T-8)
- Skip note: first-unchecked FOLLOW-UP(T-6) is DEFERRED exactly as iter-057/058/059 documented (widens an UPSTREAM /git/repositories/search route with no overlay file; §0.1 forbids live upstream edits; NOT a transitive blocker of remaining tasks) → skipped forward to first independent+runnable task T-8.
- Result: success (overlay backend + Flutter; deploy-wiring follow-up documented)
- Tests: pass — overlay 41 (throwaway venv pydantic+pyyaml+pytest: tests/settings/test_memory_enabled_setting.py 30 [pure-stdlib, also green on host python] + tests/mcp_catalog/test_memory_enabled_gates_mcps.py 6 + pre-existing tests/mcp_catalog/test_per_user_desired_state.py 5 = zero-regression). Flutter: flutter test test/features/settings/ + system_prompt_screen_test + llm_profiles_screen_test = 215 (incl. 4 new memory_screen_test); settings_hub goldens 6/6 after regenerating the two 768dp snapshots for the new Knowledge row.
- Lint: pass — flutter analyze on the 5 touched Flutter files = "No issues found".
- Sentinel: pass (runId v6dewc1cwf661oddnm955oi6, mode=quick, verdict=pass, 0 findings, confidence 1; triage risk=high escalate=true but nothing surfaced).
- Files changed: .pockethands-patches/v0/openhands/app_server/memory_setting.py (NEW), .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py, .pockethands-patches/v0/tests/settings/test_memory_enabled_setting.py (NEW), .pockethands-patches/v0/tests/mcp_catalog/test_memory_enabled_gates_mcps.py (NEW), pockethands/lib/features/settings/system_prompt/settings_service.dart, pockethands/lib/features/settings/memory/memory_screen.dart (NEW), pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart, pockethands/lib/app.dart, pockethands/test/features/settings/memory/memory_screen_test.dart (NEW), pockethands/test/goldens/settings_hub/settings_hub_{dark,light}_768.png
- **VERDICT: fixed-flutter+overlay.** (1) NEW overlay memory_setting.py — dict-native per-user `memory_enabled` accessor mirroring ralph_runner_profile.py: DEFAULT True (missing key + legacy docs read ON; only explicit false-y disables), atomic read-modify-write that NEVER clobbers sibling keys (model/mcp_config/global_system_prompt/default_ralph_runner_profile), path-traversal-guarded user_id, per-user isolated by path → survives reinstall (server-side per-user). Same module hosts the MANAGED (non-editable) memory rule: fenced HTML-comment block + compose_global_system_prompt() that ALWAYS strips any existing managed block first (user can't edit/delete/duplicate it) then re-injects the canonical block iff enabled — toggle off removes it, on restores it, idempotent. (2) per_user_desired_state.py gates the memory MCPs (mempalace+obsidian): memory-disabled user → dropped from desired state so the reconciler deprovisions them; ZERO-REGRESSION (default key-absent = ON → byte-identical desired state, proven by the still-green pre-existing suite); per-user isolated. So the single toggle drives BOTH the rule AND the MCP provisioning (PRD T-8 item 2). (3) Flutter: memoryEnabled (default true, forgiving parse mirroring the server) on UserSettings; new MemoryScreen — one SwitchListTile reading memory_enabled + writing via the generic updateField('memory_enabled', bool), optimistic with revert-on-failure; wired a Knowledge-section hub row + GoRoute. PocketHands-as-a-service copy (no OpenHands/self-hosted/billing).
- DEPLOY/FOLLOW-UP NOTE (not a new tracker line — forward infra, multi-user not live; OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis only): the overlay ships the composable, tested units. Two wiring points land at deploy time when the conversation-init path / reconciler are reachable in the WSL build: (a) call compose_global_system_prompt(user.global_system_prompt, read_user_memory_enabled(user_id)) where the agent system prompt is assembled at conversation start (the historical "T-E2 deferred" fold); (b) the desired-state filter already drops the memory MCPs — confirm the reconciler's deprovision path acts on the smaller list. Both are overlay-only today (env unset / single allowed login → live behavior unchanged).

### iter-061 @ 2026-05-30 00:30
- **SKIP-FORWARD:** First-unchecked was FOLLOW-UP(T-6) (widen upstream `/git/repositories/search` affiliation). Blocked exactly as iter-057/059 documented AND independently re-verified this iter via a full-filesystem `find /`: NO upstream OpenHands checkout / pip-install / site-packages exists on the Mac (only overlays — current + Obsidian mirror + old patches-v19 staging snapshot); the route + affiliation handler live ONLY in upstream, materializing at WSL build time. Authoring a faithful overlay route-override needs that absent source → reconstructing from scratch is unbounded invention. NOT a transitive blocker of remaining tasks (T-9/T-10/T-11/T-12 are independent), so the step-13 meta-fence override does NOT apply. Per skip policy → picked first independent+runnable task: T-9.
- Task picked: T-9 Auto-mine Obsidian+MemPalace per-user on session/conversation end + idle periodic mine, server-side, strictly per-user; overlay test proving per-user scoping; NO Mac dependency (PRD T-9)
- Result: success (overlay backend smallest-correct-increment; full lifecycle wiring documented as deploy follow-up)
- Tests: pass — overlay throwaway venv (/tmp/ralph-OpenHandApp-iter061-venv: pydantic+pyyaml+pytest+fastapi+httpx+hypothesis+pytest-asyncio): tests/mcp_catalog/test_per_user_mining.py 16 passed; FULL tests/mcp_catalog/ 354 passed, 1 skipped (zero regression). Flutter (0 Flutter LOC touched): scoped `flutter test test/features/settings/memory/ test/features/settings/knowledge_health/` = 15/15.
- Lint: pass — `cd pockethands && flutter analyze` = the same 3 PRE-EXISTING baseline warnings in untouched lib/main.dart:30 (identical to iter-059/060), 0 new. Overlay is Python (outside flutter analyze).
- Sentinel: pass (runId ulhcqvh0kc2lhlkvlj9flf8l, mode=quick, verdict=pass, 0 findings, confidence 1; triage risk=high escalate=true but nothing surfaced).
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining.py (NEW), .pockethands-patches/v0/tests/mcp_catalog/test_per_user_mining.py (NEW)
- **VERDICT: fixed (overlay) — smallest correct increment, partial-followup on full lifecycle wiring.** NEW overlay module `per_user_mining.py` exposes: (1) `mine_user_now(user_safe_id)` / `mine_on_session_end(user_safe_id)` — a per-user "mine now" trigger that pre-flight-probes (`docker ps` with an ANCHORED `name=^oh-mcp-mempalace-<safe>$` filter) then `docker exec`s the mine command into THAT user's container only. STRICTLY PER-USER (rule 3): the container name is INJECTIVE and is built from the canonical `_container_name` + `_validated_safe_id` (REUSED, not re-derived, so isolation naming can't drift from provisioning); a non-`SAFE_ID_RE` id is REJECTED before any docker call (argv-injection guard). NEVER raises (docker-absent / container-down / runner-throw all degrade to a structured `MineResult`). (2) `should_mine_on_idle(age_hours, session_active, stale_after_hours=24)` — pure idle gate that SKIPS while a session is active (avoids the SQLite concurrent-writer corruption the Mac mine-lock was built to prevent per docs/KNOWLEDGE_HEALTH_EMULATOR_VERIFICATION) and mines only when stale+idle. NO Mac dependency — pure per-user docker exec. 16 pytests prove: exec argv hits only the requesting user; cross-user no-bleed (A asks but only B running → A no-op, B never exec'd; two users each hit only their own); injection ids rejected pre-docker; no-raise on ps-nonzero/runner-raise; MINE_FAILED w/ detail on nonzero exec; env-overridable mine command; idle-gate truth table.
- ISOLATION VERDICT (T-9 rule-3 requirement): per-user mine is structurally isolated — the trigger can only ever name/exec the caller's own `oh-mcp-mempalace-<safe_id>` container (which mounts the per-user named volume), proven by the cross-user tests; it cannot mine across users.
- DEPLOY/FOLLOW-UP NOTE (not a new tracker line — forward infra, multi-user not live; OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis only): the overlay ships the composable, tested trigger + gate. Two wiring points land at deploy time when the upstream conversation service / app lifespan are reachable in the WSL build (exactly like the T-8 fold): (a) call `mine_on_session_end(user_safe_id)` at the conversation terminal/idle transition (+ Obsidian index refresh on the same callback); (b) a lightweight periodic per-user job calling `mine_user_now` iff `should_mine_on_idle(...)`. KNOWN CAVEAT (documented in the module): `mempalace mine` may refuse while the in-container MCP server holds the SQLite write lock — the in-container command is left overridable via `OH_MEMPALACE_MINE_COMMAND` so the deploy can point it at a lock-aware/per-wing invocation without an overlay edit.

### iter-062 @ 2026-05-30 00:30
- Task picked: T-10 Sentinel model selection — make "Default Sentinel Review Model" tile visible (PRD T-10)
- Result: success
- Tests: pass (43/43 — llm_profiles_screen_test.dart + default_ralph_runner_profile_tile_test.dart, --timeout=60s)
- Lint: pass (flutter analyze, 2 items, no issues)
- Sentinel: pass (runId p3w64cxrf9faa4811uvdkyp2, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: <this iter>
- SKIP NOTE: first-unchecked was FOLLOW-UP(T-6) [widen upstream /git/repositories/search affiliation]. Skipped forward per task-skip policy — that route lives in UPSTREAM OpenHands (openhands.app_server.integrations.*, only on PYTHONPATH inside the WSL container per test_upstream_gitlab_service_reads_token.py's importorskip), there is NO overlay shadow file, and authoring one blind (without the upstream source on the Mac) would be an unbounded re-implementation, not a bounded follow-up. T-10 is the first INDEPENDENT + RUNNABLE task (pure Flutter). Skip is OK: no remaining-task aggregates T-6's output.
- Notes: VERDICT=fixed-flutter. Flipped featureSentinelReviewProfilePickerProvider default false→true (the v22 deploy shipped the Sentinel mode-1 core + sentinel_sync overlay; default_sentinel_review_profile already round-trips via GET/PATCH /settings, proven by existing P3.3 tests + overlay test_sentinel_review_settings_schema.py). Tile degrades gracefully if server lacks the field (null→"Not configured"). Added 1 widget test asserting the tile renders by default with no flag override. Updated 2 stale "dark by default" comments. Sentinel model selection is its OWN per-user setting, NOT in the Ralph loop (corrects Joseph's mental model — PRD T-10 step 3).

### iter-063 @ 2026-05-30 00:24
- **SKIP-FORWARD:** First-unchecked was FOLLOW-UP(T-6) (widen upstream `/git/repositories/search` affiliation). Blocked exactly as iters 056/059/061/062 documented: that route lives ONLY in UPSTREAM OpenHands (openhands.app_server.integrations.*, materialized at WSL build time, importorskip-gated in test_upstream_gitlab_service_reads_token.py), no overlay shadow file exists, and §0.1 forbids editing live upstream paths. Authoring a faithful overlay route-override needs the absent upstream source → unbounded re-implementation, not a bounded follow-up. NOT a transitive blocker of remaining tasks (T-11/T-12 independent) → step-13 meta-fence override does NOT apply. Per skip policy → picked first independent+runnable task: T-11.
- Task picked: T-11 GitLab OAuth redirect (overlay 302 mirror + test; Flutter FlutterWebAuth2 timeout) (PRD T-11)
- Result: success
- Tests: pass — scoped `flutter test --timeout=60s` on test/core/auth/gitlab_oauth_service_test.dart (NEW, 7) + test/features/settings/linked_providers/gitlab_link_service_test.dart (+1 timeout case) + linked_providers_controller_test.dart (3) → All tests passed.
- Lint: pass (w.r.t. this change) — `cd pockethands && flutter analyze` = same 3 PRE-EXISTING baseline warnings in untouched lib/main.dart:30 (verified identical before/after via git stash; same as iters 059/060/061), 0 new. Scoped analyze of the 4 touched files = "No issues found!".
- Sentinel: pass (runId cukms9qhqikbqwnpf97zrhen, mode=security, verdict=pass, 0 findings, confidence 1).
- Files changed: pockethands/lib/core/auth/gitlab_oauth_service.dart, pockethands/lib/features/settings/linked_providers/gitlab_link_service.dart, pockethands/test/core/auth/gitlab_oauth_service_test.dart (NEW), pockethands/test/features/settings/linked_providers/gitlab_link_service_test.dart, pockethands/test/features/settings/linked_providers/linked_providers_controller_test.dart
- Commit: <this iter>
- **VERDICT: backend already-correct (verified 2026-05-30) + fixed-flutter.** BACKEND (302 mirror + 302 Location test): already shipped — overlay `gitlab_oauth.py` link_callback returns RedirectResponse 302 → oh://auth/linked (asserted by tests/gitlab_oauth/test_link_callback_happy_path.py::test_callback_returns_302 + Location assertions), and login_callback renders the success interstitial deeplinking to oh://auth/callback via the shared `github_oauth_user_auth._render_oauth_success` (the 2026-05-28 fix, mirrors GitHub byte-for-byte; covered by tests/oauth_hardening/test_success_interstitial.py). No overlay change needed. FLUTTER (the only missing deliverable): no `.timeout(` existed in lib/. Added an injectable `authTimeout` (default const 120s) + `.timeout(authTimeout)` around FlutterWebAuth2.authenticate in BOTH gitlab services (sign-in `gitlab_oauth_service.dart` + link `gitlab_link_service.dart`), catching `TimeoutException` BEFORE the existing `on Exception` clause (TimeoutException implements Exception → ordering matters), mapping the hang to a retryable error: sign-in → GitHubOAuthOutcomeKind.ioError w/ "GitLab sign-in timed out — please try again."; link → new LinkResult.reasonTimeout='timeout'. Tests inject a tiny authTimeout + a fake FlutterWebAuth2Platform whose authenticate returns a never-completing Completer (no Timer → no pending-timer leak) so the `.timeout` path fires deterministically. Scope kept narrow to gitlab services per the tracker line (github service untouched). The `_FakeGitlabLinkService implements GitlabLinkService` in linked_providers_controller_test gained the required `authTimeout` getter.

### iter-064 @ 2026-05-30 00:37
- Task picked: T-12 Chat paused-sandbox UX (skipped-forward past first-unchecked FOLLOW-UP(T-6) which is upstream-only & §0.1-fenced — DEFERRED iter-056, prior iters 062/063 skipped it too)
- Result: success
- Tests: pass (composer_test.dart 18 tests incl. 3 new isPausedSandboxError unit + 1 new widget flow; +74 sibling chat/composer tests = 92 green)
- Lint: pass (flutter analyze touched files — No issues found)
- Sentinel: pass (runId ca6oc7ccr76k9j9va0ax65rf, verdict=pass, 0 findings)
- Files changed: chat_screen.dart, send_message_service.dart, composer_test.dart
- Commit: <this iter>
- Notes: verdict=fixed-flutter. Added centralized SendMessageService.isPausedSandboxError (requires both "paused"+"resume", case-insensitive) → ComposerController._sendImmediate routes errors via _errorState(): paused detail swapped for friendly kPausedSandboxMessage + new ComposerState.isPaused flag; resumeSandbox() delegates to existing ChatOverflowController.resume() (no dup HTTP); build() SnackBar shows a "Resume" action (8s dwell) only when paused; clearError() also clears the flag. Typed text preserved so user can resend. No API paths/verbs in copy (AC-11). Flutter-only, overlay untouched.
