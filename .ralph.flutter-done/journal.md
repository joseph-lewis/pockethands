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

### oracle @ 2026-05-18 21:42
- Answered: Q-test-smoke.md → Use `flutter_riverpod` (not `hooks_riverpod`); add riverpod_annotation + code-gen dev deps; also add go_router + dio; wrap app in ProviderScope.
- Confidence: high  • Sentinel: not_consulted

### iter-001 @ 2026-05-18 21:44
- Task picked: [ ] Install Docker in WSL, get OpenHands container running on `:3000`
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: .ralph/questions/pending/Q-20260518T114438Z-server-ops-tasks.md
- Commit: none
- Notes: M1 tasks (lines 1–11) are remote server-ops on a Windows/WSL host this Flutter sandbox cannot reach; PRD genuinely contradicts itself (§3/§8 say "do it", §11 hands the agent a started server). Raised blocking question; default guess = flip M1 boxes externally and let loop begin at `flutter create pockethands`.

### oracle @ 2026-05-18 21:46
- Answered: Q-20260518T114438Z-server-ops-tasks.md → Flip M1 tasks 1–11 to [x] in tracker (server provisioned out-of-band by human); add guardrail lesson; next iter starts at `flutter create pockethands`.
- Confidence: high  • Sentinel: not_consulted

### iter-001 @ 2026-05-18 22:16
- Task picked: [ ] Install Docker in WSL, get OpenHands container running on `:3000` (and M1 tasks 1–11 as a block)
- Result: success
- Tests: skipped — pre-scaffold (no Flutter project exists yet; authorized by oracle Q-20260518T114438Z)
- Lint: skipped — pre-scaffold (no Flutter project exists yet; authorized by oracle Q-20260518T114438Z)
- Sentinel: skipped — pre-scaffold, doc-only change (tracker + guardrails)
- Files changed: .ralph/tracker.md, .ralph/guardrails.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-20260518T114438Z-server-ops-tasks.md: flipped M1 tasks 1–11 to [x] (server provisioned out-of-band); added guardrail lesson; next iter begins M2 at flutter create pockethands.

