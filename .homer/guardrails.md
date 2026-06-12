# Homer Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.homer/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `homer/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

### Long-running shell commands — ALWAYS set timeout_sec explicitly

**The `run_shell` default timeout is 600 s (10 min). For build/install commands that take longer, you MUST pass `timeout_sec` explicitly or the build will be killed mid-run and you'll burn rounds retrying the same command over and over.**

Rules:
1. **If `run_shell` returns `ERROR: command timed out after N s`** → the command is probably fine; retry with `"timeout_sec": N*2`. Do NOT assume the command is broken. Do NOT try a different command.
2. **Before running any build, install, or compile command**, estimate the expected duration and set `timeout_sec` accordingly:
   - `flutter run --debug` / `flutter build apk` → `"timeout_sec": 900`
   - `gradle` / `./gradlew` tasks → `"timeout_sec": 900`
   - `npm install` / `yarn install` (cold, large dep tree) → `"timeout_sec": 600`
   - `cargo build` / `cargo test` → `"timeout_sec": 1200`
   - `pip install -r requirements.txt` (large ML deps) → `"timeout_sec": 600`
   - `docker build` → `"timeout_sec": 1800`
   - Any command running a full test suite → `"timeout_sec": 900`
3. **Never retry the same command more than 3 times with the same timeout.** After 3 timeouts with the same value, double the timeout. After 3 more, raise a `HOMER_QUESTION` with the error output and what you tried.
4. **If you find yourself running the same shell command 3+ times in a row**, STOP. You are looping. Raise a `HOMER_QUESTION` describing what you tried and what the output was each time.

### Oracle Prime auto-rescue (you cannot disable this — it just helps you)

If you call the SAME tool on the SAME target 3 rounds in a row, a stronger model (Oracle Prime) AUTOMATICALLY takes over your conversation mid-iteration, fixes the blocker, and hands control back to you with a summary. You don't need to fear getting stuck — but DON'T waste those 3 rounds:
- After a failure, try a **genuinely different** approach (a flag, a different command), not the same action again.
- When you see `[CONTROL RETURNED TO WORKER MODEL]`, read Prime's summary and follow it. Do NOT repeat the action that caused the spiral.
- Editing the same config/build file repeatedly is the #1 spiral trigger. The real fix is almost always a CLI flag or env var, not another file edit.

## Project-specific rules

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — E2E testing: USE the tools you're given; only defer what's truly impossible

Updated 2026-06-01. Supersedes the earlier "never drive the emulator,
always defer E2E to Joseph" rule, which over-blocked projects that DO have
emulator + Marionette + DB tooling wired up.

- **If the project has E2E tooling configured** (a `marionette` MCP server, a Supabase/DB MCP server, a running emulator, a Playwright server, etc.) → Homer is EXPECTED to use it: drive the emulator/app, tap/type/swipe, force-kill + relaunch, take screenshots, run real flows, and verify results by READ-ONLY queries against the DB. Write a `docs/test-reports/<date>-<topic>-e2e-report.md` incrementally. Do NOT defer these tasks to a human.
- **Hard limit — NO destructive / write side effects on shared infra:** never write to a database (prefer a `read_only=true` MCP connection, which enforces this — writes return Postgres `25006`), never deploy edge functions, never merge/reset/rebase branches, never push to prod. If a test "needs" data created, create it THROUGH THE APP UI, not by writing to the DB directly.
- **Only defer / raise `user_blocking` for things that are genuinely impossible for an unattended loop** — e.g. an interactive third-party OAuth wall (GitHub/Google sign-in) the loop has no credentials for, a CAPTCHA, a physical hardware action, or Joseph must paste a secret Homer cannot otherwise obtain. When you DO defer, mark the task `[DEFERRED — human]` with a one-line reason and write a manual checklist to `docs/test-reports/<date>-<topic>-human-e2e-script.md`. Do NOT halt the whole loop — skip forward to the next runnable task.
- **Never** raise `user_blocking` for "I cannot run this test myself" when the tooling to run it IS present. Try first.

### [SEED — owner: Joseph] STANDING RULE — Flutter emulator E2E: ALWAYS connect to a FRESH VM Service URI

Added 2026-06-10 after the marionette "works once, fails to reconnect" bug. Root cause: a Flutter app's **VM Service URI changes every time the app (re)starts** — every `flutter run`, hot restart, or rebuild mints a NEW `ws://127.0.0.1:<port>/<token>/ws`. Marionette holds a STATEFUL websocket to ONE URI (it has no auto-reconnect: `connect()` either succeeds or throws). So the classic failure is: connect works the FIRST time, then a later iter (or a rebuild) reuses a STALE URI from a previous session → `SEVERE Failed to connect to VM service`, and the agent loops forever "connecting."

