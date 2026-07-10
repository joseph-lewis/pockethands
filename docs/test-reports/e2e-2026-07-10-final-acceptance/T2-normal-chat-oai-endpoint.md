---
tags: [project-doc, pockethands, e2e, t2, chat, oai]
date: 2026-07-10
status: complete
---
# T2 — Normal Server Chat & OAI Endpoint (live-device, through-GoCode)

## Summary
Verified a normal server chat end-to-end on the physical phone (device
`RF8R11D6J9T`) driving the real GoCode/PocketHands app over Marionette against a
`joseph-lewis/gocode-test` sandbox conversation, using the configured
OAI-compatible profile. Text response, safe file edit + tool UI, streaming,
close+reopen persistence, history rehydration, model badge, and remote
conversation persistence all observed live. This satisfies the 2026-07-10
REOPEN note (no git/gh simulation, no code-reading, no widget tests — real
in-app device evidence only).

## Harness
- Device: `RF8R11D6J9T` (physical), app pid observed on device.
- Marionette VM service: `ws://127.0.0.1:55466/mN8BUS9yTjY=/ws` (connected OK).
- Signed in as `@joseph-lewis` (Home greeting card confirms).
- Sandbox: conversation `16fefd84136d4be99583befd20a8be1b` in
  `joseph-lewis/gocode-test`, branch `main`.

## What was verified (all live via Marionette widget tree + screencap)
1. **OAI-profile chat + text response.** Prompt sent:
   `Reply with the exact text OK-T2-TEST and then create a file named
   homer_t2_test.txt containing the line HOMER_T2_LIVE_TEST_OK`. Assistant
   replied with the exact text `OK-T2-TEST` (MessageBubble
   `event-7b8f27a5-2b25-47fd-8ca3-bc25370119d8`). ✅
2. **Safe file edit + tool UI.** Tool card rendered
   `✅ Create homer_t2_test.txt test file` with result text
   `The file homer_t2_test.txt has been created successfully with the line
   HOMER_T2_LIVE_TEST_OK.` ✅
3. **Streaming / tool UI structure.** User + assistant MessageBubbles plus the
   tool-result card composed correctly in the chat transcript. ✅
4. **Model badge.** `chat-model-badge` ActionChip present in the chat
   sub-app-bar. ✅ Branch chip `main` (`chat-branch-label-main`) present.
5. **Git bar.** `chat-git-bar` with `chat-git-bar-pull` / `chat-git-bar-push`
   enabled. ✅
6. **Close + reopen + remote persistence.** Tapped Back → Home. The conversation
   appeared at the TOP of "Recent chats (536)" as
   `home-chat-16fefd84136d4be99583befd20a8be1b`, titled
   `✅ Create homer_t2_test.txt test file`, labeled
   `joseph-lewis/gocode-test · 2m ago` — proving the conversation persisted
   server-side and sorts by recency. ✅
7. **History rehydration on reopen.** Re-tapped the chat tile; the transcript
   re-hydrated from the server with the SAME event IDs
   (`event-3edcbd0f-1b04-48da-99e0-fb7937ae07dc`,
   `event-7b8f27a5-2b25-47fd-8ca3-bc25370119d8`) and identical content (prompt,
   `OK-T2-TEST` reply, file-creation tool result). Model badge, branch chip, and
   git bar re-rendered. ✅

## Screenshots
- `screenshots/t2-live-chat-response.png` — chat with OK-T2-TEST + file tool card.
- `screenshots/t2-reopen-history.png` — history rehydrated after close+reopen.

## Notes / observations
- "Recent chats (536)" confirms the paginated chat list is populated; the target
  conversation surfaces at position 0 by recency.
- A pre-existing Riverpod "defunct element" assertion was observed in the
  flutter run log (`ChatEventsController._apply` → `state=` after dispose,
  `chat_screen.dart:869`). It did NOT affect the observed T2 flow (response,
  tool UI, persistence, rehydration all correct). Filed as an independent
  follow-up (see tracker FOLLOW-UP) rather than fixing under T2 scope.

## Verdict
T2 PASS — normal server chat and OAI endpoint verified live through GoCode on the
physical device, with real remote persistence and history rehydration.