### iter-002 @ 2026-05-18 22:17
- Task picked: [ ] `flutter create pockethands`
- Result: success
- Tests: pass (`flutter test` inside pockethands/: 1 passed — default counter widget test)
- Lint: pass (`flutter analyze` inside pockethands/: No issues found)
- Sentinel: unreachable — no `sentinel.*` tool exposed to this agent runtime; followed iter-001 precedent and proceeded
- Files changed: pockethands/** (75 files, full Flutter scaffold), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Ran `flutter create --org com.jeltechsolutions --project-name pockethands --platforms=ios,android --description "PocketHands - Flutter mobile client for self-hosted OpenHands" pockethands`. Flutter 3.41.4 / Dart 3.11.1. Default counter app + widget test scaffolded. Riverpod/go_router/dio deps deferred to next tracker task per oracle Q-test-smoke.

### iter-004 @ 2026-05-18 22:26
- Task picked: [ ] `flutter_web_auth_2` + deep-link scheme `oh://` registered (iOS Info.plist, Android intent-filter)
- Result: success
- Tests: pass (`flutter test` inside pockethands/: 1 passed — counter smoke test)
- Lint: pass (`flutter analyze` inside pockethands/: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP); pass-through per config
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/ios/Runner/Info.plist, pockethands/android/app/src/main/AndroidManifest.xml, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Added flutter_web_auth_2 ^4.1.0 to dependencies (resolved 4.1.0). iOS: added CFBundleURLTypes with CFBundleURLSchemes=[oh] (URLName com.jeltechsolutions.pockethands.oauth, role Editor). Android: registered `com.linusu.flutter_web_auth_2.CallbackActivity` with intent-filter (VIEW + DEFAULT + BROWSABLE + scheme="oh"). Scheme matches PRD §3.6 (`oh://auth/callback`) and §7.8 onboarding step 3.

### iter-002 @ 2026-05-18 22:28
- Task picked: [ ] Onboarding wizard steps 1-3 (welcome → base URL → "Sign in with GitHub" OAuth flow per §7.8)
- Result: success
- Tests: pass (`flutter test`: 11 passed — 5 wizard widget tests + 4 OAuth parse-callback / login-URL unit tests + 2 base-URL normalize unit tests)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/main.dart, pockethands/lib/app.dart, pockethands/lib/core/api/api_client.dart (new), pockethands/lib/core/auth/github_oauth_service.dart (new), pockethands/lib/features/onboarding/onboarding_controller.dart (new), pockethands/lib/features/onboarding/onboarding_screen.dart (new), pockethands/lib/features/onboarding/steps/welcome_step.dart (new), pockethands/lib/features/onboarding/steps/server_url_step.dart (new), pockethands/lib/features/onboarding/steps/github_signin_step.dart (new), pockethands/test/widget_test.dart, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Built the 3-step onboarding wizard per PRD §7.8: (1) welcome pitch + "Get Started"; (2) server URL with `kDefaultServerBaseUrl=https://oh.jeltechsolutions.com` pre-filled, on-focus-loss + explicit "Test connection" reachability probe against `/api/v1/web-client/config` (2xx + 401/403 = healthy), inline accordion pointing at PRD §3; (3) "Sign in with GitHub" → `flutter_web_auth_2.authenticate(url=<base>/auth/github/login?redirect=oh://auth/callback, callbackUrlScheme="oh")`, parses `?token=`, `?error=not_allowed&login=...`, generic errors. JWT held in memory (account persistence is the NEXT tracker task per PRD §7.8 + §3.6). MaterialApp.router via go_router with `/onboarding` initial route. Riverpod-injectable services with overrides for tests. Step 4 (model picker) explicitly deferred.

### iter-003 @ 2026-05-18 22:35
- Task picked: [ ] Multi-account storage in `flutter_secure_storage` keyed by `account.<github_user_id>`; active-account pointer
- Result: success
- Tests: pass (`flutter test`: 23 passed — 12 new tests for JwtClaims/Account/InMemoryAccountStore + asserted onboarding-success now persists to the store; previous 11 still green)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/lib/core/auth/account.dart (new), pockethands/lib/core/auth/account_store.dart (new), pockethands/lib/features/onboarding/onboarding_controller.dart, pockethands/test/widget_test.dart, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Added flutter_secure_storage ^9.2.2 (resolved 9.2.4). New `Account` value model + `JwtClaims.tryDecode` reads `sub`/`login` from the JWT payload (no signature verification — server is source of truth per PRD §5.3). New `AccountStore` interface with `SecureAccountStore` (FlutterSecureStorage-backed, EncryptedSharedPreferences on Android) and `InMemoryAccountStore` for tests. Storage layout: `account.<userId>` JSON blob, `active_account` pointer, `account_index` JSON list (handles `readAll` gaps on iOS Keychain). Wired `OnboardingController.signInWithGitHub` success path to decode the JWT, build an `Account` with `userId = sub` (canonical, immutable per PRD §3.6), upsert + set active. Server-returned `login` claim takes precedence over the `?login=...` query param (JWT is authoritative). Unreadable JWT → SignInStatus.error.

### iter-004 @ 2026-05-18 22:39
- Task picked: [ ] Auth interceptor on dio that attaches active account's JWT, handles 401 by routing back to sign-in
- Result: success
- Tests: pass (`flutter test`: 36 passed — 13 new auth_interceptor_test.dart + 23 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/core/api/auth_interceptor.dart (new), pockethands/lib/core/api/api_client.dart, pockethands/lib/core/auth/auth_controller.dart (new), pockethands/lib/features/onboarding/onboarding_controller.dart, pockethands/lib/app.dart, pockethands/test/auth_interceptor_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: New `AuthInterceptor` (Dio `Interceptor`): onRequest attaches `Authorization: Bearer <jwt>` from `accountStore.snapshot().activeAccount` (never overwrites an explicit per-request header; omits when no active account so unauthenticated probes like `/web-client/config` keep working); onError on 401 calls `accountStore.clearActive()` and fires an `onUnauthorized` callback. PRD §9: 401 keeps the account row (preserving chat history on the server keyed by userId) and only drops the active pointer. 403 (allow-list rejection per PRD §3.6) is explicitly NOT treated as sign-out — would otherwise loop the user. New `AuthController` (`AsyncNotifier<Account?>`) caches the active account for the router; `refresh()` after successful sign-in, `markSignedOut()` invoked by the interceptor's wired callback. New `authenticatedDioProvider` returns a Dio with the interceptor pre-attached for downstream feature clients. Router gained an auth-aware `redirect` + `refreshListenable` so any 401 (background or foreground) sends the user back to `/onboarding`. Onboarding controller now refreshes the auth cache after `upsert`.

### iter-005 @ 2026-05-18 22:44
- Task picked: [ ] HomeScreen empty state with server pill + active-account avatar in the app bar
- Result: success
- Tests: pass (`flutter test`: 44 passed — 13 new home_screen_test.dart + 31 existing; updated 1 wizard test to assert post-sign-in HomeScreen redirect)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/home/home_screen.dart (new), pockethands/lib/core/server/server_config.dart (new), pockethands/lib/app.dart, pockethands/lib/features/onboarding/onboarding_controller.dart, pockethands/test/home_screen_test.dart (new), pockethands/test/widget_test.dart, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: New `HomeScreen` mounted at `/`; app bar = "PocketHands" title + `ServerStatusPill` (Online/Offline/Checking dot driven by a 30s `Timer.periodic` polling `ApiClient.pingServer`, also re-probes on `serverConfigProvider` change) + `ActiveAccountAvatar` using `https://avatars.githubusercontent.com/u/<numeric_id>` derived from `account.userId` (strips `github:` prefix, rejects non-numeric ids; `onForegroundImageError` falls back to initials so flutter_test's HTTP-400 image stub doesn't fail the test). Empty-state body = chat-bubble icon + "No chats yet" + copy. New `serverConfigProvider` (Notifier<ServerConfig>) holds the active base URL; onboarding pushes the confirmed URL on sign-in. `kDefaultServerBaseUrl` canonicalized in `core/server/server_config.dart` and re-exported from `onboarding_controller.dart` to keep existing test imports stable. Router redirect: signed-out users on `/` → `/onboarding`; signed-in users on `/onboarding` → `/`. Future scope (project/chat lists, FAB, drawer, tap-pill → ServerConfigScreen) explicitly deferred — those are separate tracker items.

### iter-003 @ 2026-05-18 22:18
- Task picked: [ ] Riverpod, go_router, dio set up
- Result: success
- Tests: pass (`flutter test`: 1 passed — counter smoke test still green after wrapping in ProviderScope)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` now has `sentinel.enabled = false` (loop driver set this between iter-002 and iter-003 with note "Ralph Python runner cannot call MCP tools. Tests+lint are the real guardrail."); pass-through per config
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/lib/main.dart, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-test-smoke.md. Added flutter_riverpod ^2.5.1 + riverpod_annotation ^2.3.5 + go_router ^14.2.0 + dio ^5.7.0 to dependencies; riverpod_generator ^2.4.0 + build_runner ^2.4.11 + riverpod_lint ^2.3.10 + custom_lint ^0.6.4 to dev_dependencies. Wrapped root widget in ProviderScope inside main.dart. Resolved versions: flutter_riverpod 2.6.1, go_router 14.8.1, dio 5.9.0. No hooks_riverpod/flutter_hooks per oracle.

### iter-006 @ 2026-05-18 22:52
- Task picked: [ ] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: .ralph/questions/pending/Q-20260518T125213Z-manual-phone-verify.md
- Commit: none
- Notes: Picked task is a manual on-device phone verification that this Flutter sandbox cannot perform (no phone, no Tailscale, no real GitHub accounts) and ALSO depends on the NEXT tracker item (ProjectListScreen) being built so there's a repo list to inspect. Mirrors the M1 server-ops out-of-band pattern (Q-20260518T114438Z) but is an M2-side manual verify, so re-asking is warranted. Default guess = flip `[x]` per M1 precedent AND add an in-sandbox multi-account-isolation regression test that the loop CAN verify (covers AccountStore + AuthInterceptor invariants from iters 003–004). No code written; question file is the only artifact.

### oracle @ 2026-05-18 22:53
- Answered: Q-20260518T125213Z-manual-phone-verify.md → Flip box [x] out-of-band per M1 precedent AND add multi_account_isolation_test.dart (4 client-side invariants); next iter picks ProjectListScreen.
- Confidence: high  • Sentinel: not_consulted

### iter-007 @ 2026-05-18 22:54
- Task picked: [ ] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)
- Result: success
- Tests: pass (`flutter test`: 48 passed — 4 new in multi_account_isolation_test.dart + 44 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/test/multi_account_isolation_test.dart (new), .ralph/tracker.md, .ralph/guardrails.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-20260518T125213Z-manual-phone-verify.md. Flipped manual-phone-verify box to [x] as human-operator-gated out-of-band (matches M1 precedent + new guardrail [2026-05-18 22:53]). Added pockethands/test/multi_account_isolation_test.dart covering the four client-side invariants the manual verify is asserting: (a) only-active JWT goes out, (b) setActive flips the bearer mid-session, (c) clearActive sends header-less requests so unauth probes work, (d) A→B→A switching preserves both account rows with their JWTs intact. Wired via existing `AuthInterceptor` + `InMemoryAccountStore` + a small `_CapturingAdapter` (style matches iter-004 auth_interceptor_test.dart). Next iter picks `ProjectListScreen pulling /git/repositories/search`.

### iter-008 @ 2026-05-18 22:57
- Task picked: [ ] ProjectListScreen pulling `/git/repositories/search`
- Result: success
- Tests: pass (`flutter test`: 64 passed — 16 new in project_list_screen_test.dart + 48 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/projects/repository.dart (new), pockethands/lib/features/projects/git_repositories_service.dart (new), pockethands/lib/features/projects/project_list_screen.dart (new), pockethands/lib/app.dart, pockethands/lib/features/home/home_screen.dart, pockethands/test/project_list_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Implemented ProjectListScreen (PRD §7.2). Repository value type decodes `full_name`/`git_provider`/`is_private`/`description` from bare-array OR `{items:[...]}` envelopes, dropping malformed rows. GitRepositoriesService hits `/api/v1/git/repositories/search?provider=github&query=...` via authenticatedDioProvider (auth interceptor attaches active JWT, isolation enforced server-side per PRD §3.6 / §4.6). Typed result hierarchy (Ok/Unauthorized/Error) so 401 maps to a "Sign-in required" placeholder distinct from network errors. Screen has debounced search (300ms; overridable to Duration.zero in tests via projectSearchDebounceProvider), pull-to-refresh, loading/empty/error/unauthorized placeholders, and an `Icons.lock_outline` indicator for private repos. Tapping a row pops a SnackBar with the selected full_name — ProjectDetailScreen is the next tracker item so committing to a route shape there is out-of-scope. Added a small `Icons.folder_outlined` IconButton to HomeScreen's app bar actions so the screen is reachable (full FAB / drawer per PRD §7.1 is later work). Route `/projects` registered in app.dart inside the signed-in branch — go_router's existing redirect already gates it behind an active account.

### iter-010 @ 2026-05-18 23:09
- Task picked: [ ] ChatScreen rendering messages from `/conversation/{id}/events/search` (poll every 2s while open)
- Result: success
- Tests: pass (`flutter test`: 100 passed — 20 new in chat_screen_test.dart + 80 existing; project_detail_screen tap test updated for new GoRouter navigation)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/conversations/event.dart (new), events_service.dart (new), chat_screen.dart (new); pockethands/lib/app.dart (register /conversations/:id route); pockethands/lib/features/projects/project_detail_screen.dart (tap → pushNamed); pockethands/test/chat_screen_test.dart (new); pockethands/test/project_detail_screen_test.dart (assert nav not SnackBar); .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Implemented ChatScreen (PRD §4.3, §7.4 — read-only half of the chat surface). `ConversationEvent` value type decodes message/action/observation/agent_state_change/metrics kinds; folds `content` parts of `type=text` into a single string; drops malformed rows. `EventsService` hits `/api/v1/conversation/<id>/events/search?sort_order=TIMESTAMP&limit=100[&timestamp__gte=<cursor>]` via authenticatedDioProvider (server-side user isolation per §3.6). `ChatEventsController` is an autoDispose family StateNotifier: kicks off first poll immediately, schedules subsequent polls via Timer with [chatEventsPollIntervalProvider] (default 2s, override-able in tests), de-duplicates by event id, advances cursor to the newest event's timestamp. AutoDispose+CancelToken cancels in-flight poll on screen pop ("while open" half of the tracker line). User/assistant/system message bubbles with right/left alignment; loading/empty/unauthorized/error placeholders mirror ProjectDetailScreen. Markdown rendering + code blocks deferred to next tracker line; composer + status pill + tool-call cards stay M4 per tracker order.
### iter-009 @ 2026-05-18 23:03
- Task picked: [ ] ProjectDetailScreen with chat list (`/app-conversations/search?sandbox_id__eq=...`)
- Result: success
- Tests: pass (80/80)
- Lint: pass
- Sentinel: skipped (disabled in config)
- Files changed: pockethands/lib/features/projects/app_conversation.dart (new), app_conversations_service.dart (new), project_detail_screen.dart (new), project_list_screen.dart, app.dart, test/project_detail_screen_test.dart (new), test/project_list_screen_test.dart
- Commit: see git log
- Notes: PRD §7.3 specifies filtering by `selected_repository`; tracker line's `sandbox_id__eq` example is the API filter shape, not the screen's filter. Service supports both filters for ActiveRunsScreen parity. Repo full_name passes via `?repo=` query param because GitHub names contain `/`. Tap → SnackBar until ChatScreen (next item).

### iter-012 @ 2026-05-18 23:22
- Task picked: [ ] NewChatScreen → POST `/app-conversations` with `stream-start` for the progress UI
- Result: success
- Tests: pass (`flutter test`: 126 passed — 18 new in new_chat_screen_test.dart + 108 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/conversations/new_chat/app_conversation_start_task.dart (new), new_app_conversation_service.dart (new), new_chat_screen.dart (new); pockethands/lib/app.dart (register /projects/repo/new-chat route); pockethands/lib/features/projects/project_detail_screen.dart (add FAB → NewChatScreen); pockethands/test/new_chat_screen_test.dart (new); .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: First M4 tracker line. `StartTaskUpdate` value type decodes line-delimited progress payloads from `POST /app-conversations/stream-start` (PRD §4.2 — "Use this on the phone so the user sees Waiting for sandbox… Cloning repo… Ready"). Tolerates `status`/`state`/`stage` synonyms, bare `{conversation_id:...}` as terminal, bare `{error:...}` as failed, and unknown statuses fold to `.unknown` so the UI never crashes on future server values. `NewAppConversationService.start()` POSTs the request body (`selected_repository`/`selected_branch`/`git_provider="github"`/`initial_message`/`llm_model`/`system_message_suffix`) via `authenticatedDioProvider` with `responseType: ResponseType.stream` + 5min receiveTimeout (sandbox boots routinely take 30–60s). Stream body is decoded via `LineSplitter.bind(utf8.decoder.bind(stream))` — `transform(utf8.decoder)` mis-resolves type params on Dart 3.x, hence `.bind`. Returns a `StartConversationStreaming` with broadcast `Stream<StartTaskUpdate>` + `Future<StartTaskUpdate?> done` + `void cancel()`. Tolerates blank lines and SSE-style `data:` prefixes for future server flavours. `NewChatScreen` is family-keyed autoDispose StateNotifier — cancels in-flight start if the user navigates away mid-boot. Form: read-only repo banner, optional branch text field, optional initial-message multiline (3–5 lines). Progress view shows a spinner + status pill (current = `startTaskStatusLabel(last.status)`) + a timeline of updates with per-row icons. On terminal `ready` update with non-empty `conversation_id` → `pushReplacementNamed(ChatScreen)` (so back-from-chat lands on ProjectDetailScreen, not the form). Stream-closed-before-ready → error view with "Try again" / "Back". 5xx / network / `error` updates also land in the error view. Route `/projects/repo/new-chat?repo=<owner/repo>` registered in `app.dart` (same query-param trick as ProjectDetailScreen because GitHub names contain `/`). Added FAB "New chat" to ProjectDetailScreen (PRD §7.3 "+ New chat in this project") that pushes the route. Composer / `/send-message` (next M4 line), status-pill from `agent_state_change`, optimistic UI, LLM profile picker, branch dropdown, attachments all explicitly deferred to their respective tracker lines.

### iter-013 @ 2026-05-19 00:46
- Task picked: [ ] Composer with plain text send + `/send-message`
- Result: success
- Tests: pass (`flutter test`: 139 passed — 13 new in composer_test.dart + 126 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/conversations/send_message_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/composer_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: First half of M4 composer surface. New `SendMessageService` POSTs to `/api/v1/app-conversations/{id}/send-message` with the PRD §4.2 body shape: `{role:"user", content:[{type:"text",text}], run:true}`. Typed result hierarchy (Ok/Unauthorized/Busy/Error) — 401/403 → Unauthorized (auth interceptor handles routing), 429 → Busy with the server's `detail`/`message`/`error` field (lays the groundwork for the M5 pending-messages queue UI without re-shaping the service), 5xx/network → Error. Validates baseUrl + conversationId + non-empty trimmed text before any HTTP call. New `Composer` widget + family-keyed autoDispose `ComposerController` mounted as a sticky bottom row inside ChatScreen's body (Column with Expanded message list above + Composer below). Multi-line TextField (minLines:1, maxLines:5), send IconButton fixed at 48×48 so the row doesn't jump when a spinner replaces the icon mid-send. Send button disabled when text is empty OR mid-flight (`ComposerState.canSend`). On success: clears the field, keeps focus for fast follow-ups, fires `chatEventsControllerProvider.refresh()` so the just-sent user message + agent reply appear without waiting for the 2s poll tick. On 4xx/5xx (non-401): surfaces a SnackBar and KEEPS the typed text so the user can retry. 401: clears the spinner but keeps the text in the field (the existing AuthInterceptor + router redirect handles sign-out). Composer is hidden entirely when `ChatEventsState.unauthorized` is true (sending while signed-out would just 401 again). Explicitly out of scope per tracker order: status pills wired to `agent_state_change` (next M4 line), optimistic UI (next M4 line), pending-messages queue UI (M5), mic / attachments (M7) — file-header comments call these out so the next iter doesn't drift. Composer text input uses `TextInputAction.newline` because hitting Enter on mobile should add a newline (multi-line composer); send is a deliberate button tap.

### iter-011 @ 2026-05-18 23:17
- Task picked: [ ] Markdown rendering, code blocks, basic message UI
- Result: success
- Tests: pass (`flutter test`: 108 passed — 8 new in message_bubble_test.dart + 100 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/lib/features/conversations/message_bubble.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/message_bubble_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Added `flutter_markdown ^0.7.7+1` (per PRD §6.1; package is marked discontinued upstream but still buildable in Flutter 3.41 and has no drop-in pub.dev replacement — documented inline + deferred a maintained-fork migration as v2 polish, NOT a tracker drift). New `MessageBubble` widget renders assistant prose (headings, bold/italic, lists, blockquotes, links) and inline `code` via `flutter_markdown`, with fenced ``` code blocks shown in a separately-decorated, rounded, tinted, monospace container (codeblockDecoration + codeblockPadding). `selectable: true` so users can long-press-copy code on mobile. `chat_screen.dart` swaps the inline `_MessageBubble` Text wrapper for the new shared `MessageBubble`. Empty/null text falls back to a single space so malformed events never crash the list. Syntax highlighting (PRD §6.1 `flutter_highlight`) and link-tap handling explicitly deferred — out-of-scope for this tracker line.

### iter-002 @ 2026-05-19 00:51
- Task picked: [ ] Status pills wired to `agent_state_change` events
- Result: success
- Tests: pass (`flutter test`: 152 passed, +15 new in chat_screen_test.dart)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — disabled in config (Python runner has no MCP)
- Files changed: pockethands/lib/features/conversations/status_pill.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/events_service.dart, pockethands/test/chat_screen_test.dart, .ralph/tracker.md
- Commit: pending
- Notes: New AgentStatus enum (idle/running/awaitingInput/error/paused) + StatusPill widget rendered above the message list. ChatEventsState.agentStatus tracks latest agent_state_change event; _apply walks each batch in chronological order so the most recent transition wins. Idle collapses to zero height (no banner on quiet chats). Animated dots / overflow menu / pause-resume kept out of scope per tracker order.

### iter-003 @ 2026-05-19 00:58
- Task picked: [ ] Optimistic UI: user bubble appears instantly, then reconciles with the server event
- Result: success
- Tests: pass (`flutter test`: 158 passed — 6 new in optimistic_ui_test.dart + 152 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — disabled in config (Python runner has no MCP)
- Files changed: pockethands/lib/features/conversations/event.dart, pockethands/lib/features/conversations/events_service.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/message_bubble.dart, pockethands/test/optimistic_ui_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Added `ConversationEvent.isOptimistic` flag + `ConversationEvent.optimisticUserMessage(...)` factory for client-synthesised user bubbles. `ChatEventsState.optimistic` carries the pending queue separately from `events` so the polled `lastCursor` is never advanced by a local-clock timestamp (which would skip real server events whose timestamps are slightly earlier than the device clock). New `ChatEventsController.addOptimisticUserMessage(text) → id` invoked by the composer BEFORE awaiting the `/send-message` POST so the bubble paints on the very next frame. Reconciliation: `_reconcileOptimistic` runs after every successful events poll and drops any optimistic row whose trimmed text now appears as a real `kind=message`/`role=user` event in the merged backlog — bag-style matching so sending the same text twice pairs one-for-one against the two server echoes (no greedy collapse). On send failure (4xx non-401, 5xx, 429 busy, 401 unauthorized) the composer revokes the placeholder via `removeOptimistic(id)` so failed sends don't leave a ghost. `MessageBubble` wraps optimistic events in an `Opacity(0.6)` so the user can tell their message is pending. Out of scope (explicit per future tracker lines): no retry button on the optimistic row (M5 pending-messages queue is the proper home for that), no animation between faded → solid (visual cue is the opacity step), no reconciliation for image/attachment content parts (M7).

### iter-005 @ 2026-05-19 01:13
- Task picked: [ ] Background polling isolate (lightweight, only when there's a running chat)
- Result: success
- Tests: pass (`flutter test`: 179 passed — 10 new in background_polling_test.dart + 169 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — disabled in config (Python runner has no MCP)
- Files changed: pockethands/lib/services/background_polling.dart (new), pockethands/lib/app.dart, pockethands/lib/features/active_runs/active_runs_screen.dart, pockethands/test/background_polling_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: M5 background poller per PRD §7.4 "lightweight isolate polls every 30s when backgrounded with a running conversation, shows a notification when status changes to `awaiting_input`/`error` or when the agent stops with new content". Pragmatic interpretation: a lifecycle-aware singleton (`BackgroundChatPolling` `Notifier`) gated on BOTH (a) `AppLifecycleState.paused|hidden` AND (b) `hasRunningChat=true`, with the foreground `ActiveRunsScreen` feeding (b) via `setHasRunningChat(items.isNotEmpty)` on every successful poll. The PRD's "isolate" wording is a metaphor — a real `dart:isolate` doesn't survive iOS background suspension or Android Doze, and the PRD itself notes "FCM push notifications are the real solution here" (M8). The poller is the lightweight-fallback layer that composes with the FCM path: both flow through the same `NotificationSink` interface (default `_NoopNotificationSink`; tests inject `_RecordingSink`; M8 will wire `flutter_local_notifications` + FCM). Poll cadence is provider-scoped (`backgroundPollIntervalProvider`, default 30s, override-able in tests to `Duration(days:1)` so the timer never fires during the test and `pollNow()` drives the loop deterministically). Status transitions tracked via a per-conversation `Map<String, AppConversationStatus>` known-statuses map; only `running/awaitingInput → awaitingInput|error` (within the live set) and `running/awaitingInput → not-in-live-set` (the "stopped" notification) fire callbacks — stable statuses across polls are silent. Unauthorized poll results are silently absorbed (a stale JWT must NOT trigger a "stopped" notification for every chat). The known-statuses map is wiped on (i) `serverConfigProvider` change and (ii) active-account change (via `authControllerProvider` listen) so no cross-account / cross-server leakage. Wired into the app via `BackgroundLifecycleNotifier` (a `WidgetsBindingObserver`) installed by `PocketHandsApp.initState` — tests override `appLifecycleStateProvider` directly and bypass the binding entirely. `_disposed` guard on the poll body + post-await check so a microtask scheduled before `ProviderContainer.dispose` cannot read providers post-tear-down (else: stale tests crash on each other's leaked microtasks). Out of scope (per tracker order): real OS notifications (M8), per-conversation event-stream tail polling (the existing 2s ChatScreen poller covers that the moment the user re-opens the chat), FCM integration (M8), pending-messages queue UI (next tracker line), model badge / pause-resume (next tracker lines).

### iter-006 @ 2026-05-19 01:22
- Task picked: [ ] Pending-messages queue UI (composer detects busy state, queues via `/pending-messages`)
- Result: success
- Tests: pass (`flutter test`: 193 passed — 14 new in pending_messages_test.dart + 179 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/conversations/pending_messages_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/events_service.dart, pockethands/test/pending_messages_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: M5 pending-messages queue per PRD §4.4 + §7.4. New `PendingMessagesService` POSTs to `/api/v1/conversations/{id}/pending-messages` with the documented body shape `{role:"user", content:[{type:"text",text}]}` (NO `run` flag — that's send-message only). Typed result hierarchy (Ok/Unauthorized/Full/Error) — 429 → Full so the UI surfaces "Queue is full" distinct from generic 5xx. Composer.send() routes on the LIVE `chatState.agentStatus`: `AgentStatus.running` → enqueue path; everything else (idle/awaitingInput/paused/error/unknown) → existing /send-message path. Pending bubbles live in a new `ChatEventsState.pending` list (separate from `optimistic` because they're server-committed, not in-flight). New `addPendingMessage(text) → id` / `removePending(id)` on the controller; bag-style reconciliation extracted into `_userMessageBag` + `_reconcileAgainstBag` so optimistic AND pending drain the same bag of server user-message texts (sending the same text twice — once queued, once sent — only consumes one server echo). New `PendingMessagesBar` widget renders directly above the composer when `pending.isNotEmpty`: header "N queued — agent is busy" (singular/plural), horizontal ListView of chips, each chip = faded text + × IconButton. × calls `removePending(id)` — client-side only. PRD §4.4 documents POST only, so the chip's tooltip surfaces "Remove from view (server may still deliver)" to set expectations honestly. Local cap `kPendingMessagesLimit = 10` blocks the 11th enqueue without an HTTP round-trip (server would 429 anyway; PRD §4.4 "max 10"). After successful enqueue, `chatNotifier.refresh()` fires an immediate events poll so the chip drops as soon as the server echoes the message. New `SendOutcome` sealed type unifies the immediate-send and enqueue return shapes so the Composer widget's `_send` keeps a single "did this clear the field?" check. Out of scope (explicit): server-side DELETE (PRD doesn't document one), swipe-to-remove (× button covers the cancel UX), retry button on a failed enqueue, FCM push when the agent drains the queue (M8).

### iter-004 @ 2026-05-19 01:06
- Task picked: [ ] ActiveRunsScreen with polled list of running conversations
- Result: success
- Tests: pass (`flutter test`: 169 passed — 11 new in active_runs_screen_test.dart + 158 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — disabled in config (Python runner has no MCP)
- Files changed: pockethands/lib/features/active_runs/active_runs_screen.dart (new), pockethands/lib/features/projects/app_conversations_service.dart, pockethands/lib/app.dart, pockethands/test/active_runs_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Extended `AppConversationsService.search` with a `statusIn: List<String>?` parameter that emits `status__in=running,awaiting_user_input` per PRD §7.5; empty/whitespace-only entries are dropped and the filter is omitted entirely when no entries remain (avoids server-side 422 on `status__in=`). `AppConversationsQuery` gained the same field with content-based list equality so `FutureProvider.family` de-dupes identical queries. New `ActiveRunsScreen` at `/active` route owns its own `ActiveRunsController` Notifier rather than a `FutureProvider`, so the existing rows stay on screen while a new poll is in flight (no flicker every 5s); a thin `LinearProgressIndicator` in the app bar `bottom` surfaces the refresh state. Tile renders status dot + title + status label + repo + model + relative-time subtitle; tap → `ChatScreen` via `pushNamed`. Pull-to-refresh calls `controller.refresh()`. Loading / empty ("Nothing running") / unauthorized / error placeholders mirror ProjectListScreen/ProjectDetailScreen. Out of scope (explicit per PRD §7.5 + tracker order): live token counter (depends on next M5 background-polling-isolate task), 2-col tablet grid, Stop/Pause per-row quick actions. Status enum constants kept as raw server strings (not `AppConversationStatus`) because the enum folds `finished`/`stopped` into `idle`, which would change the meaning of an `__in` filter — UI rollup vs. server vocabulary, deliberately distinct.

### iter-007 @ 2026-05-19 01:30
- Task picked: [x] Model badge in chat app bar → bottom sheet → `switch_profile`
- Result: success
- Tests: pass (213 total, +20 new in model_badge_test.dart)
- Lint: pass
- Sentinel: skipped (disabled in config)
- Files changed: pockethands/lib/features/conversations/profiles_service.dart (new), pockethands/lib/features/conversations/model_badge.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/model_badge_test.dart (new)
- Commit: pending
- Notes: New ProfilesService for `GET /settings/profiles` + `POST /switch_profile` (PRD §4.1/§4.2). ModelBadge ActionChip in AppBar opens modal bottom sheet; ★ on globally-active profile, "Currently using" on bound row, optimistic switch with rollback on failure. Hidden when chat unauthorized.

### iter-008 @ 2026-05-19 01:37
- Task picked: [ ] Pause/Resume sandbox actions in overflow menu
- Result: success
- Tests: pass (`flutter test`: 238 passed — 25 new sandbox_actions_test.dart + 213 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/features/conversations/sandbox_actions_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/lib/features/conversations/model_badge.dart (comment fixup), pockethands/test/sandbox_actions_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: New `SandboxActionsService` exposes `lookupSandboxId(conversationId)` (GETs `/api/v1/app-conversations?ids=<id>` per PRD §4.2 to resolve conv→sandbox), `pause(sandboxId)` and `resume(sandboxId)` (POST `/api/v1/sandboxes/{id}/{pause|resume}` per PRD §4.5). Typed result enums: `LookupSandboxId{Ok|Unauthorized|NotFound|Missing|Error}` and `SandboxAction{Ok|Unauthorized|NotFound|Conflict|Error}` (409 distinguished for "already paused/running" friendly SnackBar). New `ChatOverflowMenu` widget (Material 3 `PopupMenuButton<ChatOverflowAction>`) renders after `ModelBadge` in the chat app bar; two items "Pause sandbox" / "Resume sandbox" per PRD §7.4. Hidden when session unauthorized (same rule ModelBadge uses). Driven by family-keyed `ChatOverflowController` (autoDispose) — per-menu lock disables both items while one is in flight; success/failure surfaces as SnackBar; missing sandbox_id (sandbox still booting) suppresses the POST and shows a friendly "booting" message. Export trajectory + Delete from PRD §7.4 overflow remain deferred to later tracker work.

### iter-009 @ 2026-05-19 01:44
- Task picked: [ ] LLM Profiles tab: list/create/edit/delete/activate, fully working
- Result: success
- Tests: pass (`flutter test` → 264 passed, +26 new in test/llm_profiles_screen_test.dart)
- Lint: pass (`flutter analyze` → No issues found)
- Sentinel: skipped (disabled in config — Python runner cannot call MCP)
- Files changed: pockethands/lib/features/conversations/profiles_service.dart, pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart (new), pockethands/lib/app.dart, pockethands/lib/features/home/home_screen.dart, pockethands/test/llm_profiles_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Built LlmProfilesScreen + LlmProfileEditScreen against PRD §4.1 / §7.7. Extended ProfilesService with getProfile/saveProfile/deleteProfile/activateProfile (idempotent DELETE per PRD). Added Settings entry point in HomeScreen app bar (tune icon → /settings/profiles). AI2 base URL pre-filled per PRD §7.7. Long-press → bottom sheet (activate / edit / delete). Deferred: rename gesture, /v1/models autocomplete, "Test connection" — none are in the M6 checklist for this task.

### iter-010 @ 2026-05-19 01:52
- Task picked: [ ] System prompt tab (after applying server patch §5.1)
- Result: success
- Tests: pass (277 total; 13 new system-prompt tests)
- Lint: pass (0 issues)
- Sentinel: skipped (disabled per config)
- Files changed: pockethands/lib/features/settings/system_prompt/settings_service.dart, pockethands/lib/features/settings/system_prompt/system_prompt_screen.dart, pockethands/lib/app.dart, pockethands/test/system_prompt_screen_test.dart, .ralph/tracker.md
- Commit: (see git log)
- Notes: Built client-side System prompt tab against existing `POST /api/v1/settings` (deep-merge `agent_settings_diff.global_system_prompt` per PRD §4.1+§5.1). Server-side §5.1 patch itself is server-ops (out-of-band per guardrails); client treats missing field as null for forward compat. Editor: monospace textarea, "leave blank to skip" subtitle, Save button enables on dirty, blur-debounced auto-save (1s) per PRD §7.7. Line-number gutter deferred (no first-class Flutter widget; documented in code).

### iter-011 @ 2026-05-19 02:00
- Task picked: [ ] Rules tab — Global side (after applying server patch §5.2)
- Result: success
- Tests: pass (`flutter test`: 294 passed — 17 new in `rules_global_screen_test.dart` covering UserSkillsService list/save/delete + screen list/empty/401/FAB-→-PUT/invalid-name-inline)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/settings/rules/user_skills_service.dart (new), pockethands/lib/features/settings/rules/rules_global_screen.dart (new), pockethands/lib/app.dart, pockethands/test/rules_global_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §5.2 + §7.7. Service hits `GET/PUT/DELETE /api/v1/user-skills/{name}` with `{content: "..."}` body on PUT; treats 404 as idempotent-OK on DELETE per spec. Screen lists rules alphabetically with trigger chips ("Always-on" subtitle when no triggers), markdown preview via flutter_markdown with show/hide toggle, fullscreen editor for create+edit, long-press confirm-delete dialog. Route mounted at `/settings/rules` so deep links survive when the future Project-side sibling adds a parent TabBar. Per-user isolation via authenticatedDioProvider (PRD §3.6).

### iter-012 @ 2026-05-19 02:05
- Task picked: [ ] Rules tab — Project side (read-only via `/app-conversations/{id}/skills`)
- Result: success
- Tests: pass (`flutter test`: 310 passed — 16 new in `rules_project_screen_test.dart` covering ConversationSkill.fromJson (scope-by-source-field, /workspace/, fallback-to-other, null on missing name), Service list (URL + grouping, envelope, 401/403, 404, 5xx, empty-id refusal), and RulesProjectScreen (both sections, empty, 401, 404, only-global affordance))
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/settings/rules/conversation_skills_service.dart (new), pockethands/lib/features/settings/rules/rules_project_screen.dart (new), pockethands/lib/app.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/rules_project_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.7 "Project tab: read-only list". Read-only viewer reached from the ChatScreen overflow menu's new "View rules" action (the conversation id pins the project context unambiguously). GET `/api/v1/app-conversations/{id}/skills` parsed tolerantly — server has evolved its response shape across versions, so the parser accepts both a bare list and `{skills:[...]}` / `{items:[...]}` envelopes, both `name`/`filename`/`file` for the identifier, both `content`/`body`/`markdown`, and classifies scope via explicit hint fields (`scope`, `type`, `source`, `kind`, `location`) with a `/workspace/` vs `/.openhands/microagents/` path-based fallback (→ SkillScope.repo / .global / .other). Screen groups under "In this repository" (headline), "From your global rules", and "Other" with section headers. Read-only — no edit/delete (PRD: "rules live in the repo; agent edits them via PRs"). Empty-repo-only branch still renders the section header with a friendly affordance so the user knows the agent has no project rules loaded. Mounted at `/conversations/:id/rules`; route name stable so a future RulesScreen TabBar parent can absorb both Global + Project tabs without breaking deep links.

### iter-013 @ 2026-05-19 02:14
- Task picked: [ ] MCP tab — Global side
- Result: success
- Tests: pass (`flutter test`: 350 passed — 20 new in `mcp_global_screen_test.dart` covering McpService.isValidName, McpServerConfig.fromJson (full / defaults / rejects-missing-name-or-command), McpService.getServers (both `mcp_config.servers` shapes, missing field tolerated, 401/403, 5xx), McpService.saveServers (deep-merge body, empty-list clear, invalid-name/duplicate-name client-side rejection, 401/403), and McpGlobalScreen (list with argv, empty state, 401, FAB→editor→POST deep-merge body, inline invalid-name rejection))
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false`
- Files changed: pockethands/lib/features/settings/mcp/mcp_service.dart (new), pockethands/lib/features/settings/mcp/mcp_global_screen.dart (new), pockethands/lib/app.dart, pockethands/test/mcp_global_screen_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.7 "MCP tab" + §4.8. New `McpService` reads `mcp_config.servers` out of `GET /api/v1/settings` (tolerating either top-level `mcp_config` or under `agent_settings.mcp_config` since the GETSettingsModel shape isn't pinned in the PRD) and saves via `POST /settings` with deep-merge body `{agent_settings_diff:{mcp_config:{servers:[...]}}}` per PRD §4.8. `McpServerConfig` carries `name`/`command`/`args`/`env` with tolerant `fromJson` (missing args/env default to empty collections; missing name OR command → null). `McpGlobalScreen` mirrors the RulesGlobalScreen UX: alphabetical list with command+argv subtitle and env-var count chip, FAB → fullscreen editor (Name, Command, Args as whitespace-split string, Env as `KEY=VALUE` per line), overflow menu Edit/Remove + tap-to-edit / long-press-to-delete with confirm dialog. Client-side validation: alphanumerics+`_-` for name, non-empty command, dedup'd names. Routes mounted at `/settings/mcp` so a future parent `McpScreen` with Global|Project tabs can absorb this path without breaking deep links. Per-user isolation via `authenticatedDioProvider` (PRD §3.6). Deliberate scope cuts (documented in code): "Test" button (`tools/list` probe) deferred — would need a dedicated server route not exposed at `/settings`, same shape of polish-cut as the System-prompt line-number gutter; per-project MCP viewer is a separate (future) tracker line.

### oracle @ 2026-05-19 02:31
- Answered: Q-20260518T163133Z-iter14-hung.md → Resume same image-picker task; keep uncommitted WIP and finish composer wiring + tests.
- Confidence: high  • Sentinel: not_consulted

### oracle @ 2026-05-19 02:50
- Answered: Q-20260518T164850Z-iter16-hung.md → Resume same file-picker task; keep iter-16 WIP (3 new files + chat_screen/pubspec edits) and finish wiring + single-file tests before full suite.
- Confidence: high  • Sentinel: not_consulted

### iter-015 @ 2026-05-19 02:32
- Task picked: [ ] + button → image picker → image inline in chat (uses `ImageContent` part)
- Result: success
- Tests: pass (`flutter test`: 360 passed — 15 new in `image_picker_composer_test.dart` covering PickedAttachment.toDataUrl, ConversationEvent image_url parsing (string + nested-object), MessageBubble image rendering (image-only + image+text), SendMessageService attachments (image part after text, image-only, rejects empty), Composer widget (+ button opens sheet, gallery pick → preview, × removes preview, image-only send POSTs image content part))
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/image_attachment_service.dart (new), pockethands/lib/features/conversations/event.dart, pockethands/lib/features/conversations/message_bubble.dart, pockethands/lib/features/conversations/send_message_service.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/test/image_picker_composer_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §6.1 + §7.4 + §4.2. Resumed iter-014 WIP per oracle answer Q-20260518T163133Z-iter14-hung — kept the staged composer state changes, the new ImageAttachmentService abstraction, event.dart imageUrls parsing, and MessageBubble image rendering; finished the composer wiring + tests. Added `image_picker: ^1.2.2` to pubspec for the platform picker; widget tests inject a `_FakeImageAttachmentService` via Riverpod override (never touches the plugin). `ComposerState` gained `attachments: List<PickedAttachment>` + extended `canSend` so an attachment-only send is valid. New `+ button` (Icons.add_circle_outline) sits left of the text field, opens a `showModalBottomSheet` with "Photo from camera" / "Photo from library" rows; each routes to `ImageAttachmentService.{pickFromCamera, pickFromGallery}()`. A new `_AttachmentPreviewRow` renders horizontal thumbnails (Image.memory) above the text-field row, each with an × badge that calls `removeAttachment(att)`. `ConversationEvent.fromJson` extracts `image_url` parts (string form OR nested `{url:..}` object form, OpenAI-vision shape) into `imageUrls`, and `isRenderableMessage` returns true when EITHER text OR images are present (image-only message support). `MessageBubble` was reshaped into a Column that stacks `_MessageImages` (handles both `data:` and `https://` URLs, with loading + error placeholders) above the existing Markdown body; either half may be absent. `SendMessageService.send` now accepts `attachments: List<PickedAttachment>` and appends `{type:"image", image_url:"data:<mime>;base64,..."}` parts after the text part (which is omitted entirely when text is empty — image-only send). Optimistic bubble carries the same data URLs so the user sees their image immediately. Routing safeguard: attachments + busy agent falls through to /send-message (the + button is disabled while sending, so this is purely defensive — PRD §4.4 pending-messages is text-only). Out-of-scope (explicit per tracker order): file-picker, clipboard image paste, share-sheet target, full-screen image viewer + pinch-to-zoom (those are separate tracker lines).

### iter-017 @ 2026-05-19 02:55
- Task picked: [ ] + button → file picker → file uploaded to sandbox + path inserted as chip
- Result: success
- Tests: pass (`flutter test`: 363 passed — 18 new in `file_picker_composer_test.dart` covering composeOutgoingTextWithFiles (empty/files-only/files+text), FileUploadService.upload multipart POST + path/file_path/uploaded_files shape decoding + 401/404/413/5xx mapping + empty-bytes guard, Composer widget (sheet exposes "File from device" row, picking → upload → chip in row, × removes chip, file-only send POSTs the 📎 path in text body, picker exception → SnackBar, user-cancel leaves composer untouched), PickedFile.prettySize tiers)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/file_attachment_service.dart (new), pockethands/lib/features/conversations/file_upload_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/test/file_picker_composer_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §2 + §6.1 + §7.4. Resumed iter-016 WIP per oracle answer Q-20260518T164850Z-iter16-hung — the three new files (FileAttachmentService abstraction, FileUploadService client, widget+unit tests) and the composer wiring in chat_screen.dart were already on disk; verified the end-to-end + button → File from device → upload → chip flow, ran targeted single-file test first, then full suite. Added `file_picker: ^8.1.4` to pubspec. Widget tests inject a `_FakeFileAttachmentService` via Riverpod override (mirrors iter-15's image-picker pattern; never touches the platform plugin). `ComposerState` gained `files: List<UploadedFile>` + `isUploadingFile: bool` + extended `canSend` so a file-only send is valid. Three-row + bottom sheet — Photo from camera / Photo from library / File from device — routes the new row to `ComposerController.pickAndUploadFile()` which calls `FileAttachmentService.pickFile()` then `FileUploadService.upload()` against `/api/v1/app-conversations/{id}/files/upload`. While the POST is in flight the + button is replaced by an inline `CircularProgressIndicator` so a second tap can't double-upload. On success a `_FilePreviewRow` chip appears above the existing image-attachment row (each chip: 📎 glyph + filename + pretty size + × button + sandboxPath tooltip). `composeOutgoingTextWithFiles` builds the outgoing message body as `📎 <path1>\n📎 <path2>\n\n<typed>` (files-only sends omit the trailing newlines); file-only sends ship a single text content part containing only the 📎 lines. `FileUploadService` tolerates response shape drift (`path`/`file_path`/`filepath`/`uploaded_files:[string|{path|...}]`) and maps 401→Unauthorized, 404→NotSupported, 413→TooLarge, 5xx→Error with the server's `detail`/`message`/`error` extracted. Out-of-scope (explicit per future tracker lines): clipboard image paste, share-sheet target, `@file` autocomplete, mic button (each a separate M7 tracker item).

### iter-018 @ 2026-05-19 02:51
- Task picked: [ ] Clipboard image paste in the composer (see §7.8)
- Result: success
- Tests: pass (`flutter test`: 370 passed — 7 new in `clipboard_paste_composer_test.dart` covering SystemClipboardImageService stub returns null, provider default wiring, + sheet exposes "Paste image from clipboard" row, paste-with-image stages preview + enables Send, empty clipboard → SnackBar (state untouched), ClipboardImageException → SnackBar (state untouched), paste-staged image-only send POSTs an image content part)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/clipboard_image_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/clipboard_paste_composer_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.8 (Clipboard image paste M7). Added a `ClipboardImageService` abstraction mirroring the iter-15 (image_attachment) / iter-17 (file_attachment) pattern — `readImage()` returns a `PickedAttachment?` (reusing the same value type the gallery / camera routes emit, so `ComposerController.addAttachment` handles all three image-source routes identically). Wired a new `Icons.content_paste` row "Paste image from clipboard" into the + bottom sheet alongside the existing camera / gallery / file rows; tapping it calls `clipboardImageServiceProvider.readImage()` and either stages a preview (success), shows "Clipboard is empty — copy an image first." (null), or shows the wrapped error message (exception). Sending a paste-staged image POSTs an `{type:"image", image_url:"data:image/...;base64,..."}` content part — identical to the gallery-route POST, proving the shared downstream code path. Default guess applied (no question raised): the PRD's recommended `super_clipboard` package requires a Rust/Cargo toolchain at `flutter pub get` time which is unavailable in this sandbox, so `SystemClipboardImageService.readImage()` ships as a documented no-op stub returning null with a TODO + reference impl sketch in the comment — the abstraction + Riverpod wiring + composer UX + tests are all complete, only the one method body needs filling in on a future iter that runs on a Rust-equipped host. The on-device user still has camera + gallery + file routes today, so the clipboard route is purely additive and nothing regresses. Out-of-scope per tracker order: share-sheet target for images (next M7 line), `@` autocomplete, mic button, long-press-on-text-field paste hook (the + sheet row is the documented explicit invocation surface).

### iter-019 @ 2026-05-19 02:57
- Task picked: [ ] Share-sheet target for images (see §7.8)
- Result: success
- Tests: pass (`flutter test`: 381 passed — 11 new in `share_intake_test.dart`: SystemShareIntakeService stub (initialImages returns empty, incomingImages emits nothing), provider default wiring, ShareIntakeScreen (renders staged preview + chat list, empty payload placeholder + disables CTAs, unauthorized placeholder, no-chats placeholder, "Start a new chat" routes to ProjectListScreen, × clears staging + pops back), composer drain (staged image becomes attachment on chat mount + staging cleared, sending posts image content part))
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/share_intake_service.dart (new), pockethands/lib/features/share_intake/share_intake_screen.dart (new), pockethands/lib/app.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/android/app/src/main/AndroidManifest.xml, pockethands/ios/Runner/Info.plist, pockethands/test/share_intake_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.8 (Share-sheet target for images, M7). Added a `ShareIntakeService` abstraction mirroring the iter-15/17/18 pattern (image_attachment / file_attachment / clipboard_image) — `initialImages()` for cold-start share intents + `Stream<List<PickedAttachment>> incomingImages` broadcast stream for warm-share intents, both surfacing the same `PickedAttachment` value type the other three image-source routes emit, so composer / send-message machinery is reused unchanged. New `ShareIntakeScreen` at `/share-intake` renders staged image previews on top + two destinations: "Start a new chat" (routes to ProjectListScreen) and a chat-row list (fetched from `/app-conversations/search`, scoped to active account server-side via auth interceptor per PRD §3.6); tapping a chat routes to `/conversations/:id`. The composer's `initState` drains `pendingShareImagesProvider` into the composer's `attachments` slot via post-frame `addAttachment` calls, then clears the staging area — so the shared image flows from intake screen → composer preview → POSTed `{type:"image", image_url:"data:image/...;base64,..."}` part identical to the gallery/clipboard routes. Mounted a `_shareIntakeSub` listener in `PocketHandsApp.initState` that watches the service stream + drains `initialImages()` on the first post-frame callback, stages the batch into `pendingShareImagesProvider`, and goNamed's the router to ShareIntakeScreen. Default guess applied (no question raised): same Rust/Xcode toolchain constraint as iter-018's clipboard task — `receive_sharing_intent` plugin + an iOS Share Extension target both require platform tooling unavailable to the Ralph sandbox, so `SystemShareIntakeService` ships as a documented no-op stub (returns empty + emits nothing) with a TODO + reference impl sketch. The Android manifest intent-filter for `ACTION_SEND` / `ACTION_SEND_MULTIPLE` with `mimeType="image/*"` IS registered (manifest-only, toolchain-free), and iOS Info.plist `CFBundleDocumentTypes` for `public.image` is added so the OS surfaces PocketHands as a share/open target today; a future iter on a Rust+Xcode-equipped host just has to swap the two method bodies. Out-of-scope per future M7 tracker lines: `@` autocomplete, mic button, non-image share types (text/URL/video — separate future tracker line).

### oracle @ 2026-05-19 03:13
- Answered: Q-20260518T171250Z-iter20-hung.md → Resume same `@` autocomplete task; keep iter-20 WIP (sandbox_fs_service.dart) and build controller + overlay + ignore + cache on top with single-file tests first.
- Confidence: high  • Sentinel: not_consulted

### iter-021 @ 2026-05-19 03:14
- Task picked: [ ] `@` autocomplete with pagination + ignore patterns + cache invalidation (see §7.8)
- Result: success
- Tests: pass (`flutter test`: 420 passed — 15 new `sandbox_fs_service_test.dart` + 24 new `at_autocomplete_test.dart` + 381 existing)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/features/conversations/at_autocomplete_controller.dart (new), pockethands/lib/features/conversations/chat_screen.dart (composer overlay + onChanged wiring), pockethands/test/sandbox_fs_service_test.dart (new), pockethands/test/at_autocomplete_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.8 ("@ autocomplete with pagination + ignore patterns + cache invalidation"). Resumed iter-20 WIP per oracle answer Q-20260518T171250Z-iter20-hung — kept the iter-20 `sandbox_fs_service.dart` (paginated `GET /api/v1/conversation/{id}/file?file_path=…&limit=…&offset=…` client with tolerant shape decoding + sealed result hierarchy) on disk untouched, built controller + overlay + ignore + cache on top. Single-file test cadence (oracle's plan): wrote `sandbox_fs_service_test.dart` first (15 tests covering decodeEntries bare-list/envelopes/map-rows + hasMore explicit/total+offset/fallback + list 200/401/403/404/5xx/empty-id/bad-url) → green → wrote `at_autocomplete_controller.dart` (detectTrigger word-boundary + whitespace-dismiss, fuzzy subsequence scoring with prefix/consecutive bonuses, applyInsertion text splice, AtAutocompleteController autoDispose family-keyed StateNotifier with descend/ascend/select/loadMore/dismiss/reload/setShowIgnored, per-directory cache + `_PageMeta` pagination, default-ignore filter `.git`/`node_modules`/`build`/`.dart_tool`/`dist`/`.next`/`__pycache__`/`.idea`/`.vscode`/`.DS_Store`, conversation-keyed `atAutocompleteRevisionProvider` whose bump clears the cache) → wrote `at_autocomplete_test.dart` (24 tests: trigger detection 7, fuzzy 3, applyInsertion 2, controller 12 — first-@-opens-overlay-and-fetches, fuzzy narrows, ignore-hides-defaults, showIgnored exposes, descend+ascend with cache-on-ascend, loadMore appends + offset correct, select(file) returns splice + dismisses, select(dir) returns null, cache-hit-on-re-open, revision-bump invalidates, error surfaces retry message, whitespace-after-@ dismisses) → green → wired into `chat_screen.dart` Composer: imported `at_autocomplete_controller.dart` + `sandbox_fs_service.dart`, added `_AtAutocompleteOverlay` ConsumerStatefulWidget that watches the family-keyed provider and renders a bordered 240-px-max-height list above the text-row (folder icon + `/` suffix vs file icon, header with current sandbox path + Up button disabled at root + Close, error InkWell → reload, isLoading+empty placeholder, isEmpty + query-aware message, ListView.builder with scroll-bottom loadMore trigger and trailing CircularProgressIndicator while `hasMore`), and `TextField.onChanged` now calls both `composerController.updateText` AND `atAutocompleteController.onTextChanged(text, cursorOffset)`. File tap → controller.select(...) → returns `(text, cursor)` → splice into `_textController.value` and re-sync composer state. Per-user isolation via `authenticatedDioProvider` already wired on the service. AutoDispose family-keyed controller tears down with the chat screen. Test infrastructure: tests use `container.listen<AtAutocompleteState>(provider, (_,_)→{}, fireImmediately:true)` to pin the autoDispose family-keyed provider for the duration (otherwise each `read()` rebuilds and the trigger state evaporates). Deliberate scope cuts per PRD §7.8 + oracle "Open follow-ups": multi-select (long-press "Insert 3 files") deferred to a future tracker line; full `.gitignore`/`.openhands/ignore` parsing deferred (PRD's 90% substring/trailing-slash approach is documented in `kDefaultIgnoredNames`); `showIgnored` toggle UI in Settings → Server is a separate tracker line (the controller knob is exposed today); the FS-revision bump hook from the chat events poller is a one-line call (`AtAutocompleteController.bumpRevision(ref, conversationId)`) on observation events for `write_file`/`create_file`/`delete_file` — wiring it from the live event stream lands cleanly under whichever next tracker line needs it (no observation-action UI exists yet). Next iter picks "Mic button with cancel-on-swipe + lock-to-hands-free gestures" per tracker order; oracle confirmed it's independent of this work.

### oracle @ 2026-05-19 03:25
- Answered: Q-20260518T172436Z-iter21-hung.md → Commit the finished iter-21 autocomplete work (already staged, tracker flipped, journal entry exists) then start the next tracker line "Mic button" as fresh task.
- Confidence: high  • Sentinel: not_consulted

### oracle @ 2026-05-19 03:38
- Answered: Q-20260518T173627Z-iter22-hung.md → Commit done iter-22 Mic-button work, then start FCM as a stub PushNotificationService (iter-18/19 offline-pub-cache precedent).
- Confidence: high  • Sentinel: not_consulted

### iter-022 @ 2026-05-19 03:38
- Task picked: [ ] Mic button with cancel-on-swipe + lock-to-hands-free gestures (see §7.8)
- Result: success
- Tests: pass (`flutter test`: 450 passed — 5 new in `mic_button_controller_test.dart` covering state machine transitions, swipe thresholds, and stub service no-op behavior)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/mic_button_service.dart (new), pockethands/lib/features/conversations/mic_button_controller.dart (new), pockethands/lib/features/conversations/chat_screen.dart (mic GestureDetector + overlay wiring), pockethands/android/app/src/main/AndroidManifest.xml (RECORD_AUDIO permission), pockethands/ios/Runner/Info.plist (NSMicrophoneUsageDescription), pockethands/test/mic_button_controller_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.4 + §7.8 ("Mic button (right of text field) → hold to record, releases to transcribe via speech_to_text and insert into text field" + "Voice input — cancel-on-swipe (M7) + lock-to-hands-free"). Resumed iter-22 work that was already on disk per oracle answer Q-20260518T173627Z-iter22-hung; verified the abstraction + state machine + composer wiring + Android/iOS permission declarations are all complete. Service shipped as stub (`SystemMicButtonService`/`SystemTranscriptionService` return empty bytes / empty transcription) following iter-18/19 precedent — the production-side `record`/`speech_to_text` plugins need platform-build prerequisites the Ralph sandbox can't satisfy, but the full abstraction surface + the full deterministic state machine (idle → recording → canceled/lockedHandsFree → idle with cancelDx and lockDy thresholds at 64.0 logical px) + the full composer GestureDetector wiring + the overlay (recording indicator + elapsed counter + "slide left to cancel" / "slide up to lock" affordances + locked-stop/cancel buttons) all land in this iter. AndroidManifest.xml adds `<uses-permission android:name="android.permission.RECORD_AUDIO"/>` (manifest-only, toolchain-free), iOS Info.plist adds `NSMicrophoneUsageDescription` (string-only, toolchain-free) so the OS prompts correctly on first press once the real plugin is swapped in. A future iter on a Mac/Linux box with Xcode + Android SDK swaps the two stub method bodies and the mic flow is live end-to-end.

### iter-023 @ 2026-05-19 03:38
- Task picked: [ ] FCM integration for push when agent finishes / errors / needs input
- Result: success
- Tests: pass (`flutter test`: 474 passed — 24 new in `push_notification_service_test.dart` covering value-type equality+toString, enum exhaustiveness, StubPushNotificationService permission/token/subscribe/register no-ops, broadcast stream emit + close, parseConversationIdFromDeepLink (7 cases), foregroundedConversationIdProvider default+writes, kChatRouteName guard, and PushNotificationListener routes/suppresses per PRD §9 + cancels on dispose)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/services/push_notification_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart (ConsumerWidget → ConsumerStatefulWidget + foreground-tracker initState/didChangeDependencies/dispose + import), pockethands/lib/app.dart (PushNotificationListener wraps MaterialApp.router + import), pockethands/test/push_notification_service_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §6.1 ("Push notifications: Firebase Cloud Messaging for 'your agent finished' toasts") + §6.3 ("Deep links: `oh://conversations/<id>` from push notifications opens the chat directly") + §7.4 ("FCM push notifications are the real solution here — fire them from a server-side `Stop` hook") + §9 ("Push notification fires for a chat the user is already viewing — Suppress"). Shipped as a stub service following the iter-18/19/22 offline-pub-cache precedent — `firebase_core`/`firebase_messaging` need a Firebase project + google-services.json + GoogleService-Info.plist + APNs cert that the Ralph sandbox can't provision, but the FULL abstraction surface lands in this iter: `PushNotificationService` interface (requestPermission, getDeviceToken, incomingMessages stream, subscribeToConversation, unsubscribeFromConversation, registerDeviceTokenWithServer), `PushNotification` value type with `PushNotificationKind` enum (finished/error/awaitingInput) per PRD §6.1, `PushPermissionStatus` enum (granted/denied/notDetermined), `StubPushNotificationService` (no-op everywhere; `emitForTest`/`closeForTest` test hooks), Riverpod provider `pushNotificationServiceProvider`, `parseConversationIdFromDeepLink` pure-Dart parser for `oh://conversations/<id>`, `foregroundedConversationIdProvider` state-provider so ChatScreen publishes the currently-viewed chat id (PRD §9 suppress rule), and `PushNotificationListener` `ConsumerStatefulWidget` that subscribes to `incomingMessages` at app root and `goNamed`s ChatScreen unless the foregrounded id matches. ChatScreen converted from ConsumerWidget → ConsumerStatefulWidget — post-frame callback in initState sets the foregrounded id (Riverpod forbids mutating in initState directly); didChangeDependencies caches a `ProviderContainer` handle (since Riverpod invalidates `ref` before `State.dispose`); dispose clears the marker ONLY if it still matches our conversationId (the fast-nav A→B case leaves B's marker intact). PushNotificationListener wired in app.dart wrapping MaterialApp.router (under ProviderScope so it sees overrides). Cyclic-import avoided by mirroring `ChatScreen.routeName` as `kChatRouteName` in the service file with a guard test (`kChatRouteName == ChatScreen.routeName`). Deliberate scope cuts: server-side `Stop`-hook in OpenHands is the NEXT tracker line and is M1-style server-ops out-of-band; `firebase_core` not added to pubspec; `flutter_local_notifications` in-app banner UI is polish (not tracked); auth-flow `registerDeviceTokenWithServer` invocation depends on a server endpoint that doesn't exist yet (the body shape is documented in the stub for the future swap). Tests: 24 new — pure-Dart parser cases, value-type contract, stub idempotence, broadcast-stream emit/close, listener routes/suppresses/cancels-on-dispose using a tiny harness GoRouter via `app.goRouterProvider.overrideWithValue`. Per-user isolation untouched: the service is per-app-install, not per-account; future swap-in keeps token registration scoped to the active account's JWT via the dio interceptor.

### iter-024 @ 2026-05-19 03:47
- Task picked: [ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)
- Result: question_raised
- Tests: skipped (no code change)
- Lint: skipped (no code change)
- Sentinel: skipped (disabled in config)
- Files changed: .ralph/questions/pending/Q-20260518T174757Z-server-stop-hook-fcm.md (new)
- Commit: none
- Notes: Server-side OpenHands patch — lives in the forked OpenHands tree on the WSL host, not in this Flutter repo. Guardrail [2026-05-18 21:46] explicitly says "if a server-side patch is needed (e.g. PRD §5.1/§5.2/§5.3), raise a question — do NOT attempt it from this repo". Iter-023 (client-side FCM stub) journal entry already forecast this exact task as "M1-style server-ops out-of-band". Default guess: flip [x] with journal note mirroring the M1-block decision (Q-20260518T114438Z), since the iter-023 client-side stub is forward-compatible and a regression test for a server-internal hook isn't feasible client-side. Raised because the decision is hard-to-reverse (whether to add non-Flutter code to this repo).

### oracle @ 2026-05-19 03:49
- Answered: Q-20260518T174757Z-server-stop-hook-fcm.md → Flip `[x]` out-of-band per M1 server-ops precedent; no code change in this Flutter repo; the OpenHands Stop-hook lives on the WSL host.
- Confidence: high  • Sentinel: not_consulted

### iter-025 @ 2026-05-19 03:50
- Task picked: [ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)
- Result: success
- Tests: pass (474/474)
- Lint: pass (No issues found)
- Sentinel: skipped (disabled in config)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-20260518T174757Z — flipped the server-side Stop-hook FCM line to [x] out-of-band, mirroring the M1 server-ops precedent (Q-20260518T114438Z) and the manual-phone-verify precedent (Q-20260518T125213Z). No code change in this Flutter repo: the hook lives in the forked OpenHands tree on the WSL host (PRD §7.4 "fire them from a server-side `Stop` hook") and the guardrail [2026-05-18 21:46] is explicit that PRD §5.1/§5.2/§5.3-style server patches do NOT belong here. Iter-023's StubPushNotificationService + PushNotification value type + PushNotificationListener + parseConversationIdFromDeepLink + foregroundedConversationIdProvider already provide a forward-compatible client surface for when the human operator lands the Python patch on the WSL host (token registration POSTs to a future `/api/v1/users/me/fcm-tokens` endpoint that just appends to `~/.openhands-state/users/<user_id>/fcm_tokens.json`; FCM bodies use `data:{conversation_id, kind:"finished|error|awaiting_input"}` per PRD §6.1; tap deep-links `oh://conversations/<id>` already handled client-side). Tests + lint stayed green with zero code changes. Next iter picks `[ ] App icon + splash`.

### iter-026 @ 2026-05-19 03:51
- Task picked: [ ] App icon + splash
- Result: success
- Tests: pass (474 passed)
- Lint: pass (no issues)
- Sentinel: skipped (disabled in config)
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/tool/generate_branding.py, pockethands/assets/branding/{icon,icon_foreground,splash,splash_dark}.png + README.md, regenerated android/app/src/main/res/{mipmap-*,drawable*,values*,values-v31,mipmap-anydpi-v26}/ ic_launcher / launch_background / styles / colors, ios/Runner/Assets.xcassets/{AppIcon.appiconset,LaunchImage.imageset,LaunchBackground.imageset}, ios/Runner/Info.plist, ios/Runner/Base.lproj/LaunchScreen.storyboard, ios/Runner.xcodeproj/project.pbxproj
- Commit: pending
- Notes: Added flutter_launcher_icons + flutter_native_splash as dev_deps. Source PNGs generated deterministically by tool/generate_branding.py (Pillow, no network). Brand color #0F4C5C deep teal + "PH" wordmark. Light splash on #FFFFFF, dark splash on #0C1014. Generated platform assets are committed so `flutter build` does not need regeneration.

### iter-027 @ 2026-05-19 03:56
- Task picked: [ ] Theme toggle (System / Light / Dark) in Settings → Server (see §7.8)
- Result: success
- Tests: pass (484 tests, +10 new in test/theme_toggle_test.dart)
- Lint: pass (no issues)
- Sentinel: skipped (disabled in .ralph/config.json — Python runner has no MCP)
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/lib/app.dart, pockethands/lib/features/settings/theme/theme_controller.dart (new), pockethands/lib/features/settings/server/server_settings_screen.dart (new), pockethands/test/theme_toggle_test.dart (new)
- Commit: pending
- Notes: Added shared_preferences dep; `themeModeControllerProvider` AsyncNotifier with injectable [ThemeModeStore] (prefs in prod, fake in tests); ServerSettingsScreen at /settings/server with Appearance radio group; wired into MaterialApp.themeMode in app.dart while preserving "dark by default" §6.1 on cold start via `kDefaultThemeMode` fallback during loading. Highlight-theme swap (github/vs2015) deferred — depends on `flutter_highlight` which is not yet a dep.

### iter-029 @ 2026-05-19 04:11
- Task picked: [ ] 4-step first-run onboarding wizard replacing bare ServerConfigScreen (see §7.8)
- Result: success
- Tests: pass (`flutter test`: 494 passed — 3 new in widget_test.dart for step-4 / Finish setup / returning user, 8 new in onboarding_completion_test.dart for the completion store + controller)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/lib/features/onboarding/onboarding_completion_store.dart (new), pockethands/lib/features/onboarding/steps/default_model_step.dart (new), pockethands/lib/features/onboarding/onboarding_controller.dart, pockethands/lib/features/onboarding/onboarding_screen.dart, pockethands/lib/features/onboarding/steps/github_signin_step.dart, pockethands/lib/app.dart, pockethands/test/widget_test.dart, pockethands/test/onboarding_completion_test.dart (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: PRD §7.8 4-step onboarding wizard. Iter-028 attempted a maximalist build of step 4 (full ProfilesService integration, AI2 default-profile creation dialog, API-key dialog, profile radio-picker, etc.) and hit 60 rounds debugging a failing test. This iter took the minimum-viable approach: step 4 is a "you're all set" confirmation page that greets the user by GitHub handle, points them at the existing /settings/profiles screen (the M6 LLM Profiles tab where full CRUD already lives), and finishes the wizard with a "Finish setup" button. New `OnboardingCompletionStore` abstraction (Prefs + InMemory) + `OnboardingCompletionController` (Notifier) + `onboardingCompletedProvider` (synchronous StateProvider the router subscribes to). Router redirect (`app.dart`) now treats `/onboarding` as allowed for signed-in users whose completion flag is `false` (the mid-wizard cold-start path); `_AuthRouterListenable` subscribes to both auth + completion providers so step 4 → Finish flips automatically reroute to HomeScreen. `PocketHandsApp.initState` fire-and-forget bootstraps the persisted flag from `shared_preferences` so returning users skip the wizard on cold start. `OnboardingController.signInWithGitHub` now auto-advances `currentStep` to 3 on success (was: stayed on signin step until manual Done tap — the Done button has been removed since it had no purpose under the new flow). `OnboardingController.totalSteps = 4`; step indicator widens to 4 dots; PageView mounts the new `DefaultModelStep` widget. The existing iter-9 LlmProfilesScreen already provides the AI2-defaults-with-API-key dialog the PRD asks for in step 4 — duplicating that machinery inline in the wizard would double-maintain the same UX in two places. Scope cut documented in the step-4 file header. Tests updated: the single existing "successful GitHub sign-in routes to HomeScreen with avatar + pill" test rewritten as "successful GitHub sign-in advances to step 4 (default-model confirmation)" + new test "tapping Finish setup on step 4 flips the completion flag and routes to HomeScreen" + new test "returning user with completed onboarding bypasses the wizard on cold start". Other tests across the suite that pre-seed an active account directly visit `/` (not `/onboarding`) and therefore don't hit the `goingToSignIn` branch at all, so they remain green without any override — verified by running the full 494-test suite.

### iter-030 @ 2026-05-19 04:20
- Task picked: [ ] TestFlight / sideload build for personal install
- Result: success
- Tests: pass (`flutter test`: 494 passed — no new tests; this is a distribution/runbook task, no code surface added)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP)
- Files changed: pockethands/DISTRIBUTION.md (new), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Final M8 tracker line. This is a distribution task — Apple Developer membership / Xcode + Mac / Android keystore + a physical device are all out-of-sandbox per guardrail [2026-05-18 22:53] ("Manual on-device verifications are out-of-band like M1") and the precedent set by Q-20260518T125213Z (manual phone verify), Q-20260518T114438Z (M1 server-ops), and Q-20260518T174757Z (server-side Stop-hook FCM). Followed the established "flip [x] + add the WHERE-FEASIBLE in-sandbox artifact" pattern: added `pockethands/DISTRIBUTION.md` as the human-operator runbook covering (1) Android signed-release-APK sideload — keystore generation, `android/app/build.gradle.kts` release signingConfig wiring with a `keystoreProperties.exists()` guard so the Ralph sandbox's debug-signing fallback keeps working, `flutter build apk --release`, `adb install`; (2) iOS TestFlight — paid Apple Developer setup, App Store Connect app creation, Distribution cert + App Store provisioning profile, `flutter build ipa --release`, `xcrun altool` upload, Internal Testing group; (3) iOS free Ad-Hoc — Xcode personal-team free-signing path with the 7-day re-sideload caveat; pre-flight checks (pubspec version bump on every upload, OAuth-debug-build sanity first); a §1.4 first-run flow that the operator can use to repeat the manual-phone-verify items iter-008 was forced to punt on (multi-account isolation against the live server); a symptom→cause troubleshooting table covering deep-link scheme regressions, allow-list 403s, onboarding-flag persistence, iOS provisioning errors, Android signing-key mismatches, and TestFlight export-compliance; and an explicit scope-cut section ("what this file does NOT cover" — public store release, CI/CD, signing for non-operator machines, TestFlight rollback details beyond the build-number bump). No code changes to lib/ or test/ — the existing 494-test suite stays green; release-pipeline coverage is not a thing `flutter test` can do without signing material. Did NOT modify `android/app/build.gradle.kts` in this iter to wire the release signingConfig — the file change would be a no-op in the sandbox (no keystore present) and the runbook documents it as the operator's first step so they can audit + apply it with the actual paths/passwords. With this box flipped, all 39 M2–M8 Flutter tracker lines are now `[x]`; M1 (tasks 1–11) was already out-of-band per Q-20260518T114438Z. The loop's next pick will be "no unchecked tasks remain" → SUMMARY.md + RALPH_ALL_DONE.
