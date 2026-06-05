# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] (T-L2a) Model catalog + device-capability check + drift local_models registry (NO networking): parse assets/local_models/catalog.json (id, name, url, size, min-RAM, tier, sha256); DeviceCapability check (total RAM + arm64) that filters/warns; drift table local_models(id PK, path, bytes, sha256, downloaded_at, status) + ModelManagerService register/list/delete-row. Unit tests: catalog parse, capability filter, DB CRUD.
- [x] (T-L2b) Download state machine + checksum + delete-to-reclaim (headless): streamed/chunked download with progress callbacks (percent + downloaded/total + speed + ETA), pause/resume (HTTP Range, else restart), cancel-cleans-partial, sha256 verify on completion (fail deletes partial + surfaces retry), delete-to-reclaim. Unit tests with a MOCKED chunked HTTP body covering progress/pause-resume/cancel-cleans-partial/checksum-fail-deletes-partial.
- [x] (T-L2c) Model Manager screen + offline-ask gate + dual-OS build verify: Settings → "On-device models" screen (per-model cards grouped by tier/company, size, min-RAM, Tools badge, live progress UI, available/downloading/verifying/downloaded/incompatible states, total disk usage, quality disclaimer). Wire "≥1 model downloaded ⇒ offline-ask available" flag. Widget tests for each screen state. THEN check the umbrella line too.
- [x] A recommended local model is downloadable in-app, with progress + checksum + delete, gated by a device-capability check. ≥1 model downloaded ⇒ offline ask available.
- [x] (T-L5a) LlmProfile.kind {server,local} + localModelId + hybrid routing decision (resolveChatLane) + dispose-server-session-on-switch-to-local hook (ServerSessionDisposer/applyProfileSelection) + LocalInferenceEngine interface (UnavailableLocalInferenceEngine default). Pure-Dart core, gated behind localModelEnabled (default OFF) so server flow is byte-for-byte unchanged. Unit tests: kind (de)serialization round-trip, routing decision matrix, dispose-on-local.
- [ ] (T-L5b) Native llama.cpp (GGUF) FFI binding = concrete LocalInferenceEngine (PRD T-L1, the make-or-break gate): arm64 iOS+Android, dual-OS debug+release build verify, fixture-GGUF single-token smoke. Device-build task.
- [ ] (T-L5c) LocalAskAgent tool-calling loop (PRD T-L4) over the read-only tool registry + unified model picker widget with 🟢Local/☁️Cloud badges + per-chat model badge; wire applyProfileSelection into chat_screen so a local selection actually routes on-device. Widget tests for the picker + badges.
- [x] (T-L5c1) LocalAskAgent tool-calling loop CORE (PRD §4.5/T-L4): bounded read-only loop over ReadOnlyToolRegistry (T-L3) + an extended LocalInferenceEngine.generateReply contract; refuses any non-registry (mutating/exec/network) tool structurally — never executes it; PathEscape/tool errors become tool-results; iteration + wall-clock caps. Pure-Dart, additive, fake-engine integration-tested (no native T-L5b). Self-chunked from T-L5c (the unified picker UI + per-chat badge + chat_screen on-device wiring remain in T-L5c, blocked on native T-L5b).
- [x] (T-L5c2) Unified model picker WIDGET + 🟢Local/☁️Cloud lane badges + per-chat lane badge (PRD T-L5): downloaded local models + cloud profiles in ONE grouped selector, each badged; selecting a local entry binds a `local` LlmProfile (kind=local, localModelId set); LaneBadge reflects a chat's lane. Pure presentation (no Riverpod/drift/network/native), additive, widget-tested. Self-chunked from T-L5c — the chat_screen on-device ROUTING wiring (applyProfileSelection) stays in T-L5c, blocked on native T-L5b.
- [ ] Selecting a local model for a chat routes inference on-device (~1s warm spin-up) and disposes any server session boot for that chat; non-local chats are byte-for-byte unchanged.
- [x] The local engine is provably READ-ONLY (no mutating tool exists; path escapes rejected) — asserted by tests.
- [x] (T-L7a) Per-project offline files FOUNDATION (pure-Dart, no I/O/network): OfflineFilesPolicy selection — skip binaries (extension list) + .gitignore-style dir excludes + per-file size cap + total file/byte caps; account-namespaced root builder `…/offline/<account>/<repo>` (sanitizes `github:` colon, rejects `..`/empty). Unit tests: includes/excludes, all caps, binary NUL-sniff, account namespacing + traversal rejection.
- [x] (T-L7b) Per-project offline files PERSISTENCE: drift `offline_projects(account_id, repo_key PK, root_path, file_count, bytes, synced_at, status)` table + account-scoped DAO (red-on-leak isolation test) + OfflineFilesService that materializes an OfflineSelection to disk under the namespaced root and records the row. Unit/DAO tests with a MOCKED file source (no live network).
- [ ] (T-L7c) Per-project "Make available offline" toggle UI (Project screen) wired to OfflineFilesService; refresh-while-online; evict on toggle-off / LRU cap; integration: T-L3 read-only tools grep/read over the materialized root. Widget tests for the toggle states. THEN check the umbrella line too.
- [x] (T-L7c1) Per-project "Make available offline" toggle UI (Project screen) + Riverpod wiring (OfflineProjectsDao/OfflineFilesService providers, account-scoped offline-row read) + evict-on-toggle-off + read-only-tools integration over a materialized root. Widget tests for the toggle states. (Self-chunked from T-L7c per the oracle's T-L2 chunking precedent — the production repo-file DOWNLOAD source does not exist yet, see T-L7c2.)
- [ ] (T-L7c2) Production OfflineFileSource over the repo-file API (file listing + per-file byte fetch) + wire the toggle's enable/download path + refresh-while-online re-pull + LRU-cap eviction. THEN check (T-L7c) + the umbrella line. (git_ops_api.dart has NO file-tree/content endpoint — needs a new source; offlineFileSourceProvider is a SHIM until then.)
- [ ] A per-project "Make available offline" toggle downloads that repo's text files into an account-namespaced root the model greps/reads.
- [ ] In airplane mode: pick project → start local chat → ask → grounded answer, end to end.
- [ ] Local chats persist on-device, appear seamlessly in the chat list (with an "On-device" chip), hydrate on reopen, and NEVER sync to the server.
- [x] (T-L6a) Local-chat persistence FOUNDATION (PRD §4.7): account-scoped drift `local_conversations` + `local_events` tables that PARALLEL the cache tables (never-synced) + `LocalChatRepository` (`local:` id prefix, persist/append-turn/hydrate-by-seq/list/delete, NO Dio/GitOps/outbox coupling) — schema v4→v5 idempotent migration + account/seq indexes + DAOs. Unit tests: id normalization, persist+hydrate seq-order, list ordering, delete cascade, red-on-leak account isolation (both tables), structural never-sync (a local conversation is invisible to ConversationsDao). Pure-Dart/drift, additive, server flow untouched. Self-chunked from the "Local chats persist on-device…" DoD — the chat-list UI union + "On-device" chip + open-into-local-lane wiring stay in T-L6b.
- [ ] (T-L6b) Local-chat list integration: union `local_conversations` into the chat-list provider/repository with a small "On-device" chip + open a `local:`-prefixed conversation into the local lane (hydrate transcript on reopen). Widget tests for the chip + hydrate. THEN check the "Local chats persist on-device…" DoD umbrella line. (Touches the shared chat-list surface; non-local chats must stay byte-for-byte unchanged.)
- [ ] Two accounts on one device never see each other's local chats / offline files.
- [ ] Lazy load + unload-under-pressure; no background autonomous runs; foreground- only inference.
- [ ] `flutter analyze` clean; all unit/widget/integration tests green; Sentinel pass; builds succeed on iOS + Android (debug + release).
- [x] FOLLOW-UP (T-L2c): re-enable the 2 Model Manager screen widget tests (currently skip:true — deadlock under pumpWidget) in test/features/local_models/model_manager_screen_test.dart:106,145.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
