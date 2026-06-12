---
tags: [project-doc, OpenHandApp, local-llm, offline, architecture]
date: 2026-06-12
status: complete
---
# Local LLM Offline Support

## Summary

Adds first-class support for running conversations against locally-hosted LLMs
(Ollama, LM Studio, llama.cpp) with full offline resilience: messages queued
when connectivity is unavailable are dispatched automatically when it is
restored. Users can save named LLM profiles and switch between them without
reconfiguring each session.

## What Changed

- **Discovery service** — probes three backends at startup; surfaces results via Riverpod.
- **Models** — `DiscoveredLlm`, `LlmBackend` enum, `LlmProfile` with JSON round-trip.
- **Chat service** — streams tokens from Ollama or OpenAI-compat endpoints; queues offline.
- **Drift tables** — `IdeChatCaches`, `OfflineChatQueue`, `LocalConversations` in `AppDatabase`.
- **Screens** — `LocalModelsScreen` (list + scan FAB), `LocalChatScreen` (streaming chat),
  `LlmSettingsScreen` (CRUD profiles).
- **Navigation** — "Local Models" tab in bottom nav; settings icon → `LlmSettingsScreen`;
  model tap → `LocalChatScreen`.
- **Badge widget** — `ModelBadgeWidget` / `ModelBadgeController` for colour-coded backend chips.

## Architecture / Design Decisions

### Discovery

`LocalLlmDiscovery` fires sequential HTTP GET requests (3 s timeout each):

| Backend | URL | Response shape |
|---|---|---|
| Ollama | `http://localhost:11434/api/tags` | `{"models": [{"name": "…"}]}` |
| LM Studio | `http://localhost:1234/v1/models` | `{"data": [{"id": "…"}]}` |
| llama.cpp | `http://localhost:8080/v1/models` | same as LM Studio |

Unreachable backends are silently skipped. The injected `http.Client` allows full
unit-test mocking without network I/O.

### Streaming chat

`OfflineLlmChatService.sendMessage` returns a `Stream<String>` of response tokens.

- **Ollama**: newline-delimited JSON objects, each with `"response"` field; stream ends when
  `"done": true`.
- **LM Studio / llama.cpp**: SSE lines (`data: …`); stream ends on `data: [DONE]`.

When `isOnline == false`, the message is inserted into `OfflineChatQueue` (Drift table) and
`Stream.value('[queued]')` is returned immediately. Call `dispatchQueue()` on reconnect to
drain the queue.

### Offline queue

`OfflineChatQueueDao` (in `AppDatabase`) stores `(id, conversationId, modelEndpoint,
modelName, messageContent, createdAt)`. `dispatchQueue()` iterates pending rows, calls
`sendMessage` (now online), drains the stream, then deletes the row. On failure the row stays
for the next attempt — no exponential backoff in v1.

### Profile persistence

`LlmProfileService` stores a JSON list under the SharedPreferences key `"llm_profiles"`.
`load()` must be called once at app start (or before first use). All mutations call `save()`
immediately. The `LlmProfile` model is pure Dart with `fromJson`/`toJson`.

## Key Files

| File | Purpose |
|---|---|
| `lib/features/local_models/local_llm_discovery.dart` | HTTP probing, returns `List<DiscoveredLlm>` |
| `lib/features/local_models/local_llm_provider.dart` | Riverpod `AsyncNotifier` wrapping discovery |
| `lib/features/local_models/offline_llm_chat_service.dart` | Streaming chat + offline queue dispatch |
| `lib/features/local_models/llm_profile_service.dart` | SharedPreferences CRUD for `LlmProfile` |
| `lib/features/local_models/model_badge_widget.dart` | Coloured backend chip + controller interface |
| `lib/features/local_models/local_models_screen.dart` | List screen with scan FAB |
| `lib/features/local_models/local_chat_screen.dart` | Streaming chat UI |
| `lib/features/local_models/llm_settings_screen.dart` | Profile add/edit/delete UI |
| `lib/models/discovered_llm.dart` | Value object: name, endpoint, backend |
| `lib/models/llm_backend.dart` | `LlmBackend` enum (ollama, lmstudio, llamacpp) |
| `lib/models/llm_profile.dart` | `LlmProfile` with JSON serialisation |
| `lib/core/cache/app_database.dart` | Drift DB: `IdeChatCaches`, `OfflineChatQueue`, `LocalConversations` |

## How to Add a New Backend

1. Add a value to `LlmBackend` in `lib/models/llm_backend.dart`.
2. Add a probe entry to `_backends` in `local_llm_discovery.dart` with the correct
   `endpoint`, `path`, and `_extractModels` branch if the response shape differs.
3. In `offline_llm_chat_service.dart`, add a branch in `sendMessage` (or reuse
   `_streamOpenAiCompat` if the backend is OpenAI-compatible).
4. Add a colour mapping in `ModelBadgeWidget` for the new enum value.
5. Add tests in `test/local_llm_test.dart` and `test/features/local_models/`.

## Testing / Verification

All gates run against these files:

```
flutter test test/local_llm_test.dart \
             test/features/local_models/ \
             test/features/conversations/offline_breakfix_test.dart \
             test/features/conversations/d33_new_local_chat_test.dart
```

Key test files:

| Test file | What it covers |
|---|---|
| `test/local_llm_test.dart` | `LocalLlmDiscovery` probes all three backends |
| `test/features/local_models/ide_chat_cache_test.dart` | `IdeChatCacheDao` insert/fetch/upsert |
| `test/features/local_models/llm_profile_service_test.dart` | `LlmProfileService` CRUD |
| `test/features/local_models/offline_llm_chat_service_test.dart` | Online send + offline queuing |
| `test/features/local_models/local_chat_screen_test.dart` | Widget: empty state, sent msg, response |
| `test/features/local_models/llm_settings_screen_test.dart` | Widget: empty state, add, delete |
| `test/features/local_models/integration_smoke_test.dart` | SharedPrefs round-trip + mock HTTP |
| `test/features/conversations/offline_breakfix_test.dart` | `ModelBadgeController` implementations |
| `test/features/conversations/d33_new_local_chat_test.dart` | `LocalConversationsDao` in-memory |

## Dependencies / Side Effects

- Requires `http` package (already in `pubspec.yaml`).
- Requires `shared_preferences` package (already in `pubspec.yaml`).
- Requires `drift` + `drift_flutter` (already in `pubspec.yaml`).
- `AppDatabase` schema change adds three new tables — existing installs will have these
  tables auto-created by Drift on first open (no migration needed for new installs; if
  rolling back, delete and recreate the DB or write a Drift migration).
- `OfflineLlmChatService` accepts an injected `AppDatabase` — callers must pass the
  singleton from the Riverpod provider, not construct a new one.
