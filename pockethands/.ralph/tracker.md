# Ralph Tracker — Offline Cache / Local-First (Issue #14)

> The loop picks the FIRST unchecked box every iteration. ORDER MATTERS — these
> tasks are dependency-ordered: foundations (deps+DB+serialization) → one vertical
> cache slice (projects) to prove the pattern → fan out to other domains →
> connectivity + outbox → hardening. The app must BUILD + pass tests after EVERY
> task. Each task has its own verification step in the PRD (§5, T-C1…T-C11).
>
> Full spec: .ralph/prd.md (copied from docs/POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md).
> Per-task acceptance criteria + file:line refs live there — read the matching
> T-CN section before implementing.

## Tasks

<!-- TASKS_START -->
- [x] T-C1 — Add drift + connectivity_plus + path_provider deps; create empty AppDatabase (cache_meta only) on a path_provider path; PROVE `flutter build apk --debug` AND iOS build both succeed + `flutter analyze` clean (native-dep build gate before any feature code).
- [x] T-C2 — Add lossless `toJson` (round-tripping `fromJson`, echo a raw map for forward-compat) to AppConversation, Repository, ConversationEvent, LlmProfile; unit tests assert `fromJson(toJson(x))==x` incl. optional/missing/unknown fields.
- [x] T-C3 — Add `activeAccountIdProvider` (github:<id> from account_store) + `cacheScopeProvider`; add the §4.4 drift tables (conversations, repositories, events, profiles, settings, outbox, meta) + DAOs with `WHERE account_id=?` baked in; RED-on-leak isolation unit test (account A rows invisible to account B) — AGENTS.md rule 3 gate.
- [x] T-C4a — Finish RepositoriesRepository SWR impl + refactor gitRepositoriesAllProvidersSearchProvider/gitRepositoriesSearchProvider to read through it + the git_repositories_service.dart / app_database.dart changes. Gate: flutter analyze clean on touched files only. Commit feat(cache): T-C4a.
- [x] T-C4b — Get repositories_repository_test.dart green (cache-first emit, cold-cache await, never-overwrite-on-empty, account isolation). Gate: flutter test test/features/projects/repositories_repository_test.dart only. Commit feat(cache): T-C4b.
- [x] T-C4c — Get projects_offline_cache_widget_test.dart green (1st launch spinner→data; 2nd launch OFFLINE stub shows cached projects + correct count; Home greeting count from cache). Gate: flutter test that one file only. Then check the T-C4 box, run Sentinel, commit feat(cache): T-C4c.
- [x] T-C4 — Projects vertical slice: RepositoriesRepository with stale-while-revalidate (emit cache → fetch via paginated searchAllLinkedProviders → upsert → drift watch() pushes), de-dup identity `(git_provider, full_name)`; refactor the git-repositories providers to read through it; widget test: 1st launch spinner→data, 2nd launch OFFLINE shows cached projects + correct count, Home greeting count from cache.
- [x] T-C5 — ConversationsRepository (SWR) keyed by `(account_id,id)` + by `selected_repository`; cache Home recent-chats AND per-project chat list; refactor appConversationsSearchProvider; offline launch shows last-known recent chats + project chat list ordered by last_updated_at; online revalidate without flicker (reuse the valueOrNull/hasValue swap from 6dc886a).
- [x] T-C6 — EventsRepository caches ConversationEvents per conversation (cache_events, ordered by seq); offline chat open hydrates the FULL last-known transcript (prompts + last AI message); the 2s poll only runs online; online open hydrates from cache instantly then appends new events.
- [x] FOLLOW-UP (T-C8): gate the ChatEventsController 2s poll on the ConnectivityController online signal (skip `_pollOnce`/`_scheduleNext` when offline) — deferred from T-C6 because `connectivity_plus` lands in T-C8. Today offline polls just fail-fast with no events while the cache serves the transcript (see chat_screen.dart `_pollOnce`).
- [x] T-C7a — Build SettingsCacheRepository (generic JSON-blob store over cache_settings, account-scoped read/write helpers) + ProfilesRepository (SWR over cache_profiles + cache_active_profile, mirrors ConversationsRepository) + Riverpod providers; unit tests (cache-first emit, cold-cache await+persist, never-overwrite-on-empty, account isolation, blob round-trip). Gate: flutter test the two new repo test files only + analyze touched files. Commit feat(cache): T-C7a.
- [x] T-C7b-1 — Route ProfilesListController.refresh() through ProfilesRepository so the LLM-profiles list hydrates cache-first (instant/offline paint, background revalidate). Controller-level unit test (cold-cache fetch+persist, warm-cache offline hydrate, null-scope passthrough). Gate: flutter test the new controller test file only + analyze touched files. Commit feat(cache): T-C7b-1.
- [x] T-C7b-2a — Hydrate SystemPromptController cache-first via SettingsCacheRepository (readBlob→seed savedValue, writeBlob on successful GET /settings, keep cache + swallow error on offline). Unit test the controller seam (cold-cache fetch+persist, warm-cache offline paint, null-scope passthrough, cold-cache offline error). Gate: flutter test the new test file only + analyze touched files. Commit feat(cache): T-C7b-2a.
- [x] T-C7b-2b — Hydrate RulesListController (global rules) cache-first via SettingsCacheRepository (UserSkill list blob; add UserSkill.toJson). Unit test the controller seam. Gate: flutter test the new test file only + analyze touched files. Commit feat(cache): T-C7b-2b.
- [x] T-C7b-2c — Hydrate McpListController (global MCP list) cache-first via SettingsCacheRepository (McpServerConfig list blob). Unit test the controller seam. Gate: flutter test the new test file only + analyze touched files. Commit feat(cache): T-C7b-2c.
- [x] T-C7b-2d — Hydrate ProjectSettingsController GLOBAL scope cache-first via SettingsCacheRepository (ProjectSettings blob under globalProjectSettings key; per-project scope is T-C7b-3). Unit test the global-scope seam. Gate: flutter test the new test file only + analyze touched files. Then check the T-C7b-2 box, commit feat(cache): T-C7b-2d.
- [x] T-C7b-2 — Hydrate the GLOBAL read-only settings controllers (system prompt, global rules, global MCP list, global project-settings) cache-first via SettingsCacheRepository (readBlob→decode→paint, writeBlob on successful fetch, never wipe on offline). Unit tests per controller seam. Gate: flutter test the new test file(s) only + analyze touched files. Commit feat(cache): T-C7b-2.
- [x] T-C7b-3 — Hydrate the PER-PROJECT read-only settings (project settings + notify settings) cache-first via SettingsCacheRepository; widget verify an offline read-only Settings/profiles screen renders last-known values (NO write path — offline edits disabled with a "reconnect to change" affordance). Then check the T-C7b + T-C7 boxes, run Sentinel, commit feat(cache): T-C7b-3.
- [x] T-C7b — Refactor the read-only Settings + LLM-profiles controllers/providers to hydrate from cache first (project/notify/global settings, system prompt, global rules, MCP list, LLM profiles + active profile); widget verify that offline a read-only Settings/profiles screen renders last-known values (NO write path — offline edits disabled with a clear "reconnect to change" affordance). Then check the T-C7 box, run Sentinel, commit feat(cache): T-C7b.
- [x] T-C7 — SettingsCacheRepository (generic blob store, cache_settings) for project/notify/global-project settings + system prompt + global rules + MCP list; ProfilesRepository for LLM profiles + active profile; controllers hydrate from cache first; every read-only Settings screen renders last-known values offline (NO write path — offline edits disabled with a clear "reconnect to change" affordance).
- [x] T-C8a — Add ConnectivityController over connectivity_plus (already in pubspec): an injectable ConnectivitySource wrapping Connectivity().onConnectivityChanged + checkConnectivity, a Notifier emitting unknown→online/offline, + provider. Unit test the controller seam with a fake source (initial probe → online/offline, stream transitions, empty/none-list ⇒ offline, dispose cancels sub). Gate: flutter test the new test file only + analyze touched files. Commit feat(cache): T-C8a.
- [x] T-C8b — Derive the tri-state (online-reachable | online-unreachable | offline) by combining ServerStatusController + ConnectivityController; wire ServerStatusPill (home_screen.dart:288) to GREEN/AMBER/RED. Unit-test the tri-state truth table. Gate: flutter test the new test file only + analyze touched files. Commit feat(cache): T-C8b.
- [x] T-C8c — When offline, repositories serve cache-only (skip the network fetch); wire the ConnectivityController online signal into the repository revalidate/cold-fetch paths. Unit test the offline-skip path. Then check the T-C8 box, run Sentinel, commit feat(cache): T-C8c. (ADB airplane-mode E2E is a verification step — defer per unattended rule if no emulator.)
- [x] T-C8 — Add connectivity_plus + ConnectivityController; combine with ServerStatusController into a derived tri-state (online-reachable | online-unreachable | offline); wire ServerStatusPill (home_screen.dart:288) to GREEN/AMBER/RED; when offline, repositories serve cache-only (skip network); unit-test the tri-state truth table; airplane-mode toggle → RED within ~1s, data still renders, reconnect → GREEN + silent revalidate.
- [x] T-C9 — Offline prompt outbox: composer writes to outbox_prompts when offline / on network send-failure, shows a "queued offline" chip; OutboxFlusher drains oldest-first on →online + on app start, backoff on failure, respects server 10/conv cap; tests: durable across app restart, no duplicate flush, attempts++ on failure, converts to normal pending/sent on success.
- [x] FOLLOW-UP (T-C9): give offline-queued bubbles a DISTINCT "⤴ queued offline" chip label (PRD §4.6) — iter-046 reuses the existing pending ghost-bubble (addPendingMessage) for the visual + poll-reconciliation, so the durable outbox + flush behaviour is complete and tested, but the bubble currently reads like a normal "agent busy" pending chip rather than a distinct offline-queued one. Add an isOffline flag on the synthesized bubble + render the ⤴ label in the pending bar (chat_screen.dart). Widget-test cautiously per the drift+riverpod runAsync guardrail.
- [x] T-C10 — Sign-out + account-switch cache wipe: delete that account_id's rows from every cache table + outbox on sign-out; verify no cross-account leakage on switch; implement TTL (7d) + LRU caps (§4.4) eviction opportunistically on launch; ADB two-account isolation test end-to-end (login preserved, NO logout/uninstall/wipe). [ADB two-account E2E DEFERRED — no emulator this unattended run; folds into the T-C11 final ADB sweep. Engineering + per-account isolation covered by test/core/cache/cache_maintenance_test.dart + T-C3 account_isolation_test.dart.]
- [ ] T-C11 — Bootstrap hydrate + perf pass: warm recent-chats/projects/active-profile caches during GoCodeApp.initState / right after AuthController resolves so Home paints from cache on first frame; measure cold-launch-to-interactive faster; Home↔Projects↔chat navigation instant on warm cache, no spinners when cache present; final DoD sweep (§9) + ADB airplane-mode E2E.
<!-- TASKS_END -->

## Definition of Done (final gate — verify all before declaring complete; PRD §9)

- Airplane-mode cold launch lands on Home with real cached recent chats, project count, projects list — no error screen.
- Opening a previously-viewed chat offline shows its full transcript incl. the last AI message (read-only "continue where I left off").
- All read-only Settings screens + LLM profiles render offline.
- Status dot RED offline / GREEN online / AMBER server-unreachable.
- Prompt composed offline is queued, survives app restart, auto-flushes on reconnect, behaves as a normal pending message.
- Two accounts on one device never see each other's cached data (ADB-verified).
- Sign-out wipes that account's cache; re-launch offline shows onboarding.
- Navigation visibly snappier on warm cache.
- `flutter analyze` clean; all unit/widget tests green; Sentinel pass; builds succeed on iOS + Android.

## When all boxes are checked

The loop will run a final full-suite test + lint pass, commit a completion message,
write `.ralph/SUMMARY.md`, and exit cleanly.