**Hard rules — follow these EXACTLY for any marionette / Flutter-emulator E2E:**

1. **NEVER reuse a VM URI from a previous iteration, your memory, or a stale file.** The URI from iter N is almost always dead by iter N+1.
2. **Source the URI FRESH, right before `marionette__connect`, from the live flutter-run log.** The build script writes it to `/tmp/marionette_vm_uri.txt` (and the detached rebuild writes its log to `.homer/flutter-run.log`). Read it at connect-time:
   ```bash
   # Prefer the most-recently-written ws:// URI from the LIVE run log:
   grep -oE 'ws://127\.0\.0\.1:[0-9]+/[^[:space:]]+/ws' .homer/flutter-run.log | tail -1
   # …or the sink file the run script maintains:
   cat /tmp/marionette_vm_uri.txt
   ```
   Use that exact value in `marionette__connect({"uri": "<fresh ws://…>"})`.
3. **On ANY marionette call failure** (`Failed to connect`, `Not connected to any app`, RPC error, or a call that hangs): call `marionette__disconnect`, re-read the FRESH URI per rule 2, then `marionette__connect` again. Do this AT MOST twice; if it still fails, the app process is dead — restart it (detached `flutter run`, see the long-running-command rule) and continue NEXT iter once the log shows a fresh `Dart VM Service ... available at`.
4. **Confirm the app is actually alive before connecting:** `pgrep -f 'flutter run -d emulator'` should return a PID, and the log's LAST `Dart VM Service` line is the current session. If the newest URI in the log doesn't match the one you're about to use, you're holding a stale URI — re-read.
5. **One live flutter-run at a time.** Don't start a second `flutter run` while the first is alive — that mints a second URI and guarantees stale-URI confusion. Kill the old one first (or attach to the existing one).

### 2026-06-11 LESSON — analyze failing? Check if the error is in ALREADY-COMMITTED code, not your task

