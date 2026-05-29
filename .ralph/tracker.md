# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T-0 RECON: Run baseline `cd pockethands && flutter analyze && flutter test`; `git log --oneline -15` to see what the v22 deploy already shipped. Record baseline state in journal. For EACH task below, first check whether current code already does the right thing (the fresh-install test was 8h stale) — if already-correct, mark it and skip the edit with evidence in the journal. (PRD §0.3)
- [x] T-1 Remove "self-hosted"/"OpenHands" from ALL rendered user-facing strings → "PocketHands" (welcome step, server-url step, sync blurb, settings hub docs row, mcp catalog, file_upload error, allow-list error). Keep main.dart license attribution + technical `.openhands/` paths. No subscription/billing wording. `rg -n "self-hosted|self hosted" pockethands/lib` = 0 rendered hits. analyze+test green. (PRD T-1)
- [x] T-2 Active Runs / conversation-search isolation audit: determine (with evidence) whether `/app-conversations/search` leaks across users or the test convos are Joseph's own. If leak → overlay fix + isolation pytest (CRITICAL rule-3). If own → add a "Delete chat" UI action (Flutter, user-scoped). Confirm no unauthenticated conversation route. Journal verdict. (PRD T-2)
- [x] FOLLOW-UP (T-2): extend the user-scoped "Delete chat" overflow action to the project-detail chat list (project_detail_screen.dart) — the PRD T-2 body mentions it; iter-050 shipped it on Active Runs only to keep scope bounded.
- [x] T-3a Linked Providers GitHub username: overlay resolves GitHub login (not numeric id) for the linked-providers route + pytest; Flutter all-digits fallback in `_ProviderRow`. (PRD T-3a)
- [x] T-3b Linked Providers real brand logos: add github.svg + gitlab.svg assets + flutter_svg dep, reusable `ProviderLogo` widget, replace `_iconFor`/`_ProviderAvatar`. analyze+test green. (PRD T-3b)
- [x] T-4 Agent Config Sync: reword "OpenHands per-user namespace" → "PocketHands workspace"; turn the "nothing to sync" precondition into neutral/info copy (not a red error); red banner only on genuine sync failure. analyze+test green. (PRD T-4)
- [x] T-5 Onboarding: render BOTH GitHub + GitLab buttons when server advertises both; implement `OnboardingController.signInWithGitLab` (wire the disabled stub live); real brand logos via `ProviderLogo`; keep github-only fallback. Verify/wire server `/web-client/config` advertises gitlab (env/deploy if needed). analyze+test green. (PRD T-5)
- [x] T-6 Projects: overlay persists provider OAuth token at login + repo-search returns owned+shared/org repos + pytest; Flutter splits 401 (session expired) vs 403 (new "Reconnect <provider>" state); "All" merges both providers. analyze+test green. (PRD T-6)
- [x] FOLLOW-UP (T-6): widen upstream `/git/repositories/search` affiliation so it returns shared/org repos (GitHub `affiliation=owner,collaborator,organization_member`; GitLab `min_access_level`). DEFERRED iter-056 — this route lives in UPSTREAM OpenHands, not the overlay (no overlay file exists for it), and §0.1 forbids editing live upstream paths. Backend provider-token persistence is already-correct (provider_token_store + gitlab callback + github upstream delegation, proven by test_upstream_gitlab_service_reads_token.py). Needs an overlay route-override or an upstream patch coordinated via the v22 deploy mechanism. [DEFERRED — upstream/WSL-deploy: affiliation-widening lives in upstream `/git/repositories/search`, fenced out of the overlay by §0.1; Flutter side of T-6 shipped iter-056; oracle-approved Option 1 (Q-20260529T150205Z) — exact param change recorded in docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md]
- [x] T-7 Knowledge Store Health: remove ALL "Mac"/"launchd"/"Tailscale"/"Docker"/"OpenHands" rendered copy; reframe as the user's private isolated auto-refreshing vault; remap `local_only` display; remove "check Mac launchd job" tip. `rg` in knowledge_health dir = 0 rendered hits. analyze+test green. (PRD T-7)
- [x] T-7v New-user isolation check: verify a brand-new user's MemPalace + Obsidian start EMPTY/isolated (Joseph's 2.2k drawers are a migration artifact for him only). Overlay pytest or documented check proving 0-drawers + no cross-user visibility. Journal verdict. (PRD T-7 note)
- [x] FOLLOW-UP (T-7v): the knowledge-health HTTP endpoint (knowledge_health/router.py) resolves a single process-level OH_MEMPALACE_PALACE_PATH, so it is not per-user-keyed at request time — it reports whatever path the deploy configures, not the caller's own per-user named volume. REAL per-user data isolation is structural (per-user docker named volume oh-mcp-mempalace-${user}-data), so this is a diagnostic-reporting gap, not a data leak; theoretical today (OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis only). Wire the endpoint to resolve the caller's per-user palace path (overlay) when multi-user is enabled.
- [x] T-8 Forced non-editable global memory rule (managed system-prompt block via global_system_prompt) injected for memory-enabled users + per-user `memory_enabled` setting (default true, server-side, survives reinstall) + pytest (default-true, round-trip, never-clobber siblings); Flutter "Memory" toggle reconciled with Global MCPs obsidian/mempalace. analyze+test green. (PRD T-8)
- [x] T-9 Auto-mine Obsidian+MemPalace per-user on session/conversation end (+ idle periodic mine when no active session), server-side, strictly per-user; overlay test/dry-run proving per-user scoping; NO Mac dependency. Ship smallest correct increment if full lifecycle hook exceeds budget (journal the follow-up). (PRD T-9)
- [x] T-10 Sentinel model selection: make "Default Sentinel Review Model" tile visible (flip `featureSentinelReviewProfilePickerProvider` default true OR self-enable via server capability); verify `default_sentinel_review_profile` round-trips + sync chip status. analyze+test green. (PRD T-10)
- [x] T-11 GitLab OAuth redirect: overlay makes GitLab callback 302 back to `oh://auth/{linked,callback}` mirroring GitHub (+ test asserting the 302 Location); Flutter adds a timeout around `FlutterWebAuth2.authenticate` in gitlab services so a non-redirect becomes a retryable error not an infinite hang. analyze+test green. (PRD T-11)
- [x] T-12 Chat paused-sandbox UX: detect the paused error in `ComposerController.send`, replace the raw "Use POST .../resume" SnackBar with a friendly "This sandbox is paused — Resume" action wired to existing resume service; no API paths/verbs in copy. analyze+test green. (PRD T-12)
- [x] T-FINAL Re-run full `cd pockethands && flutter analyze && flutter test`; confirm §1 cross-cutting AC-1..AC-11 + AC-GREEN; ensure every task has a journal verdict (already-correct / fixed-flutter / fixed-flutter+overlay / partial-followup / isolation-verdict) so the morning /ralph-progress report is precise. (PRD §1, §4)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
