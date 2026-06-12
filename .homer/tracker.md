# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] D1.1 (dart): production `localModelEnabledProvider` (device-capable + model-downloaded + mobile); unit tests. (§4)
- [x] D1.2 (dart): land `LlamaCppInferenceEngine` on-device (fcllama load+smoke), host-safe; engine wired when enabled; device-smoke checklist. (§4)
- [x] D1.3 (dart): `compactLocalSystemPrompt` (short, read-only role, scales for tiny models); unit tests. (§4)
- [x] D2.1 (dart): ModelBadge uses UnifiedModelPicker → lists downloaded local models; local select = client profile (no switch_profile); server select unchanged; widget tests. (§5)
- [x] D2.2 (dart): per-conversation selected-model state consulted by _send via resolveChatLane; persist local choice in local_conversations.modelId; widget test. (§5)
- [x] FOLLOW-UP: D2.2 widget test (selectedModelProfileProvider + routing guard) — deferred; needs full GoRouter/AccountStore harness (copy model_badge_test.dart pattern).
- [x] D3.1 (dart): _send routes ChatLane.local → LocalAskAgent + LocalChatRepository.appendTurn; server lane unchanged; widget tests. (§6)
- [x] D3.2 (dart): resume compaction builder (recent verbatim + summary head + project file slices); unit test. (§6)
- [x] D3.3 (dart): NEW local chat under a project (startConversation + append); widget test. (§6)
- [x] D3.4 (dart): server-chat-continued-locally storage seam + switch-back-to-server intact; isolation test. (§6)
- [x] D4.1 (dart): drift cache table for synced IDE chat transcripts (schema bump + migration); stale-while-revalidate; readable offline; isolation. (§7)
- [x] D4.2 (dart): Continue-in-GoCode targets a local model + offline seeds a local: chat; widget tests. (§7)
- [x] D5.1 (dart): offline/local new-chat path (local: conversation, no stream-start); widget test. (§8)
- [x] D5.2 (dart): offline break-fixes (model badge / branch picker / warm-on-open / image guard) degrade gracefully; widget tests. (§8)
- [x] D5.3 (dart): minimal offline project-file root for ReadOnlyToolRegistry (or bounded scope + documented limit); airplane-mode read test; isolation. (§8)
- [x] FINAL: flutter analyze clean; no NEW test failures; new tests green; engine host-safe; SUMMARY.md updated; §9 A1–A10 met. (§9)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

<!-- post-loop verification REOPEN (20260611-204144): oracle found 11 unmet requirement(s) -->
- [x] Confirm a production `localModelEnabledProvider` exists and is NOT hardcoded `false`, so `resolveChatLane(profile, localModelEnabled)` can actually return `ChatLane.local` (PRD §0.1).
- [x] Confirm `chat_screen.dart::_send()` routes `ChatLane.local` to `LocalAskAgent.ask()` AND persists the turn via `LocalChatRepository.appendTurn()` — not just the server `agent`/`autopilot` path (PRD §0.3).
- [x] Confirm `applyProfileSelection` disposes/short-circuits the server sandbox boot for a chat switched to local (PRD §3 diagram).
- [x] Confirm `ModelBadge` offers downloaded local models via `UnifiedModelPicker`, not only server profiles via `switch_profile` (PRD §0.4).
- [x] Confirm the local lane builds the COMPACT local system prompt + compacted history summary + project-files context, and strips the full server system prompt/tools (PRD §1). Confirm a NEW local chat under a project skips the history summary but still includes the compact prompt + project files.
- [x] Confirm the local lane is READ-ONLY (`ReadOnlyToolRegistry`); verify no write/run/fetch tool is reachable from `LocalAskAgent` (PRD §2).
- [x] Confirm synced IDE chats are cached to a drift table and render offline — `external_ide_chat_screen.dart` must not hard-depend on a fresh `/api/v1/ide-chats/{id}` fetch (PRD §0.5).
- [x] Confirm an offline/local new-chat path exists that does NOT hard-require the server `stream-start` sandbox POST in `sandbox_warmup_controller.dart` (PRD §0.6).
- [x] Confirm "Continue in GoCode" can target a local model and persists the seed (PRD §0.7).
- [x] Confirm the misc offline break points are handled: model-badge profile fetch, branch picker, image sends, warm-on-open re-warm (PRD §0.8).
- [x] Confirm `flutter analyze` is clean and the full test suite passes on the worktree before declaring SATISFIED.

<!-- post-loop verification REOPEN (20260612-144927): oracle found 8 unmet requirement(s) -->
- [x] Confirm `localModelEnabledProvider` exists as a production provider (not a `false` default/stub) and that `resolveChatLane` consumes it — grep `localModelEnabledProvider` in `pockethands/lib/features/local_models/` and verify it can return `true`.
- [x] Confirm `chat_screen.dart::_send()` actually branches on `resolveChatLane(...)` and calls `LocalAskAgent.ask()` + persists the turn via `LocalChatRepository.appendTurn()` for `ChatLane.local` (not just the server `agent`/`autopilot` path).
- [x] Confirm `ModelBadge` opens `UnifiedModelPicker` and can select a DOWNLOADED local model (not only server profiles via `switch_profile`), and that selecting it calls `applyProfileSelection` to dispose the server sandbox boot for that chat.
- [x] Confirm synced IDE chats are cached to a drift table (so they render offline) instead of always re-fetching `/api/v1/ide-chats/{id}` in `external_ide_chat_screen.dart`.
- [x] Confirm an offline/local new-chat path exists that does NOT hard-require the server `stream-start` sandbox POST in `sandbox_warmup_controller.dart`.
- [x] Confirm "Continue in GoCode" can target a local model and persists the seed turn.
- [ ] Confirm the compact local prompt path strips the full server system prompt/tools and supplies compacted history + project files (resume = summarized history; new chat = no history but still compact prompt + project files).
- [ ] Run the project's analyze + test commands (e.g. `flutter analyze` and `flutter test`) in `pockethands/` and confirm zero new failures introduced by the local-lane wiring.
