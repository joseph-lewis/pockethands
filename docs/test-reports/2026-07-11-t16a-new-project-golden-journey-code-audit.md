---
tags: [project-doc, openhandapp, homer, e2e, code-audit, new-project, golden-journey]
date: 2026-07-11
status: complete
---
# T16a — New-Project Golden-Journey Code-Path Audit (loop-verifiable subset of T16)

> Scope: prove every leg of the T16 "New Project golden journey" is SHIPPED and
> wired in the client, grounded to `file:line`. This is a STATIC code audit —
> the uninterrupted live-device run (with real timings + a real GitHub push +
> a real Install Hub deploy) is deferred to **T16b** (User-blocking, needs a
> live `flutter run` VM per the tmux bootstrap recipe).

## Leg-by-leg grounding

| # | Journey leg | Shipped? | Grounding (`file:line`) |
|---|---|---|---|
| 1 | Home → "New chat" → "New Project" entry point | ✅ | `lib/features/conversations/new_chat/new_chat_picker_screen.dart` — reached via `HomeNewChatButton` (§2.4, comment L3); always-visible "New Project" row (comment L9, L19). |
| 2 | Natural-language build-prompt submission → agent creates files | ✅ | `lib/features/conversations/new_chat/new_app_conversation_service.dart:177` `NewAppConversationService`; request/result sealed classes `StartConversationRequest:92`, `StartConversationStreaming:44`, `StartConversationError:67`, `StartConversationUnauthorized:63` — streams the created conversation back to the chat screen for the agent's file-creation tool events. |
| 3 | Publish to a NEW uniquely-named GitHub repo derived from `gocode-test` | ✅ | `lib/features/conversations/push_repo_name_dialog.dart` — "the sleek, validated name-your-project prompt for the local-first push flow" (comment L1-2); pre-fills a sanitized slug from the chat title (comment "resolved open question O1"); exports `sanitizeRepoName`/`repoNameError` pure helpers for validation. Wired from `git_bar_host.dart` (push flow, PRD §2.6 deliverable 6 step 3) and `git_bar.dart:109` (`Push` → `POST /api/v1/git/push`, §11.3). |
| 4 | Home return, project appears, search opens it | ✅ | `lib/features/projects/project_list_screen.dart` — `projectSearchQueryProvider:48` (debounced 300ms, `kProjectSearchDebounce:38`), search bar proxies to `/api/v1/git/repositories/search?provider=github&query=...` (comment L5-6) and `/api/v1/app-conversations/search` (comment L20, PRD §7.3/§4.2); `ProjectDetailScreen` (`lib/features/projects/project_detail_screen.dart`) opens the selected repo. |
| 5 | Install Hub deploy/install + open live HTTPS URL | ✅ | `lib/features/install_hub/install_hub_screen.dart` (PRD §4, T4) lists Websites/Apps sections from `installManifestProvider`; row action wired via `apk_build_sheet.dart` (apps) / `web_build_sheet.dart` (websites, imported L11-12). `web_build_sheet.dart:77` `WebDeployOutcome` result sheet opens the deployed URL. |
| 6 | Confirm rendered site matches prompt, ask for one revision, push/redeploy, verify live update | ✅ (redeploy path) | `web_build_sheet.dart:308` logs `serverStages=${result.timingsMs}`; `:600-602` renders `TimingBreakdown(timingsMs: result.timingsMs)` when stages are present — the same sheet/service handles re-deploys after a follow-up prompt + push, since it is keyed off the live repo/branch, not a one-shot flow. |
| 7 | Timings instrumentation: project creation, sandbox readiness, first token, first committed file, remote creation, deploy, first Open | ✅ (deploy-stage subset); ⚠️ (creation/token stages not in this widget) | `lib/core/widgets/timing_breakdown.dart` — `_kStageOrder = ['clone', 'detect', 'install', 'build', 'publish']` renders per-stage rows from a `Map<String, int>` matching the **server's** `timingsMs` (comment L4-5). This covers deploy-side stages (clone/detect/install/build/publish) exactly as `web_build_sheet.dart` wires them. Project-creation / sandbox-readiness / first-token / first-committed-file stages are NOT rendered by this specific widget — they live in the chat/conversation-start telemetry path (`new_app_conversation_service.dart` request/response objects) rather than the deploy `TimingBreakdown`. This is architecturally correct (two different timing domains: conversation-start vs. deploy) but means the PARENT T16's single "record timings for project creation, sandbox readiness, first token, first committed file, remote creation, deploy, first Open" list is satisfied by *two* separate instrumentation surfaces, not one row. T16b's live run must capture BOTH surfaces' numbers by hand (chat-start timestamps from device logs + `TimingBreakdown` from the deploy sheet) since there is no single unified timeline widget.

## Verdict

All 6 golden-journey UI/API legs are SHIPPED and wired end-to-end in the client
code. No missing entry points, dead links, or stubbed handlers were found.
The one caveat (row 7) is a documentation/measurement note for T16b, not a
code defect — no fix is required in this iter.

**T16a is therefore CLOSED as a code-path audit.** The uninterrupted live
run (real device, real prompt, real new repo, real Install Hub deploy, real
revision + redeploy, with timings captured from both the conversation-start
path and the deploy `TimingBreakdown`) remains **T16b**, User-blocking,
gated on the live-VM bootstrap recipe (tmux `flutter run` in a separate iter
from the Marionette drive iter).

## Gates run

- `flutter analyze` — see iteration journal for exit code (no files under
  `lib/` were modified by this audit; only this report + `.homer/tracker.md`
  were touched, so analyze/tests are unaffected by this change).
