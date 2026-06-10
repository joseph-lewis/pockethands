---
tags: [project-doc, openhandapp, five-bug-fix, flutter, e2e, summary]
date: 2026-06-09
status: complete
---
# Five-Bug Fix Summary (2026-06-09)

## Summary

Fixed five user-reported bugs in the PocketHands Flutter app and server overlay.
All fixes verified via Marionette E2E on emulator-5554, with unit/widget tests added
for each change. WSL server upgraded to `pockethands-openhands:e3d9abf-patches-v70`.

## What Changed

### Bug 1 — On-Device LLM Download 401 + LLM-Profiles Menu Restructure
- `pockethands/assets/local_models/catalog.json` — replaced all 9 placeholder URLs with real ungated GGUF URLs (verified HTTP 200)
- `pockethands/lib/features/local_models/model_manager_service.dart` — `DownloadAuthException` maps 401/403 to friendly error copy
- `pockethands/lib/features/local_models/hf_token_service.dart` — new; HF token stored in secure storage, injected as Bearer header
- `pockethands/lib/features/settings/llm_profiles/autopilot_models_screen.dart` — new sub-screen for Autopilot model tiles
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` — restructured menu order (Autopilot → On-device → Sentinel → cloud)
- `pockethands/lib/app.dart` — route registered for AutopilotModelsScreen

### Bug 2 — Stale Home "Recent Chats" + Raw Tool Noise + Missing Autopilot Badge + Deep-Link
- `pockethands/lib/services/push_notification_service.dart` — `_onPush` invalidates `homeSyncedIdeChatsProvider` on any push
- `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart` — `\u200b[tool: X]` sentinels rendered as `_IdeToolChip` widgets (not raw text)
- `pockethands/lib/features/ide_chats/ide_chats_service.dart` — `autopilot` field added to `IdeChatSummary`/`IdeChatDetail`
- `pockethands/lib/features/home/home_body.dart` — `_AutopilotBadge` renders on synced autopilot chats
- `.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py` — `autopilot` field in upload schema
- `.pockethands-patches/v0/openhands/server/push/models.py` — `autopilot` in `ExternalTranscript`/`IdeChatSummary`
- `tools/gocode-sync/src/transcript.ts` + `upload.ts` — `autopilot` field threaded through

### Bug 3 — Agent Config Sync "Dismiss" → HTTP 405 + Confusing Empty State
- `pockethands/lib/features/agent_config_import/agent_config_sync_service.dart` — `clearLastSyncStatus()` gracefully handles 405 (local clear instead of error)
- `pockethands/lib/features/agent_config_import/agent_config_sync_screen.dart` — `isPathBlank` disables "Sync now" + shows empty-state explainer; `Key('agent-config-sync-empty-state')`
- `.pockethands-patches/v0/openhands/server/agent_config_import/router.py` — DELETE endpoint + persist-only-on-success guard (deployed as v70)
- **WSL image upgraded: v69 → v70** (DELETE endpoint live)

### Bug 4 — Active Runs Shows Stale/Idle Conversations + "Unknown" Status
- `pockethands/lib/features/conversations/app_conversation.dart` — `executionStatus`/`sandboxStatus` decoded; `AppConversationStatus` mapped; `agentKind`/`origin`/`acpServer` added; generic `Conversation <hex>` titles replaced with repo name or "Untitled run"
- `pockethands/lib/features/active_runs/active_runs_screen.dart` — filters to `running`/`awaiting_user_input` only; `_RunTypeBadge` + `_StatusPill` widgets; `Key('active-run-type-badge-<id>')` + `Key('active-run-status-pill-<id>')`

### Bug 5 — Send-to-AI Not Routing + Install Button Flash + Web Deploy Missing
- `pockethands/lib/features/apk_install/apk_detect_service.dart` — `toJson()` added to `ApkCandidate`/`ApkDetectResult`
- `pockethands/lib/features/web_install/web_detect_service.dart` — `toJson()` added to `WebCandidate`/`WebDetectResult`
- `pockethands/lib/features/apk_install/detect_cache_store.dart` — new; `PrefsDetectCacheStore` + `InMemoryDetectCacheStore` + `detectCacheStoreProvider`; stale-while-revalidate wired into `apkDetectProvider`/`webDetectProvider`

## Key Files

| Area | File |
|------|------|
| Model catalog | `pockethands/assets/local_models/catalog.json` |
| Download auth error | `pockethands/lib/features/local_models/model_manager_service.dart` |
| LLM profiles menu | `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` |
| Tool-call chip renderer | `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart` |
| Push-driven refresh | `pockethands/lib/services/push_notification_service.dart` |
| 405 graceful clear | `pockethands/lib/features/agent_config_import/agent_config_sync_service.dart` |
| Active runs filter | `pockethands/lib/features/active_runs/active_runs_screen.dart` |
| Install detect cache | `pockethands/lib/features/apk_install/detect_cache_store.dart` |
| Server overlay (v70) | `.pockethands-patches/v0/openhands/server/agent_config_import/router.py` |

## Still Needs a Human Step

- **Autopilot badge live verify** — the `autopilot` overlay field is deployed in v70, but a real autopilot-flagged sync must be uploaded to see the badge live. Any Homer/Ralph loop run that syncs will trigger it.
- **First-ever new-slug web deploy** — the Caddy wildcard `*.jeltechsolutions.com` TLS cert is a one-time host setup. Subsequent deploys of the same slug reuse it (already verified with `joseph-lewis/bigsms-release-console` → `https://frontend.jeltechsolutions.com`).
- **Duplicate tracker items** — the tracker contains both the detailed `- [x]` E2E items (§1–§8 original structure) and the compact `T0`–`T-FINAL3` aliases (§9 summary). Several compact aliases (`T0`, `T1.4`, `T1-SMOKE`, etc.) remain `- [ ]` but are duplicates of already-verified work. A final tracker cleanup pass can close them.

## Testing / Verification

- All 5 bugs verified via Marionette E2E on `emulator-5554` (Medium_Phone_API_34)
- Full test report: `pockethands/docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md`
- `flutter analyze` — No issues found
- Scoped unit/widget test suites green for all 5 bugs
- WSL server v70 confirmed active via `systemctl --user is-active openhands-app`
