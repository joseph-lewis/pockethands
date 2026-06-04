---
tags: [project-doc, openhandapp, chat, bugfix, frontend]
date: 2026-06-04
status: complete
---
# Chat "No messages yet" — v1 Agent-SDK Event Schema Parser Fix

## Summary
The in-app chat screen showed **"No messages yet — Waiting for the agent"** for
**every** conversation, even ones with a complete user→agent exchange that was
fully present server-side. Root cause: the client event parser only understood
an older wire shape (`kind: "message"`, flat `content`), but the real OpenHands
server emits the **v1 agent-SDK** schema (`kind: "MessageEvent"`/`"ActionEvent"`/
`"ObservationEvent"`, with chat text nested under `llm_message.content[]` and the
author in the top-level `source` field). So every event fell through to
`ConversationEventKind.unknown`, nothing was renderable, and the screen showed
its empty state.

This is why an earlier *server-side* E2E verification "passed" (the agent really
did create + commit + push a file) while the **app never displayed the chat** —
the backend roundtrip worked but the UI could not parse the events it fetched.

## What Changed
- **`lib/features/conversations/event.dart`**
  - `_kindFromJson` now accepts BOTH the legacy lowercase tokens (`message`,
    `action`, …) AND the v1 SDK PascalCase class names (`MessageEvent`,
    `ActionEvent`, `ObservationEvent`, `MetricsEvent`,
    `AgentStateChanged/AgentStateChangeEvent`).
  - Message parsing now reads the v1 nested shape: when `llm_message` is present,
    role comes from `llm_message.role` (falling back to `source`) and text/images
    from `llm_message.content[]`; otherwise it falls back to the legacy flat
    `role`/`content`/`message`/`text` fields. Fully backward-compatible.
  - Question-round detection (`_extractQuestionRound`) also scans
    `llm_message.content[]` so structured `pockethands.question.v1` rounds keep
    working under the new schema.
- **`test/conversation_event_v1_schema_test.dart`** (new) — regression tests
  using fixtures lifted verbatim from a live `/events/search` response: user +
  agent `MessageEvent` parsing, `ActionEvent`/`ObservationEvent` classification,
  a full mixed batch yielding exactly the two chat bubbles, and a legacy-shape
  backward-compat case.
- **`test/chat_screen_test.dart`** — repaired 4 PRE-EXISTING failures that were
  introduced earlier this session by the chat-title fix (commit `3240e21`), not
  by this change:
  - The stale `Chat conv-1` AppBar-title assertion → `Conversation conv-`.
  - Three poll-based tests hung on `pumpAndSettle` because a periodic poll timer
    is always pending; replaced with bounded `pump(Duration)` calls. The harness
    now also overrides `conversationTitleProvider` to resolve synchronously to the
    fallback label so tests don't depend on the `/app-conversations/search`
    round-trip.

## Architecture / Design Decisions
- **Accept both schemas rather than swap.** Some server builds may still speak
  the old shape; making the parser a superset is zero-risk and avoids a
  client/server lockstep deploy. The legacy path is exercised by a dedicated
  test so it can't silently rot.
- **No server change required.** The fix is entirely client-side — the server
  was already returning correct, complete data.

## Key Files
- `pockethands/lib/features/conversations/event.dart` — the parser.
- `pockethands/test/conversation_event_v1_schema_test.dart` — schema regression
  tests.
- `pockethands/test/chat_screen_test.dart` — repaired pre-existing failures.

## Testing / Verification
- `flutter analyze` — clean on all touched files.
- `flutter test` — `conversation_event_v1_schema_test` (5), `chat_screen_test`
  (33), `message_bubble_test`, `optimistic_ui_test` all green (52 total).
- **Live on emulator-5554 via Marionette (NOT just server-side this time):**
  re-opened the "✅ E2E Test File Commit and Push" conversation after a fresh
  `flutter run`. The chat now renders the full user prompt bubble AND the agent's
  markdown reply — bullet list, inline `code` spans (monospace), a fenced code
  block (`To https://github.com/... [new branch]`), and a tappable PR hyperlink.
  Screenshot captured during verification.

## Dependencies / Side Effects
- Any code path that renders conversation events benefits immediately
  (ChatScreen, deep-linked pushes, etc.). No API surface changed.
- The earlier "E2E verified server-side" doc
  (`E2E_AGENT_ROUNDTRIP_VERIFIED_2026-06-04.md`) is now superseded for the
  in-app-display claim: the UI genuinely renders the exchange as of this fix.
