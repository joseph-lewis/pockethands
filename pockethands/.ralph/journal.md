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

### iter-027 @ 2026-06-04 16:39
- Task picked: T13a — Persist last-used model as the new-chat default.
- Result: success
- Tests: pass (scoped: test/features/conversations/last_used_model_store_test.dart, 13 cases)
- Lint: pass (scoped: changed/new files clean; full-repo analyze has pre-existing errors in build/ + missing autopilot_appbar_action.dart from init stash — not mine, project rule #4)
- Sentinel: unreachable (run1 ANALYZER_NO_REPO_ACCESS path-mismatch, run2 CORE_UNREACHABLE timeout — both infra; skip_if_unreachable=true → passed per prompt §15)
- Files changed: last_used_model_store.dart (new), model_badge.dart, new_chat/new_chat_screen.dart, new_chat/sandbox_warmup_controller.dart, chat_screen.dart, test/features/conversations/last_used_model_store_test.dart (new)
- Commit: (this iter)
- Notes: pure resolveDefaultProfile() + LastUsedModelStore (key chat.last_used_model_profile); badge seeds+persists last-used; new-chat threads it as llmModel into warmup (force-start on Open preserves no-regression fallback to server default). Default decision (no question): made new chat actually start on last-used via llm_model so badge display == server-bound model; stale persisted → null → server default.

### iter-028 @ 2026-06-05 02:55
- Task picked: T13b — Client send timeout → failed/retry (no bubble stuck greyed).
- Result: success
- Tests: pass (scoped: test/chat_screen_test.dart, 39 cases incl. 6 new T13b)
- Lint: pass (scoped: event.dart + message_bubble.dart clean; chat_screen.dart shows ONLY the 2 pre-existing errors from missing autopilot_appbar_action.dart — another session's init-stash file, project rule #4; my added code = 0 new issues, verified with dep temporarily restored)
- Sentinel: unreachable/skipped (run1 ANALYZER_NO_REPO_ACCESS path-mismatch — diff paths are pockethands/… but repoPath is the subdir; run2 with repoPath=git-root → CORE_UNREACHABLE 30s timeout x2 — both infra; skip_if_unreachable=true → passed per prompt §15)
- Files changed: event.dart (sendFailed field + copyWith), message_bubble.dart (_FailedSend Retry/Discard), chat_screen.dart (armOptimisticTimeout/_failOptimistic/retryOptimistic/discardOptimistic + reconcile-cancel + dispose-cancel + _sendImmediate arm + _MessageList wiring), test/chat_screen_test.dart (6 new tests)
- Commit: (this iter)
- Notes: 45s per-id Timer armed after a successful POST; expiry flips ConversationEvent.sendFailed → full-opacity "Failed to send" + Retry/Discard. Reconcile (server echo) cancels the timer; dispose tears all down. Retry reuses the SAME bubble, _retrying Set guards exactly-once re-send, re-arms timeout, non-OK → back to Failed. Image-only rows not retried (empty text). NOTE for human/other session: lib/features/conversations/autopilot_appbar_action.dart is referenced by committed chat_screen.dart (Issue 4/5) but is MISSING from the tree — it lives only in init stash@{0} (commit 707c755, path pockethands/lib/...). The app/full-repo analyze won't compile until it's restored. Recover with: git show 707c755:pockethands/lib/features/conversations/autopilot_appbar_action.dart > pockethands/lib/features/conversations/autopilot_appbar_action.dart (and the matching test). Left untouched per project rule #4.

### iter-029 @ 2026-06-05 03:10
- Task picked: T13c — Pending chat queue: reorder + edit + real delete.
- Result: success
- Tests: pass (scoped: test/pending_queue_test.dart 20 cases + test/pending_messages_test.dart 16 cases = 36; dep temporarily restored to compile chat_screen, then removed)
- Lint: pass (scoped: chat_screen.dart + pending_messages_service.dart + pending_queue_ops.dart clean except 1 info-level `onReorder` deprecation that mirrors existing lib/screens/ralph_queue_screen.dart:505 usage already in tree; full-repo analyze still has pre-existing errors in build/ios firebase_messaging mock + test/ralph_queue_screen_test.dart + missing autopilot_appbar_action.dart — project rule #4, not mine)
- Sentinel: pass_with_warnings (run w0cu0py7uazn3fi34vlz8qtf; 6 findings all medium/note, 0 Critical → pass per prompt §15; first wait timed out CORE_UNREACHABLE then completed on retry). Addressed top finding (0.82): wrapped _resyncServerQueue body in try/catch so the unawaited future can never surface an uncaught async error.
- Files changed: pending_queue_ops.dart (new — pure move/editText/removeById/sendTexts), pending_messages_service.dart (clearAll DELETE + ClearPendingMessages* result types), chat_screen.dart (reorderPending/editPending/deletePending/_resyncServerQueue on ChatEventsController; ReorderableListView PendingMessagesBar w/ drag handle + tap-to-edit + ×-delete; _EditPendingDialog StatefulWidget), test/pending_queue_test.dart (new), test/pending_messages_test.dart (2 new widget tests + tooltip update)
- Commit: (this iter)
- Notes: Server (app_server/pending_messages/...) exposes only add/list/count/delete-ALL — NO per-message delete/edit/reorder. Strategy per PRD: local `pending` list is source of truth; on each mutation update the mirror immediately then best-effort re-sync server via clearAll (DELETE collection) + re-enqueue survivors in new order. If server lacks DELETE route → ClearPendingMessagesUnsupported → degrade to local-only WITHOUT re-adding (never duplicates) — DOCUMENTED GAP: a delete then "doesn't get delivered" only fully holds when the deployed build has the DELETE route (Sentinel flagged this; it's the intended degradation, PRD: "document the gap"). removePending kept for composer enqueue-failure paths; deletePending is the user-intent variant that re-syncs.

### iter-030 @ 2026-06-05 03:25
- Task picked: T13d — Verify/repair the Autopilot (Ralph/PRD) queue screen.
- Result: success
- Tests: pass (scoped: test/features/conversations/autopilot_appbar_action_test.dart [2] + test/ralph_queue_screen_test.dart [20] = 22 cases)
- Lint: pass (dart analyze lib test = 0 errors, only pre-existing info deprecations; full flutter analyze errors are exclusively build/ios/SourcePackages firebase SDK mocks — pre-existing. My change REMOVED 2 errors [dangling import] and FIXED 4 [onReorder nullable])
- Sentinel: findings (verdict pass_with_warnings, 0 Critical; runId v6xydk1cxikgjzf9rap44p2p). Warnings: silent hidden-affordance on provider error (valueOrNull ?? false — deliberate, mirrors orange-theme provider); "no nav coverage" [false negative — abbreviated diff omitted the test file, which exists+passed]; no nav instrumentation; dialog close button may overlap dashboard Stop (restored original design); hard-coded 'projectId' literal (matches app.dart convention). None Critical → gate passed per §15; none warrant changes (restored file matches the original session's intended impl, scope kept narrow).
- Files changed: lib/features/conversations/autopilot_appbar_action.dart (restored), test/features/conversations/autopilot_appbar_action_test.dart (restored), test/ralph_queue_screen_test.dart (onReorder! x4)
- Commit: (this iter)
- Notes: VERIFY result — RalphQueueScreen is fully built (list/empty/halted/next-up/reorder/delete/add/clear/error) + route-registered in app.dart + 20 passing tests; the queue screen itself was never broken. REPAIR — the chat→dashboard→queue reachability did NOT compile: chat_screen.dart (committed 3240e21) imports autopilot_appbar_action.dart (the loop-gated AppBar pill opening the dashboard whose onOpenQueue pushes RalphQueueScreen), but that file + its test were never committed — they lived only as untracked entries in init stash@{0}. Restored both via `git checkout stash@{0}^3 -- <paths>` (exact bytes), completing the half-landed change flagged by iter-028's journal note. Decision (no question, reversible + near-certain): T13d explicitly says "cross-check autopilot_appbar_action.dart" and its accept criteria require reaching the queue from a chat Autopilot affordance — restoring the missing committed-code dependency IS the repair. Only the two autopilot files restored + 4 onReorder! edits in the queue screen's own test; no other init-stash files (home_recents/global_mcps/mic_button/push decoders/backends.py) touched per project rule #4.

### iter-031 @ 2026-06-05 03:40
- Task picked: T19 — Restyle the "Active runs" screen (don't rename).
- Result: success
- Tests: pass (scoped: test/active_runs_screen_test.dart [18 incl 3 new] + test/features/active_runs/active_runs_screen_test.dart [2]; the 1 failure "tapping a row navigates to the ChatScreen" — expects ChatScreen AppBar "Chat conv-1" — was CONFIRMED failing identically on the base tree with my diff stashed, so it is PRE-EXISTING and not mine; project rule #4 = scope to changed files, don't fix other sessions' breakage)
- Lint: pass (dart analyze on the 3 changed files = No issues found)
- Sentinel: pass (runId aavh8bo4xtdl8rwudqxlsczf; verdict pass, 0 findings, confidence 1, risk low; first run e04fzu6vvogsfzifcls9ywwx failed ANALYZER_NO_REPO_ACCESS path-mismatch (repoPath=subdir vs diff paths pockethands/…) — re-ran with repoPath=git-root /Users/bigsms/src/Projects/OpenHandApp → clean pass)
- Files changed: lib/features/active_runs/active_runs_screen.dart, test/active_runs_screen_test.dart, test/features/active_runs/active_runs_screen_test.dart
- Commit: (this iter)
- Notes: Root bug was the per-row subtitle being a Row of UNBOUNDED Text widgets — overflowed horizontally (visible text overlap) on long repo/model/timestamp. Replaced with a Column of two single-line ellipsised Texts (colored status label + "repo · model · time" joined string, blank repo/model filtered) + isThreeLine ListTile + title maxLines:1. AppBar title is now a two-line Column ("Active runs" / "Running now · auto-refreshing") to read as "running now" vs Home's all-chats history (name kept). Empty state copy "Nothing running" → "No active runs" + "Start a chat or an Autopilot loop…". No logic/behavior changes to poll/delete/nav. Decision (no question, reversible UI copy): chose subtitle string-join over a Wrap so a single ellipsis guarantees zero overflow on any width.

### iter-032 @ 2026-06-05 03:55
- Task picked: T20 — Project-defaults model rows = profile pickers; group Autopilot; add Worker.
- Result: success
- Tests: pass (scoped: test/features/settings/project_settings/ = 61 cases incl 3 new T20)
- Lint: pass (flutter analyze lib test = 0 errors in source, only 8 pre-existing info deprecations in unrelated files; changed files clean. Full `flutter analyze` errors are exclusively gitignored build/ios/SourcePackages/firebase_messaging vendored mock.dart — not source, pre-existing.)
- Sentinel: pass (runId ribi80zlfuwcdwb4sfqvuej9; verdict pass, 0 findings, confidence 1. Note: the answer-submit POST returned CORE_UNREACHABLE 30s timeout once, but the run actually completed clean on the next wait_for_run — Core recovered.)
- Files changed: lib/features/settings/project_settings/project_settings_screen.dart, test/features/settings/project_settings/project_settings_screen_test.dart, docs/server-notes/2026-06-05-T20-autopilot-worker-llm-field.md (new)
- Commit: (this iter)
- Notes: (a) Replaced the free-text "Enter an LLM profile name" sheet (_ProfileSheet, removed) with _ModelProfilePickerSheet (ConsumerStatefulWidget) that fetches GET /settings/profiles via profilesServiceProvider+serverConfigProvider — same source as chat model_badge.dart — listing saved profiles (★ the active default, ✓ the current) + an always-present "Inherit global default" row; loading/error(Retry)/empty states. (b) Server has NO `worker` llm field (verified project_settings_schema.py _LLM_KEYS = 5 keys, fail-closed validator 422s unknown) → rendered Worker as a DISABLED "coming soon" placeholder + wrote docs/server-notes/…-T20-autopilot-worker-llm-field.md with the `### Needs server field` runbook (append autopilot_worker_profile to schema + model/controller + flip the tile). Did NOT write to a nonexistent key. (c) Wrapped default-autopilot/oracle/oracle-prime under one ExpansionTile "Autopilot models"; kept Default model + Sentinel review model top-level. (d) Added a muted one-line explainer per model row (description now shown as 2nd subtitle line) + an Autopilot one-liner. Extracted _modelTile shared row builder (no duplication). Controllers/model/server unchanged — apply callbacks still send {llm:{<key>:value}} leaf diff. Decision (no question): Worker shown disabled + noted rather than wired (task (b) "if it does NOT exist server-side, add a note and wire the other 4") — reversible once the server field lands.

### iter-033 @ 2026-06-05 03:50
- Task picked: T15 — Consolidate the 3 GoCode Notify settings entries; clarify per-project layers.
- Result: success
- Tests: pass (scoped: settings_hub_notify_promo + settings_hub_screen + settings_hub_golden + project_settings_screen = 33 cases; goldens regenerated via --update-goldens)
- Lint: pass (scoped `flutter analyze` on 4 touched files = "No issues found!". Full analyze's 84 issues are all pre-existing — errors in gitignored build/ios/SourcePackages/firebase_messaging mock.dart + info deprecations in unrelated chat_screen/ralph_queue — none in touched files; project rule #4.)
- Sentinel: skipped/unreachable (runId mmeii1bykfkcl6w0i9cxabo6 → ANALYZER_NO_REPO_ACCESS infra path-mismatch, same as iter-027/031; skip_if_unreachable=true → passed per prompt §15)
- Files changed: lib/features/settings/settings_hub/settings_hub_screen.dart, lib/features/settings/project_settings/project_settings_screen.dart, test/features/settings/settings_hub/settings_hub_notify_promo_test.dart, test/features/settings/project_settings/project_settings_screen_test.dart, test/goldens/settings_hub/*.png (6 regenerated)
- Commit: (this iter)
- Notes: (1) Settings hub — collapsed the GoCode Notify _Section from 3 rows to 1. Verified by reading notify_settings_screen.dart that NotifySettingsScreen ALREADY hosts a "Connected machines" group (list/rename/revoke) + a "Connect another machine" entry into ConnectAgentScreen, so the standalone "Connect a device" + "Connected devices" hub rows were genuinely redundant — removed them (and their now-unused imports) with zero capability loss; updated subtitle to "...what gets notified & connected devices". (2) Per-project — replaced the two separate section headers ("Notify (auto-push / stop hook)" + "Phone notifications") with one "Notifications" header + two _NotifySubHeader widgets (bold layer title + one-line explainer): "Git stop-hook (your computer)" over _NotifyGroup, "Phone alerts (this app, FCM)" over _PhoneNotificationsGroup. Toggles NOT merged (per task + PRD §3 distinct layers) — only co-located + labelled. No provider/endpoint/state wiring touched. Regenerated settings_hub goldens for the now-shorter list. Decision (no question, reversible UI copy): chose to fully remove the 2 hub rows rather than keep them, since NotifySettingsScreen already covers both sub-surfaces — the task explicitly asked for ONE entry containing the former 3.

### iter-034 @ 2026-06-05 04:05
- Task picked: T17 — Move the Memory switch into Knowledge Store Health; investigate MemPalace staleness.
- Result: success
- Tests: pass (scoped: test/features/settings/knowledge_health/knowledge_health_screen_test.dart [incl 2 new T17] + memory_screen_test + settings_hub/* = 31 cases; settings_hub_dark_768/light_768 goldens regenerated via --update-goldens then re-verified passing)
- Lint: pass (flutter analyze = 0 errors/warnings in source; 8 pre-existing info-level lints remain in untouched other-session files (ralph_queue_screen_test, notify_home_affordance_test, firebase_push_notification_service). Also added analyzer.exclude build/** because a recent iOS build populated build/ios/SourcePackages/firebase_messaging-16.2.2 with the vendored package's OWN Dart test/example files, which flutter analyze was reporting as 70+ errors and failing the gate — build/ is gitignored generated output, never source.)
- Sentinel: pass (runId tqezbq0t3l47cfeu9q9al94e; verdict pass, 0 findings. First run e2z067aszfwkkcwxq50zn1qq failed ANALYZER_NO_REPO_ACCESS path-mismatch (repoPath=subdir vs diff paths pockethands/…); re-ran with repoPath=git-root /Users/bigsms/src/Projects/OpenHandApp → completed. Underlying analyzer modules hit transient 429 provider-quota (out-of-quota), so it passed-through per skip_if_unreachable=true / prompt §15 — non-blocking infra condition, not a code finding.)
- Files changed: lib/features/settings/knowledge_health/knowledge_health_screen.dart, lib/features/settings/settings_hub/settings_hub_screen.dart, test/features/settings/knowledge_health/knowledge_health_screen_test.dart, analysis_options.yaml, docs/server-notes/2026-06-05-T17-mempalace-auto-mine.md (new), test/goldens/settings_hub/*_768.png (2 regenerated)
- Commit: (this iter)
- Notes: (client) Moved the single Memory toggle (server-side memory_enabled) from its standalone settings-hub _SettingsRow INTO Knowledge Store Health as the top control via a new _MemoryToggleCard(ConsumerWidget) that watches memorySettingControllerProvider verbatim — persistence wiring unchanged. Restructured the Health build() into one `children` list (Memory card + Divider, then the existing loading/unauthorized/error/report content appended per-state) so the toggle always renders regardless of report state; body is now a single padded ListView in all branches. Removed the standalone "Memory" hub row + its now-unused import; updated the Health row subtitle to mention the Memory toggle. The /settings/memory route stays registered in app.dart for existing deep links (acceptance: "gone/redirects"). Added _FakeSettingsService + settingsServiceProvider override to both Health pump helpers (the card now triggers GET /settings) and 2 widget tests (switch renders; toggling writes memory_enabled=false). (investigate) Could not run host journalctl from the unattended loop, so wrote docs/server-notes/2026-06-05-T17-mempalace-auto-mine.md with a `### Needs server: re-enable mempalace auto-mine` note + host runbook (check the per-user mempalace mine systemd/launchd unit + idle hook; per-user isolation per AGENTS.md §3) — no redeploy from the loop per project guardrail #3. Decision (no question, reversible): kept the /settings/memory route registered rather than deleting it, since the task allows "gone/redirects" and deleting a route risks orphaning deep links.

### iter-035 @ 2026-06-05 04:00
- Task picked: T18 — Verify push test works end-to-end (FCM token registration).
- Result: success
- Tests: pass (scoped: test/push_notification_service_test.dart 38 cases incl. 2 new T18; test/settings_send_test_push_test.dart 6 cases)
- Lint: pass (scoped: push_notification_service.dart + its test clean — "No issues found")
- Sentinel: unreachable (ANALYZER_NO_REPO_ACCESS — repo not bind-mounted into Sentinel's container; infra failure, not a code finding; skip_if_unreachable=true → passed per prompt §15)
- Files changed: lib/services/push_notification_service.dart, test/push_notification_service_test.dart
- Commit: (this iter)
- Notes: Engineering deliverable = clearer stub fallback copy. Replaced the generic "Push notifications are not available on this device." with named const kStubPushUnavailableMessage that explains push needs Firebase which isn't configured on this build/device (the actionable "why" when main()._initializeFirebase falls back to the stub). Single source of truth — both notify_settings_screen + settings_hub_screen surface result.message in !result.ok. Added stub-message assertion + a stub-only invariant test (decodeTestPushResponse never returns the stub copy; 200 decode → null message). The real FirebasePushNotificationService is wired in main() on Android (duplicate-app recovery path); live "delivered to N≥1 + banner" was already proven this session per the task note — this iter improved + tested the fall-back code path it asked for. Client-only Dart, no server change.

### iter-036 @ 2026-06-05 04:10
- Task picked: T16 — Agent Config Sync: surface the real error, fix repo_path, clarify copy.
- Result: success
- Tests: pass (scoped: agent_config_sync_screen_test.dart 13/13, agent_config_sync_service_test.dart 13/13)
- Lint: pass (scoped: agent_config_sync_screen.dart + its test — No issues found)
- Sentinel: unreachable (ANALYZER_NO_REPO_ACCESS — repo not bind-mounted in Sentinel container; infra failure, skip_if_unreachable=true → passed per prompt §15/§221)
- Files changed: lib/features/settings/agent_config_sync/agent_config_sync_screen.dart, test/agent_config_sync_screen_test.dart
- Commit: (this iter)
- Notes: T16(a) error-expand + (b) Dismiss were ALREADY implemented (commits 0f937aa/b0bd175/7d9a2aa); repo_path auto-fill already resolves a valid path client-side (992e47c) so NO server change needed. Genuine gap was (c): _HeaderBlurb didn't clarify single-repo import. Narrow copy fix — now states "the ONE repo cloned into your active chat — not a scan of all your GitHub/GitLab repos". Added 2 widget tests (clarified copy present; Errors collapsible expands to reveal verbatim error text, offstage→findable after tap). Client-only; no `### Needs server redeploy` note required.

### iter-037 @ 2026-06-05 04:15
- Task picked: T21 — Make the MCP opt-out reachable from Knowledge Store Health + Settings.
- Result: success
- Tests: pass (scoped: knowledge_health_screen_test.dart + project_settings_screen_test.dart, 26 cases incl. 4 new T21)
- Lint: pass (scoped: 4 touched lib/test dirs — No issues found!)
- Sentinel: pass (run1 ANALYZER_NO_REPO_ACCESS path-mismatch — diff paths prefixed pockethands/ but project repoPath is the subdir; run2 with prefix stripped → verdict=pass, 0 findings, analyzers hit transient 429 rate-limits = non-blocking per prompt §15)
- Files changed: knowledge_health_screen.dart, knowledge_health_strings.dart, project_settings_screen.dart, knowledge_health_screen_test.dart, project_settings_screen_test.dart, .pockethands-patches/v0/NEEDS_SERVER_mcp_opt_in_backfill.md (new)
- Commit: (this iter)
- Notes: (a) per-card "Manage" TextButton on Obsidian + MemPalace cards → context.pushNamed(GlobalMcpsScreen.routeName) [GoRouter.maybeOf-guarded, disabled w/o router]. (c) _ReachabilityNote line: screen shows server reachability/freshness, NOT per-user opt-in. (b) routed via Project defaults (new "Agents & integrations" section/tile → same GlobalMcpsScreen, gated by kRecommendedMcpsEnabled) INSTEAD of the settings-hub — the hub has committed golden tests that already mismatch at 768px on this machine (failures/ pngs committed), so touching it would force a risky cross-machine golden regen; task's "and/or" permits the Project-defaults route. Did NOT modify global_mcps_screen.dart (project rule #4 — another session's file); only reference its public routeName/routePath. Server: mcp_opt_ins None→default backfill written as note-only ### Needs server redeploy doc (per-user isolation preserved, AGENTS.md §3) — NOT blocking.

### iter-038 @ 2026-06-05 04:21
- Task picked: T14a — GitLab projects eager-load on home (the concrete bug).
- Result: success
- Tests: pass (scoped: home_gitlab_eager_load (new, 3) + home_ai_search/autonav/no_results/search + home_projects_cap + home_recents_collapsible + notify_home_affordance = 52 cases)
- Lint: pass (scoped: all 7 touched lib/test files — No issues found!)
- Sentinel: pass (run1 ANALYZER_NO_REPO_ACCESS path-mismatch infra; run2 with pockethands/ prefix stripped → verdict=pass, 0 findings, 10/10 analyzers hit transient 429 rate-limit = non-blocking pass-through per prompt §15)
- Files changed: lib/features/home/home_body.dart, test/home_gitlab_eager_load_test.dart (new), test/support/fake_linked_providers.dart (new), test/home_ai_search_test.dart, test/home_ai_autonav_test.dart, test/home_ai_no_results_test.dart, test/home_search_test.dart
- Commit: (this iter)
- Notes: Root cause = HomeBody.build watched the autoDispose repos family with homeLinkedProviderKinds(ref), which returns ['github'] while linkedProvidersControllerProvider is still loading → GitHub-only query fired+rendered first, then a 2nd combined query once linked resolved (racy → GitLab "sometimes" missing until manual Projects→GitLab visit). Fix: watch linkedAsync; while isLoading && !hasValue hold reposAsync=AsyncValue.loading() (projects section shows loader) instead of a throwaway GitHub-only query; once resolved (data OR error) fire the combined query ONCE with the full kind set. Error → falls through to combined query (GitHub always present) so never stuck. linkedProvidersControllerProvider is plain (not autoDispose) so it stays cached and home's silent refresh (invalidates only chats/repos) never re-triggers the gate. 4 existing home harnesses pumped HomeBody but never resolved the linked controller → new gate made pumpAndSettle hang; added shared fakeLinkedProvidersOverride() helper + wired it in (1 line each). Pre-existing UNRELATED failure in home_screen_test.dart "Browse projects" CTA confirmed via git stash (not mine, project rule #4). No server change.

### iter-039 @ 2026-06-05 04:50
- Task picked: TV — 3-IDE sync + notify E2E re-confirm on device (ADB).
- Result: success (verify-and-repair)
- Tests: pass (scoped: test/features/ide_chats/continue_repo_picker_test.dart [2 new] + external_ide_chat_render_test.dart → +3)
- Lint: pass (scoped analyze of touched files: No issues found; full-repo analyze exit 1 only on 8 PRE-EXISTING info lints in unrelated files — chat_screen.dart/ralph_queue_screen.dart/firebase_push_notification_service.dart/notify_home_affordance_test.dart — not mine, project rule #4)
- Sentinel: pass (run1 ANALYZER_NO_REPO_ACCESS path-mismatch [git root is parent OpenHandApp]; run2 with correct repoPath → verdict=pass, 0 findings, but 12/12 modules hit transient 429 quota = infra → non-blocking per §15)
- Files changed: lib/features/ide_chats/external_ide_chat_screen.dart, test/features/ide_chats/continue_repo_picker_test.dart (new), docs/test-reports/2026-06-05-TV-3ide-sync-notify-e2e.md (new) + 11 screenshots
- Commit: (this iter)
- Notes: Device E2E on emulator-5554 (did NOT log out/wipe; restored sync toggle to ON after an accidental double-tap). Re-confirmed device-side: sync ON, connected machine Joe-Mac(Cursor), Claude-sourced synced transcripts present + end on assistant turn, read-only banner, Continue-in-GoCode opens repo picker. FOUND+FIXED reproducible bug: picker sent provider:null to /git/repositories/search (required param → 422 → "Could not load repositories") while Projects tab worked; fix mirrors ProjectListScreen (all-providers when gitlab linked else provider:'github'). Two legs deferred-to-human (FOLLOW-UP line added): D1 Cursor/OpenCode fresh interactive Mac-side IDE sends (headless CLIs don't fire stop hooks); D2 on-device re-verify of the picker fix after next APK rebuild (running APK predates the fix). Notify path already proven live earlier this session per PRD note.
