---
tags: [project-doc, pockethands, local-llm, offline, architecture]
date: 2026-06-12
status: complete
---
# Local-LLM Chat Wiring + Offline Continuation

## Summary

Wires on-device LLM inference (llama.cpp via `fcllama`) and offline continuation
into the PocketHands Flutter app. When the device is offline or the OpenHands
server is unreachable, users can chat with a downloaded local model, continue
server-backed conversations offline, and read cached IDE-sync transcripts.

---

## 1. Architecture Overview

### Chat lane resolution

```
deviceCapabilityProvider ──┐
modelManagerServiceProvider ──┤ → localModelEnabledProvider (bool)
Platform.isDesktop ──────────┘         ↓
                              resolveChatLane(selectedProfile, localEnabled)
                                  ├── ChatLane.local   (on-device)
                                  └── ChatLane.server  (OpenHands server)
```

### Local inference pipeline

```
compactLocalSystemPrompt(role, projectName)   [≤ 200 chars]
  ↓
resumeCompactionBuilder(recentMsgs, summaryHead, fileSlices)
  → recent 5 verbatim turns + summary head + ≤3 project file excerpts
  ↓ (skipped for new chats)
ReadOnlyToolRegistry(offlineRootPath)
  → tools: [read_file, list_directory, search_files]  — no writes/network
  ↓
LlamaCppInferenceEngine(modelPath)             [fcllama, host-safe]
  ↓
LocalAskAgent(engine, tools).ask(project, prompt)
  → AskResult {answer, toolTrace, iterations, stopReason}
  ↓
LocalChatRepository.appendTurn(user)
LocalChatRepository.appendTurn(assistant)
```

### New local chat routing

```
GoRouter /chat/new
  → resolveChatLane → ChatLane.local?
      YES: LocalChatRepository.startConversation(id: 'local:<uuid>', ...)
           pushNamed('/chat', extra: LocalConversation)
      NO:  _createServerConversation() [unchanged]
```

### Model-switch + sandbox teardown

```
ModelBadge → UnifiedModelPicker → tap local entry
  → applyProfileSelection(entry)
    → notifier.selectLocal(entry)           // persists LlmProfile choice
    → _WarmupSessionDisposer(_ref).dispose() // invalidates sandboxWarmupControllerProvider

Switch back to server:
  → applyProfileSelection(serverEntry)
    → POST /switch_profile
    → SandboxWarmupController.warmUp()      // re-warms sandbox
```

### IDE chat offline cache

```
external_ide_chat_screen.dart
  → IdeChatsCache drift table (stale-while-revalidate)
  → offline? render from cache (read-only, no compose box)
  → "Continue in GoCode" pill → if local model downloaded, seed local chat
```

---

## 2. Key Files

### Library

| File | Purpose |
|---|---|
| `lib/features/local_models/local_model_enabled_provider.dart` | `localModelEnabledProvider`: gate (device-capable + model downloaded + mobile) |
| `lib/features/local_models/llama_cpp_inference_engine.dart` | `LlamaCppInferenceEngine`: wraps fcllama; host-safe (returns unavailable off-device) |
| `lib/features/local_models/local_ask_agent.dart` | `LocalAskAgent`: runs inference loop + `compactLocalSystemPrompt` |
| `lib/features/local_models/resume_compaction_builder.dart` | `resumeCompactionBuilder`: recent verbatim + summary head + file slices |
| `lib/features/local_models/read_only_tool_registry.dart` | `ReadOnlyToolRegistry`: read_file / list_directory / search_files only |
| `lib/features/local_models/local_chat_repository.dart` | `LocalChatRepository`: startConversation / appendTurn / hydrate |
| `lib/features/local_models/local_chat_providers.dart` | Riverpod providers: dao, repo, homeConversations, selectedModelProfile |
| `lib/features/local_models/model_manager_service.dart` | `ModelManagerService.ggufFileFor(id)`: resolves on-disk gguf path |
| `lib/features/local_models/offline_files_policy.dart` | `OfflineFilesPolicy.offlineRootPath(...)`: canonical offline root |
| `lib/features/conversations/chat_screen.dart` | `_sendLocalTurn`, `_maybeWarmExistingChat` offline guard, model badge wiring |
| `lib/features/conversations/model_badge.dart` | `UnifiedModelPicker`, `selectLocal`, `_WarmupSessionDisposer` |
| `lib/features/conversations/app_router.dart` | `/chat/new` local-lane branch (startConversation + push) |
