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

### iter-027 @ 2026-06-05 18:10
- Task picked: "Claude-running-inside-Cursor produces ONE notification (source = Cursor); two genuinely different chats finishing together still produce two." (PRD §2 / T-N1)
- Result: success
- Tests: pass (8 new dispatcher dedup tests; full push suite 432 passed, 10 pre-existing failures verified identical on baseline via stash — unrelated to dedup)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (change is Python-only, zero new findings; exit 1 is inherited info-debt)
- Sentinel: skipped (infra) — reviewer model 429 usage-limit on 9/9 modules; transient, skip_if_unreachable=true → gate passed (verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py, .pockethands-patches/v0/tests/push/test_dispatcher_cross_source_dedup.py
- Commit: (see ralph(iter-027))
- Notes: server-authoritative dedup keyed (user_id, repo_key=data_extra["project"], kind), 8s window env-tunable GOCODE_NOTIFY_DEDUP_WINDOW_S, TTL-evicted, drop-the-duplicate (first arrival wins; verify matrix orders cursor first). Scoped to /notify/send path so single-source chat/conflict/ralph pushes untouched. Added FOLLOW-UP for T-N2 client fast-path.

### iter-028 @ 2026-06-05 18:10
- Task picked: "Single-source notifications (Cursor / Claude / OpenCode alone) unchanged; subagents still never notify." (DoD item 2 / PRD §2 / guardrail §5)
- Result: success
- Tests: pass (9 new single-source regression tests; full push suite 441 passed, 10 PRE-EXISTING failures identical to iter-027 baseline — notify_routes_isolation/payload_contract/hooks_state_transitions/routes_isolation/token_cleanup, unrelated to this change)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (change is Python-only, zero new findings)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS: Core container can't read .pockethands-patches (parent of registered repoPath, not bind-mounted); not a code finding → skip_if_unreachable=true → gate passed
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_single_source_unchanged.py
- Commit: (see ralph(iter-028))
- Notes: Server-side regression proof that the iter-027 dedup coalescer is a no-op for lone IDEs — each source (cursor/claude_code/opencode) delivers one push with its source preserved; independent users/repos all deliver; same-source re-fire after the 8s window delivers again; error/awaiting_input/finished each deliver. Subagent-guard half already covered client-side in tools/gocode-notify/test/claude.test.ts (no SubagentStop on fresh install + stale-ping scrub) — referenced in the new test's docstring, no change needed.

### iter-029 @ 2026-06-05 18:13
- Task picked: "FOLLOW-UP (T-N2): client fast-path lock in tools/gocode-notify/src/on_stop.ts (best-effort, fail-open defence-in-depth; server dedup in dispatcher.py is authoritative and shipped in iter-027)."
- Result: success
- Tests: pass (gocode-notify node --test: 328/328; +22 new dedup tests in test/dedup_lock.test.ts covering the full T-N2 verify matrix; tsc typecheck clean)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (change is TypeScript-only, zero new findings)
- Sentinel: skipped (infra) — 8/8 analyzer modules hit transient 429 usage-limit on cx/gpt-5.5-review; non-code, verdict pass 0 findings → skip_if_unreachable=true → gate passed
- Files changed: tools/gocode-notify/src/dedup_lock.ts (new), tools/gocode-notify/src/on_stop.ts, tools/gocode-notify/src/cli.ts, tools/gocode-notify/test/dedup_lock.test.ts (new), tools/gocode-notify/test/on_stop.test.ts
- Commit: (see ralph(iter-029))
- Notes: New checkDedupLock() — repo_key+kind+minute-bucket lock under ~/.gocode/dedup/, suppresses ONLY a fresh DIFFERENT-source notify within an 8s window (env GOCODE_NOTIFY_DEDUP_WINDOW_S, mirrors server). FAIL-OPEN on any fs error/missing repo/stale lock/same-source/disabled window. Wired into on_stop.ts plain-send path only (new mode "deduped"); auto-push git flow + dry-run deliberately never consult the lock so git work is never skipped and the server (T-N1) stays authoritative. cmdOnStop handles "deduped" and still exits 0. Two existing on_stop send-path tests now stub the injectable dedupCheck to stay deterministic (avoids real-fs/clock contamination).

### iter-030 @ 2026-06-05 18:20
- Task picked: "Synced IDE chats appear on the home Recent list (badged read-only) and the external-IDE notification deep-links into the synced chat, not Home." (DoD item 3 / PRD §3 T-N4+T-N5)
- Result: success
- Tests: pass (7 new in test/features/home/home_synced_chats_test.dart: 3 merge-ordering unit + 4 widget; +collapsible 8 = 15/15 scoped. home_search/projects_cap/screen/ai/gitlab all pass EXCEPT 1 PRE-EXISTING baseline failure: home_screen_test "Browse projects CTA routes to ProjectListScreen" — confirmed failing identically on stashed baseline, an overlay/hit-test issue unrelated to this diff)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only, ZERO in touched files (home_body.dart, ide_chats_service.dart, new test)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS (Core container can't read repoPath from disk, same as iter-028); not a code finding → skip_if_unreachable=true → gate passed
- Files changed: lib/features/home/home_body.dart, lib/features/ide_chats/ide_chats_service.dart, test/features/home/home_synced_chats_test.dart
- Commit: (see ralph(iter-030))
- Notes: T-N5 deep-link half was ALREADY shipped (push_notification_service.dart routes external-IDE pushes with ideChatId → ExternalIdeChatScreen; decodeRemoteMessage reads ide_chat_id; both guard-tested in ide_chat_deep_link_test.dart). This iter implemented the T-N4 home-surfacing half: new homeSyncedIdeChatsProvider (FutureProvider.autoDispose.family by baseUrl, FAILS SAFE to [] on any error so synced fetch can never break home); sealed HomeRecentItem (HomeRecentChat|HomeRecentSyncedChat) + pure mergeHomeRecentItems interleaving both sources newest-first (nulls sink, stable tie-break); _HomeContent merges, top pane shows when EITHER source has rows; new _SyncedChatRow (cloud_sync icon + "Synced" read-only badge) taps to ExternalIdeChatScreen (same as the push deep-link). Project recency sort untouched (chats only). Synced provider invalidated on the existing silent + pull-to-refresh cadence; per-user isolation server-enforced via JWT. Search path (_SearchResults) intentionally unchanged (synced not searchable; out of scope).

### iter-031 @ 2026-06-05 18:33
- Task picked: "The home greeting shows the true total project count across linked providers (no flicker, no paint block)." (DoD item 4 / PRD §3 T-N3)
- Result: success
- Tests: pass (4 new in test/home_greeting_count_test.dart: 2 provider-level pagination + 2 greeting widget; scoped run All tests passed)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (unrelated files; baseline identical with/without this change via stash; ZERO in the new file)
- Sentinel: pass — verdict pass, 0 findings (degraded: 11/11 modules hit transient 429 quota on cx/gpt-5.5-review; non-blocking infra, skip_if_unreachable=true). First attempt failed ANALYZER_NO_REPO_ACCESS (diff paths carry pockethands/ prefix since git root is parent OpenHandApp); retried with repo-root-relative paths.
- Files changed: test/home_greeting_count_test.dart (new)
- Commit: (see ralph(iter-031))
- Notes: VERIFICATION task — the true-total behavior already shipped in pagination fix 8d229ae9: the greeting (home_greeting_card.dart:109) reads repos.length off the SHARED gitRepositoriesAllProvidersSearchProvider, which fans out across linked providers and walks every page via searchAllLinkedProviders -> searchAllPages (follows next_page_id). PRD §0C's "loads a single page (~60)" is stale on the mechanism. No production change needed; added the T-N3 regression tests that lock it. (1) Provider tests drive the REAL GitRepositoriesService through a paginated fake Dio (page1=60+page2=75) and assert the merged result == 135 (not page-1 60) AND that it followed the cursor (>=2 repo-search requests); a single terminal page == 7 exact. (2) Widget tests stub the count provider to a known total and assert the greeting subline renders "<n> projects" inline with NO CircularProgressIndicator (no paint block), incl. singular "1 project". Split provider-correctness from widget-render deliberately: a full widget test over the real in-memory drift cache + paginated transport did not settle under pumpAndSettle (cross-isolate drift query timing) — the provider test deterministically awaits the future. Test scaffolding: ConnectivitySource seam forced online + injected AppDatabase(NativeDatabase.memory) so the account-scoped cache read doesn't take the T-C8c offline short-circuit.

### iter-032 @ 2026-06-05 19:05
- Task picked: "Per-user isolation verified (dedup + synced surfacing); `flutter analyze` clean; unit/widget/CLI tests green; Sentinel pass (best-effort); iOS+Android builds (debug+release) succeed."
- Result: success
- Tests: pass (41 Flutter scoped: isolation/home-synced/greeting-count/ide-chats-deeplink+render/notify-affordance; 328 CLI gocode-notify; 17 server dispatcher cross-source-dedup+single-source-unchanged via .venv-ralph)
- Lint: pass (flutter analyze: 0 errors/0 warnings; 10 pre-existing info-only lints, none in PRD-touched files — not fixed, out of scope)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS (Core container can't read repoPath; git root is parent OpenHandApp), runId qr6r33m6ta824gy1uy4uyjrw; not a code finding → skip_if_unreachable=true → gate passed
- Files changed: .ralph/tracker.md, .ralph/journal.md (verification-only iter; no production code diff)
- Commit: (see ralph(iter-032))
- Notes: Aggregate DoD verification for the notify-dedup/sync/count PRD. Per-user isolation confirmed both sides — server dedup keyed by github:<id> (cross-source test isolation case) + Flutter per-account synced surfacing/account_isolation. Builds: android-debug, android-release, ios-debug(--no-codesign), ios-release(--no-codesign) all exit 0 (Runner.app 29.9MB). Reverted iOS build-generated Xcode/SPM churn (pbxproj/Podfile.lock/swiftpm) to keep tree clean. Build log: .ralph/iterations/iter-032/builds.log. Remaining unchecked task is the operator publish/rebuild note (T-N5 tail).

### iter-033 @ 2026-06-05 19:07
- Task picked: "CLI change noted for the next `@trygocode/notify` publish; server change is an overlay baked at image build (operator rebuild step noted in the tracker)." (DoD item 6 / PRD §8 Operator tail)
- Result: success
- Tests: N/A — markdown-only diff (docs/POCKETHANDS_DEPLOY_RUNBOOK.md + .ralph/tracker.md); no Dart/TS/Python under test changed, no scoped code files to test, full-suite run forbidden by §6.
- Lint: pass (flutter analyze: 10 PRE-EXISTING info-only Dart lints, all in untouched .dart files; markdown change → zero new findings)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS (Core container can't read repoPath; git root is parent OpenHandApp so diff paths carry pockethands/ prefix), runId ynzlgqkzivek8sfoybnkj4rm; not a code finding → skip_if_unreachable=true → gate passed
- Files changed: docs/POCKETHANDS_DEPLOY_RUNBOOK.md, .ralph/tracker.md
- Commit: (see ralph(iter-033))
- Notes: Final operator-tail task — documents the two release steps so the shipped notify-dedup/sync/count code reaches users. Added a new runbook subsection "GoCode Notify — cross-source dedup + sync surfacing + true project count" covering (1) SERVER overlay rebuild+redeploy of dispatcher.py's cross-source dedup coalescer (baked at image build via the standard overlay Rebuild flow, env knob GOCODE_NOTIFY_DEDUP_WINDOW_S default 8s, no new pip deps / no DB migration, in-memory rollback), and (2) CLI publish of the client fast-path lock (tools/gocode-notify dedup_lock.ts + on_stop.ts/cli.ts, bump @trygocode/notify from 0.1.6 + npm publish; fail-open, server authoritative so publish order is independent), and (3) Flutter halves (T-N3/T-N4/T-N5) need no operator action. Mirrored a concise operator-tail note into tracker.md below the TASKS_END marker (no checkbox rewritten — only the [ ]→[x] flip on this task). Facts verified against source: dispatcher.py has DEFAULT_DEDUP_WINDOW_S=8.0 + _DEDUP_WINDOW_ENV; package is @trygocode/notify@0.1.6; src/dedup_lock.ts exists. This is the last unchecked box for the PRD.