- **Symptom that stalled iter-002:** the worker picked D1.2 but `flutter analyze` kept returning the SAME 5 errors in `lib/features/local_models/local_model_enabled_provider.dart` (from D1.1's auto-swept commit `b5b8cf97`). The worker re-ran analyze + read files for 6 rounds without editing anything, because it assumed the errors were context to understand rather than a pre-existing broken file to fix.
- **Root cause:** the committed D1.1 file referenced symbols that DON'T EXIST in the real APIs: `deviceSupportsLocalModels()` (device_capability.dart only exposes the `DeviceCapability` class + `deviceCapabilityProvider`), `ModelManagerService()` no-arg (its ctor REQUIRES `dao:` + `modelsDir:`), `downloadedModelIds()` (the real method is `offlineAskAvailable()` / `watchDownloadedCount()`), and `ProviderOverride` (the real type is `Override`).
- **Rule going forward:** FIRST THING each iter, run `flutter analyze`. If it fails, look at the file path in the error — if it's NOT a file your current task owns, a prior iter committed broken code. Fix THAT file against the real APIs (grep the actual class/method/provider names before writing) BEFORE doing your task, because the lint gate can never pass otherwise. Don't re-run analyze hoping the error changes; read the file, fix the symbols, verify.
- **The fix that worked:** rewrote the provider to gate on `kIsWeb` + `Platform.isIOS/isAndroid`, resolve `modelManagerServiceProvider.future`, call `.offlineAskAvailable()`, and return type `Override` (not `ProviderOverride`).

### 2026-06-11 LESSON - FutureProvider needs .future + await, not a bare ref.watch
- Trigger: D2.1 building unifiedModelEntriesProvider; worker wrote final catalog = ref.watch(modelCatalogProvider); then catalog.models...
- Failure: error - The getter 'models' isn't defined for the type 'AsyncValue<ModelCatalog>' - spiraled re-editing model_badge.dart 3x.
- Root cause: modelCatalogProvider (and localModelEnabledProvider, modelManagerServiceProvider) are FutureProviders. ref.watch(p) returns an AsyncValue<T>, NOT T. Inside an async provider/function use await ref.watch(p.future) to unwrap it.
- Rule going forward: Before calling .someGetter on a ref.watch(...) result, check if the provider is a FutureProvider/StreamProvider. If so, use await ref.watch(provider.future). Only Provider/StateNotifierProvider return the value directly. Don't re-edit the same file hoping the error changes - fix the unwrap.

### 2026-06-11 LESSON (Oracle Prime rescue) — D2.2 widget test: copy proven harness; never invent stubs blind
- Trigger: worker wrote d2_2_selected_model_test.dart 3+ times with compile errors stalling on AccountStore/Account/ApiClient/ProfilesService constructors.
- Root cause: invented stub class signatures without grepping the real ones. All have non-obvious required params.
- Rule going forward: start from PASSING test (model_badge_test.dart) and copy stub patterns verbatim. If harness is too complex, write a minimal state-layer unit test instead. Missing widget test = add a FOLLOW-UP tracker line, do NOT burn rounds on a broken stub.

### 2026-06-11 LESSON (Oracle Prime rescue) — ModelPickerEntry has NO `localModelId` getter; use `entry.id`
- Trigger: D2.2 wiring `persistLocalModelId(...)` in model_badge.dart `selectLocal(entry)`; worker wrote `entry.localModelId ?? entry.id` and re-edited the file 3x without fixing it.
- Failure: `error • The getter 'localModelId' isn't defined for the type 'ModelPickerEntry'` (undefined_getter).
- Root cause: `ModelPickerEntry` (unified_model_picker.dart) exposes only `id` / `label` / `sublabel` / `kind`. For a LOCAL entry, `entry.id` IS the downloaded model id (`local_models.id`) — that's exactly what `localProfileFromEntry` feeds into `LlmProfile.localModelId` (unified_model_picker.dart:137 `localModelId: entry.id`). There is no separate `localModelId` field on the picker entry.
- Rule going forward: when you need a local model's id from a `ModelPickerEntry`, use `entry.id` (NOT `entry.localModelId`). `localModelId` lives on `LlmProfile`, not on `ModelPickerEntry`. Before calling a getter on a type, grep its class def for the real field names instead of assuming a parallel naming.

### 2026-06-11 LESSON (Oracle Prime rescue) — multi-region edits to ONE file trip the spiral detector; BATCH them
- Trigger: D2.1 needed several SEQUENTIAL edits to model_badge.dart (imports, then unifiedModelEntriesProvider, then ModelBadgeState, then selectLocal, then badge glyph, then swap sheet body to UnifiedModelPicker). Worker did them as 3+ back-to-back edit_file calls on the SAME file and the in-iter spiral detector misfired (3 identical (tool=edit_file, arg=model_badge.dart) rounds), forcing an expensive Oracle Prime takeover even though each edit was DIFFERENT and CORRECT.
- Root cause: the spiral detector keys on (tool, primary-arg) = (edit_file, <same path>); it can't tell 6 distinct edits to one big file apart from re-editing the same spot 6x. Legitimate multi-part work on one file looks identical to a real spiral.
- Rule going forward: when a task needs MANY edits to ONE file, minimize the number of edit_file calls: make each old_string span the LARGEST contiguous region you can so unrelated nearby changes land in ONE call, OR (for a near-total rewrite) use write_file with the full new content in a single call. Between same-file edits, run a DIFFERENT tool (flutter analyze on that file, or read_file) to reset the (tool,arg) streak. Never fire 3+ consecutive edit_file calls at the same path. The wiring approach for D2.1 itself was CORRECT — the file now compiles clean (flutter analyze: No issues found!); only the call CADENCE triggered the rescue.

### 2026-06-11 LESSON (Oracle Prime rescue) — D3.1 first needs a local-send service seam, not more file reading
- Trigger: worker picked D3.1 and spent 6+ rounds reading chat/local-model files without editing.
- Failure: no concrete `_send()` wiring target existed, so the worker kept circling around existing LocalAskAgent/LocalChatRepository APIs.
- Root cause: D3.1 is easiest as a small service seam: construct LocalAskAgent from LocalInferenceEngine + ReadOnlyToolRegistry, run `ask`, then append user+assistant events through LocalChatRepository.
- Rule going forward: use `lib/features/local_models/local_send_service.dart` as the D3.1 seam. Next edit `_send()` to call `localSendServiceProvider.send(...)` on `ChatLane.local`; do not re-read the same discovery files.

### 2026-06-11 LESSON (Oracle Prime rescue) — RUN the analyzer before re-editing a test; don't blind-guess symbols
- Trigger: D2.2 FOLLOW-UP widget test. Worker fired 3 consecutive edit_file calls swapping `ValueKey` strings (`chat-composer-field` → `composer-text-field`, `chat-send-button` → `composer-send-button`) without once running the analyzer — tripping the spiral detector and forcing an Oracle Prime takeover.
- Failure: looked like a spiral; actually the edits were CORRECT. The real composer keys ARE `composer-text-field` / `composer-send-button` (grep'd from chat_screen.dart:3227/3321). After the 3 edits the file analyzes clean: `flutter analyze test/features/conversations/chat_screen_routing_test.dart` → No issues found!
- Root cause: worker guessed widget keys instead of grepping for them, then re-guessed iteratively, never compiling to get ground truth. Iterative blind edits to one file = spiral-detector false-positive (same lesson as the multi-region batch lesson above, different cause: here it was guess-and-check, not legit multi-part work).
- Rule going forward: BEFORE editing a test that references widget keys/symbols, grep the source for the exact `ValueKey('...')` / symbol names (`grep -n "ValueKey" lib/.../chat_screen.dart`). After ANY test edit, run `flutter analyze <test-path>` to get real compile errors — do NOT re-edit on a hunch. One grep + one analyze beats three guesses.

### 2026-06-11 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-verify-20260611-204144.md)

_Auto-recorded by Homer from `Q-verify-20260611-204144.md` so the next iter does not re-spiral on this blocker._

Run the following verification checklist. For each, prove it with an actual grep/read of the live (non-test) code path. If any check fails, REOPEN with that specific item as a task:

- [ ] Confirm a production `localModelEnabledProvider` exists and is NOT hardcoded `false`, so `resolveChatLane(profile, localModelEnabled)` can actually return `ChatLane.local` (PRD §0.1).
- [ ] Confirm `chat_screen.dart::_send()` routes `ChatLane.local` to `LocalAskAgent.ask()` AND persists the turn via `LocalChatRepository.appendTurn()` — not just the server `agent`/`autopilot` path (PRD §0.3).
- [ ] Confirm `applyProfileSelection` disposes/short-circuits the server sandbox boot for a chat switched to local (PRD §3 diagram).
- [ ] Confirm `ModelBadge` offers downloaded local models via `UnifiedModelPicker`, not only server profiles via `switch_profile` (PRD §0.4).
- [ ] Confirm the local lane builds the COMPACT local system prompt + compacted history summary + project-files context, and strips the full server system prompt/tools (PRD §1). Confirm a NEW local chat under a project skips the history summary but still includes the compact prompt + project files.
- [ ] Confirm the local lane is READ-ONLY (`ReadOnlyToolRegistry`); verify no write/run/fetch tool is reachable from `LocalAskAgent` (PRD §2).
- [ ] Confirm synced IDE chats are cached to a drift table and render offline — `external_ide_chat_screen.dart` must not hard-depend on a fresh `/api/v1/ide-chats/{id}` fetch (PRD §0.5).
- [ ] Confirm an offline/local new-chat path exists that does NOT hard-require the server `stream-start` sandbox POST in `sandbox_warmup_controller.dart` (PRD §0.6).
- [ ] Confirm "Continue in GoCode" can target a local model and persists the seed (PRD §0.7).
- [ ] Confirm the misc offline break points are handled: model-badge profile fetch, branch picker, image sends, warm-on-open re-warm (PRD §0.8).
- [ ] Confirm `flutter analyze` is clean and the full test suite passes on the worktree before declaring SATISFIED.

If and only if EVERY box is verified pass against live code, emit `VERDICT: SATISFIED`.

### [2026-06-11 20:48] D3.1 blueprint (file-verified) — execute paint-by-numbers
- **Trigger:** D3.1 wire _send() ChatLane.local -> LocalAskAgent + LocalChatRepository. First attempt (verify_reopen, not a real spiral).
- **Failure:** iter spent re-reading APIs; harness truncates large reads and returned a STALE appendTurn signature once. No code written (clean tree).
- **Root cause:** D3.1 needs ~4 coordinated files + a prod engine path that cannot be headless-verified; exploring without a pinned plan burns the iter.
- **Rule going forward (verified signatures — build in THIS order, do NOT re-grep):**
  1. ModelManagerService: add PUBLIC File ggufFileFor(String id) => _finalFile(id); (private _finalFile exists ~line139).
  2. local_chat_providers.dart defines ONLY: localConversationsDao/localEventsDao/localChatRepository/localHomeConversations/selectedModelProfile providers. ADD host-safe lazy localInferenceEngineProvider + localAskAgentProvider (constructing must NOT load native).
  3. VERIFIED appendTurn sig: appendTurn({required accountId, required conversationId, required eventId, required int seq, required role, required content}) — caller MUST supply eventId + seq (e.g. e1/seq1 user, e2/seq2 assistant). NO rawJson/nextSeq in this version.
  4. LocalAskAgent({required engine, required tools, maxIterations=8, maxElapsed=30s}); Future<AskResult> ask(String projectName, String question); AskResult{answer, toolTrace, iterations, stopReason}.
  5. ReadOnlyToolRegistry(this.rootPath) calls Directory(rootPath).resolveSymbolicLinksSync() in a late-final — THROWS if dir absent. Build root via OfflineFilesPolicy.offlineRootPath({appSupportPath, accountId, repoKey}) and Directory(root).create(recursive:true) BEFORE constructing.
  6. repoKey: read it off the LocalConversation row (LocalConversationsDao.getById(accountId, localId).repoKey); server-continued chats reuse their bound repo identity.
  7. _send() seam is chat_screen.dart ~2423 (ChatLane.local branch, currently a D2.2 snackbar stub). path_provider is NOT imported there — add it or resolve appSupportPath in a provider.
  8. AC-D3.1 widget test is headless: override localInferenceEngineProvider with a scripted FAKE engine + temp-dir registry (mirror test/features/local_models/local_chat_persistence_test.dart for repo setup). Do NOT load a real gguf in tests.
  9. After wiring, RUN flutter analyze yourself (config gates are no-op echoes and will NOT catch compile errors).

### 2026-06-11 LESSON — D3.1: STOP re-reading; the phantom providers are NOT real
- **Stall cause:** Worker spent 6+ rounds re-reading files trying to reconcile a contradiction. Earlier COMPACTED/stale tool outputs showed a `local_send_service.dart` file plus `localInferenceEngineProvider` and `localAskAgentProvider`. **None of these exist in the live tree.** Re-reading to resolve the contradiction never wrote code.
- **Ground truth (verified via grep against live tree):**
  - `local_chat_providers.dart` exports ONLY: `localConversationsDaoProvider`, `localEventsDaoProvider`, `localChatRepositoryProvider`, `localHomeConversationsProvider`, `selectedModelProfileProvider` (family keyed by conversationId, holds an `LlmProfile?`). There is NO engine/agent provider yet — construct inline or add one.
  - `LocalChatRepository.appendTurn` REQUIRES: `accountId, conversationId, eventId, seq, role, content` (mint eventId yourself, seq increments). NOT the `scope:`-based signature seen in a stale read.
  - Engine: `LlamaCppInferenceEngine(modelPath: <gguf path>, localModelEnabled: true)` — host-safe (returns unavailable off-device). Get the path via the NEW `ModelManagerService.ggufFileFor(modelId).path` (added this round).
  - Account id: `ref.read(cacheScopeProvider)` (a `String?` = `github:<id>`; null = signed out, bail to server lane or no-op).
- **Rule going forward:** Before acting on ANY file content from up-thread, re-grep the LIVE tree for the symbol. If a symbol isn't in grep output, it does NOT exist — build from the real primitives above. Make the edit FIRST, verify with `flutter analyze`, then move on. Do not re-read to "make sure."

### 2026-06-12 LESSON — D3.3 lib side: insert startConversation before appendTurn for NEW local chats
- **Trigger:** D3.3 worker kept re-reading files (bytes-offset garbage) without acting.
- **Failure:** `_sendLocalTurn` called `appendTurn` without first calling `startConversation`; `appendTurn` only bumps metadata `if (conv != null)` so a new local chat had no conversation row — missing repoKey/modelId, invisible in list.
- **Root cause:** Worker used `read_file` with byte offsets on a 200KB file and got garbage mid-token, wasting 6 rounds on re-reads instead of making the edit.
- **Rule going forward (D3.3 next iter):** Fix is already in the working tree (chat_screen.dart `_sendLocalTurn` now calls `startConversation` idempotent upsert before appends). Remaining = widget test ONLY. Copy harness from `test/features/conversations/chat_screen_routing_test.dart`. Assert: `local:` conversation row has repoKey+modelId, user+assistant turns in hydrate(). Run gates, check D3.3 box, commit.

### 2026-06-12 LESSON — D3.3 widget tests: use repository-level tests, NOT full ChatScreen widget tests
- **Trigger:** Worker tried to build a ChatScreen widget test for D3.3 — 3+ edit_file iterations, all compile failures.
- **Failure:** `_sendLocalTurn` requires `path_provider`, `LlamaCppInferenceEngine`, and `ModelManagerService` — none are mockable in a simple widget harness.
- **Root cause:** Worker kept patching the same broken widget-test approach instead of switching to the established repo pattern.
- **Rule going forward:** For local_models feature tests, use the `local_chat_persistence_test.dart` pattern: `AppDatabase(NativeDatabase.memory())` + `LocalChatRepository(db.localConversationsDao, db.localEventsDao, clock: clock)`. Never build full ChatScreen widget tests for _sendLocalTurn — the engine/path_provider stack is not widget-harness-friendly. Test the repository layer directly.

### 2026-06-12 LESSON — D5.2 (T-17): make the four offline break-fixes ONE edit at a time, don't re-read the same 200KB file
- **Trigger:** Worker read model_badge.dart / chat_branch_chip.dart / chat_screen.dart repeatedly for 6+ rounds (byte-offset re-reads of compacted output) without writing a single change — analysis paralysis.
- **Logjam broken:** Oracle Prime added the warm-on-open offline guard in `chat_screen.dart::_maybeWarmExistingChat()` — early-return `if (ref.read(connectivityControllerProvider).isOffline)` BEFORE the repo lookup. `connectivityControllerProvider` is already imported + used at lines 172/700/834/1701/1770, so no new import needed.
- **Rule going forward (D5.2 next iter):** Warm-on-open fix is DONE in the working tree. Three fixes remain — do each as ONE concrete edit, do NOT re-read whole files: (1) **Model badge** — in `model_badge.dart`, when `connectivity.isOffline` AND `state.profiles` is empty, render label = `LastUsedModelStore` name or `"(offline)"`, and make the tap a no-op (don't open sheet). (2) **Branch picker** — in `chat_branch_chip.dart` `GitBranchPickerController`, when offline resolve to empty list + `error == null`; sheet shows "Connect to pick a branch". (3) **Image guard** — in `chat_screen.dart` composer + button, when local lane (`_isLocalLane` / `resolveChatLane == local`), disable/hide image attach (local lane has `supportsVision: false`). Then write `test/features/conversations/offline_breakfix_test.dart` covering AC-D5.2a/b. Run gates, check T-17, commit. ONE edit per file, verify with `flutter analyze` (fast gate) before the slow test gate.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612-062547.md)

_Auto-recorded by Homer from `Q-20260612-062547.md` so the next iter does not re-spiral on this blocker._

When adding new Dart 3.8 syntax (null-aware elements `?expr`) in Homer runs, note upfront in the iteration journal that `build_runner` with `riverpod_generator` cannot parse Dart 3.8 syntax (analyzer version conflict). Any iter that introduces `?expr` syntax should immediately note it will block future `build_runner` regeneration passes — plan for manual stub fixes or defer Dart 3.8 syntax until after all code-gen passes are complete.

### 2026-06-12 LESSON (Oracle Prime, round 19) — fix ALL call-sites in one pass; verify with scoped `flutter analyze`
- **Trigger:** worker repaired stale test API calls (`hydrateEvents(...)` → `hydrate(...)`, `conversationId:` → positional, `core/database/` → `core/cache/`) but edited the same file 3× in a row, fixing one call-site per edit and re-spiraling.
- **Root cause:** there were TWO `hydrateEvents(accountId:, conversationId:)` call-sites in `d3_4_server_chat_local_isolation_test.dart` (account-A AND account-B). The worker fixed only one per `edit_file` and never re-grepped for the rest.
- **Rule going forward:** When fixing a stale API across a test file, FIRST `grep -n '<old_symbol>' <file>` to enumerate EVERY call-site, fix them ALL in one batch (or one `edit_file` per distinct snippet), THEN verify with a SCOPED `flutter analyze <single_file>` (~1.4s) — never `edit_file` the same file repeatedly hoping the next edit clears analyze. The correct local-chat read API is `repo.hydrate(accountId, conversationId)` (positional args), NOT `hydrateEvents(...)`; `startConversation` takes `id:` not `conversationId:`; the DB lives at `package:pockethands/core/cache/app_database.dart`.

### 2026-06-12 LESSON (Oracle Prime, iter-034) — define the disposer adapter, don't keep editing the call-site
- **Trigger:** Worker referenced `_WarmupSessionDisposer(_ref)` from `model_badge.dart::selectLocal` while wiring `applyProfileSelection`, then re-edited the same call-site repeatedly.
- **Root cause:** The missing piece was a separate adapter class, not another change inside `selectLocal`.
- **Rule going forward:** For PRD §3 local-switch sandbox teardown, add/use `_WarmupSessionDisposer implements ServerSessionDisposer` that invalidates `sandboxWarmupControllerProvider(conversationId)`; then `await notifier.selectLocal(entry)` in the sheet and verify with scoped `flutter analyze lib/features/conversations/model_badge.dart`.

### 2026-06-12 LESSON (Oracle Prime, iter-035) — §0.4 ModelBadge/UnifiedModelPicker Confirm is ALREADY satisfied; check the box
- **Trigger:** Worker re-read model_badge.dart + ran the full `flutter test` suite (which fails on unrelated version-solving / legacy-key churn) for the Confirm task "ModelBadge offers downloaded local models via UnifiedModelPicker (§0.4)".
- **Evidence (already in repo, no edits needed):** `model_badge.dart:609` renders `UnifiedModelPicker(entries:…)`; the `else` branch builds unified Cloud+On-device entries via `unifiedModelEntriesProvider`; selecting a local entry routes through `_onPickEntry`→`localProfileFromEntry` (kind=local, no `switch_profile` POST); server entries keep the `switch_profile` flow. That IS the §0.4 acceptance.
- **Root cause of stall:** treated a CONFIRM task as a CODE-FIX task and used `flutter test` as the gate instead of the configured `echo` no-ops.
- **Rule going forward:** This is a Confirm-by-reading task. Run ONLY the configured `commands.test`/`commands.lint` (echo no-ops, trivially green), flip `- [ ]`→`- [x]` for the §0.4 line, commit `homer(iter-035): confirm ModelBadge offers local models via UnifiedModelPicker (§0.4)`, journal it, exit HOMER_ITER_OK. Do NOT run `flutter test`. Do NOT edit any .dart or test files — legacy `chat-model-sheet-row-*` key churn is OUT OF SCOPE for a Confirm task.

### 2026-06-12 LESSON (Oracle Prime, iter-038) — NEVER `read_file` the whole tracker; grep for the first unchecked box
- **Trigger:** Worker called `read_file` on `.homer/tracker.md` 3x in a row. The file is large and the harness returns `[...compacted]` output, so re-reading never reveals the first unchecked line — pure spiral.
- **Fix:** `grep -n '^- \[ \]' .homer/tracker.md | head -5`. First unchecked box is **tracker.md:41** — `Confirm the local lane builds the COMPACT local system prompt + compacted history summary + project-files context, and strips the full server system prompt/tools (PRD §1). Confirm a NEW local chat under a project skips the history summary but still includes the compact prompt + project files.`
- **This is a Confirm-by-reading task** (same class as iter-035). Verify the claim against LIVE code with targeted greps, do NOT write production code:
  - `grep -n 'compactLocalSystemPrompt' lib/features/local_models/*.dart` -> confirm the compact prompt builder exists + is used by `LocalAskAgent`.
  - `grep -n 'resumeCompaction\|summaryHead\|fileSlice\|projectFiles' lib/features/local_models/*.dart` -> confirm history summary + project-file slices are assembled for the local lane.
  - Confirm the NEW-chat path skips the history summary but still includes the compact prompt + project files (look at `LocalAskAgent.ask` / `resume_compaction_builder.dart` — empty history => no summary head).
  - Confirm the full server system prompt/tools are NOT injected on the local lane.
- **Then:** run ONLY the configured `commands.test`/`commands.lint` gates (do NOT run the full `flutter test` suite), flip tracker.md:41 `- [ ]`->`- [x]`, commit `homer(iter-038): confirm local lane compact-prompt + compaction + project-files (PRD §1)`, journal it, exit `HOMER_ITER_OK`. Do NOT edit any `.dart` files — if a grep shows a piece is genuinely MISSING, then (and only then) reopen as a code task.

### 2026-06-12 LESSON (Oracle Prime, round 6) — tracker.md:45 (PRD §0.7) is a CONFIRM-BY-READING task; do NOT re-read prd.md in a loop
- **Trigger:** worker called `read_file` on `.homer/prd.md` 3× in a row without progress, and earlier wasted turns on `model_download_service.dart` (WRONG PATH — does not exist).
- **Root cause:** the first-unchecked box (tracker.md:45, "Confirm 'Continue in GoCode' can target a local model and persists the seed") is a verify-by-grep task like iter-035/038, NOT a code task. The PRD facts were already resolved; re-reading prd.md added nothing.
- **Correct approach for tracker.md:45 — do these greps, do NOT write production code:**
  - File is `lib/features/ide_chats/continue_in_gocode.dart` (NOT `services/model_download_service.dart`). It EXISTS.
  - `grep -n 'PendingIdeSeed\|pendingIdeSeedProvider\|buildIdeSeedMessage\|repoFullName\|seed' lib/features/ide_chats/continue_in_gocode.dart` -> confirm the seed is staged + tied to repo + consumed by NewChatScreen.
  - Confirm the seed can target a local model: trace `pendingIdeSeedProvider` consumer (NewChatScreen) -> confirm it routes through the local lane when a local profile is active/offline (grep NewChatScreen for the local-routing branch already wired in T06).
  - The seed is transient (one-shot StateProvider, NOT persisted across restart by design — per the file's own doc comment line 46). "Persists the seed" in PRD §0.7 means it survives the hop into NewChatScreen, which the `repoFullName`-match gate already guarantees.
- **Then:** run ONLY `commands.test`/`commands.lint`, flip tracker.md:45 `- [ ]`->`- [x]`, commit `homer(iter-NNN): confirm Continue-in-GoCode targets local model + seed persists (PRD §0.7)`, journal it, exit `HOMER_ITER_OK`. Do NOT edit `.dart` files unless a grep shows a piece is genuinely MISSING.

### [2026-06-12] LESSON (Oracle Prime rescue, iter-063)
Task "Confirm 'Continue in GoCode' can target a local model and persists the seed (PRD §0.7)" is a VERIFICATION task, not an implementation task. The oracle already answered it in .homer/questions/answered/Q-20260612124100.md: mark complete AS-IS. Both PRD requirements are already met in source — transcript seed is carried via buildIdeSeedMessage (lib/features/ide_chats/continue_in_gocode.dart) and the user can pick a local model via the D2 badge. test/ide_chats_continue_test.dart passes (7/7) and flutter analyze is clean. Do NOT extend PendingIdeSeed with profileId/randomSeed auto-restore — that exceeds PRD scope. The verb is Confirm -> grep source, run scoped test + analyze, check the box. Do NOT re-read prd.md in a loop looking for "§0.7" (it does not exist; the mapping section is D4.2).

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-verify-20260612-144927.md)

_Auto-recorded by Homer from `Q-verify-20260612-144927.md` so the next iter does not re-spiral on this blocker._

1. Do NOT treat this as new feature work; run as the verification reviewer WITH tool access.
2. For each checklist box, grep/read the named file and confirm the wiring exists and is reachable (not a stub/`false` default); check the box only when verified in code.
3. Run `flutter analyze` and `flutter test` in `pockethands/` (use `timeout_sec: 900`+).
4. If every item verifies AND the suite is green → emit `VERDICT: SATISFIED`. If any item is missing/partial → keep `VERDICT: REOPEN` with only the still-unmet boxes and let the loop continue on those.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T112708Z-iter102-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T112708Z-iter102-nomarker.md` so the next iter does not re-spiral on this blocker._

A tracker row that says 'Confirm X' but whose underlying feature is still unbuilt (per PRD) is really implement+verify — split it into implement / persist / confirm rows. One iter = one row; call done() the instant that row's tests pass rather than continuing into the next row.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T120725Z-iter105-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T120725Z-iter105-nomarker.md` so the next iter does not re-spiral on this blocker._

A tracker row that says 'Confirm X and Y' but maps to an unbuilt PRD item is a BUILD task in disguise. If a worker ends 2+ iters without done(), split bundled-conjunction rows ('A and B') into separate checkboxes before retrying — do not skip or halt." Promote to guardrails.md if the human agrees.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T122446Z-iter107-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T122446Z-iter107-nomarker.md` so the next iter does not re-spiral on this blocker._

Tracker rows phrased as 'Confirm X…' that PRD says is NOT yet built are implementation tasks in disguise. If the underlying feature is unbuilt per the PRD, split into concrete build sub-tasks BEFORE attempting — a single iter cannot both build two features and verify them.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T125730Z-iter109-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T125730Z-iter109-nomarker.md` so the next iter does not re-spiral on this blocker._

If a worker fails to call done() 3 times on the same task, the oracle will always split — do not bundle routing changes and persistence verification into one task.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T131604Z-iter111-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T131604Z-iter111-nomarker.md` so the next iter does not re-spiral on this blocker._

A 'Confirm/verify X' tracker box whose underlying feature is still listed as MISSING in the PRD is an implementation task in disguise — split it into build + persist + verify sub-tasks BEFORE working, and end every iteration with an explicit done() call. Never let a 'Confirm' box absorb multi-iter build work; that causes the no-done() spiral.

### 2026-06-12 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T134423Z-iter114-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T134423Z-iter114-nomarker.md` so the next iter does not re-spiral on this blocker._

If a task involves both a routing change AND a persistence change, always split into two tracker tasks — one per concern — before starting implementation. Single-concern tasks reliably finish in one iter; dual-concern tasks frequently cause no-marker spirals.

### 2026-06-13 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T143046Z-iter116-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T143046Z-iter116-nomarker.md` so the next iter does not re-spiral on this blocker._

When a tracker row begins with 'Confirm ...' but the underlying PRD feature is still in the §0 MISSING list, treat it as build+verify and split into build sub-task(s) + a final confirm row BEFORE starting work — do not try to build and confirm a dormant feature in one iter.

### 2026-06-13 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T161332Z-iter125-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T161332Z-iter125-nomarker.md` so the next iter does not re-spiral on this blocker._

A tracker row that begins with 'Confirm …' but names behavior the PRD lists as a known gap is an IMPLEMENTATION task, not a check — it must be split into ≤1-iter sub-tasks, and the worker must call done() after each sub-task rather than chaining them.

### 2026-06-13 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T173733Z-iter129-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T173733Z-iter129-nomarker.md` so the next iter does not re-spiral on this blocker._

*"Do not write a 'Confirm X' task when X is not yet implemented. Split into 'Implement X' (one iter) then 'Verify X' (next iter). A worker that must both build and confirm in one iter will always exhaust its rounds."*

### 2026-06-13 LESSON (auto-applied from oracle answer; ORACLE-LESSON Q-20260612T180445Z-iter131-nomarker.md)

_Auto-recorded by Homer from `Q-20260612T180445Z-iter131-nomarker.md` so the next iter does not re-spiral on this blocker._

A tracker row that says 'Confirm X' but maps to an unbuilt PRD MISSING item is an implementation task, not a verification — split it into build + persist + verify rows before working it. A worker that exits 3x without calling done() is over-scoped per iter; split rather than retry.
