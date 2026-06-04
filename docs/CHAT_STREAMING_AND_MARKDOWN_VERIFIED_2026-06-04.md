---
tags: [project-doc, openhandapp, chat, markdown, streaming, e2e]
date: 2026-06-04
status: complete
---
# In-App Chat: Live Streaming + Full Markdown Rendering — Verified On Device

## Summary
Verified end-to-end, on the Android emulator, that PocketHands chat (1) renders
the full markdown feature set the agent can emit and (2) streams the agent's
reply into the chat live (no hot-reload / no reopen). Also fixed the Issue-9
branch chip regression and verified the earlier E2E git push really landed.

This closes the user's three follow-up doubts after the parser fix:
- "MD formatting was light — test tables/strikethrough/blockquotes/etc." → done.
- "You only loaded the convo via hot-reload + click — does live streaming
  actually work?" → yes, proven with a fresh message sent from the device.
- "Did the git push really land in my repo?" → yes, confirmed via GitHub API.

## What was verified (live, on `emulator-5554`)

### 1. Git push really landed (GitHub API)
- File `GOCODE_E2E_TEST.md` exists in `joseph-lewis/gocode-sync`.
- Branch: `openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ`.
- Commit `ee08963f1` — message "test: GOCODE_E2E_TEST.md from PocketHands E2E".
- Content exactly: `E2E test from PocketHands app on 2026-06-04`.

### 2. Full markdown rendering (live chat `b5f65836…`)
Asked the agent to emit a markdown showcase (no file edits). The app rendered
ALL of the following correctly:
- `#`/`##`/`###` headers with **distinct font sizes** per level.
- **bold**, *italic*, ~~strikethrough~~, `inline code`.
- Ordered (numbered) list with a correctly-indented **nested bullet sublist**.
- Blockquote (left-accent, tinted background).
- Fenced **python code block** (monospace, indentation preserved).
- A **3-column × 2-row table** with borders + bold header row.
- A hyperlink (`[example.com](https://example.com)`), underlined + tappable.

### 3. Live streaming (same chat, live sandbox)
- Sent a NEW message from the device composer: "reply with a single sentence
  containing one bold word and one link to github.com".
- The agent's reply **streamed into the chat live** — no hot-reload, no reopen —
  and rendered with **bold** + a **GitHub** hyperlink.
- This was a genuine round-trip into a READY sandbox driven from the app UI.

## Issue 9 (branch chip) — FIXED + verified
The chat app-bar "current" branch chip used to deep-link to **Notify Settings**
whenever auto-push was OFF — which read as "the branch button is broken / opens
the wrong page". Two fixes:

1. **Always open the branch picker** (`chat_branch_chip.dart`): tapping the chip
   now always opens the branch-picker bottom sheet. The auto-push state is shown
   as a banner inside the sheet, with a "Notify settings" shortcut button for
   users who actually want to configure auto-push.
2. **Parse the `items` envelope** (`git_branches_service.dart`): the deployed
   `/git/branches/search` returns `{"items":[{"name":…}], "next_page_id":…}`,
   which the client parser didn't handle (it only knew bare arrays and
   `{"branches":[…]}`). So the list always came back empty and the picker showed
   only the free-text fallback. Now `items` is parsed too.

Verified live: tapping the chip opened the picker and listed the repo's real
branches — `master` and `openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ`.

Commit: `a88f924`. Tests: `git_branches_service_test.dart` (6 new, locks in
`items` parsing + status mapping) and updated `chat_branch_chip_test.dart`
(GoRouter harness for the in-sheet deep-link; OFF state now opens picker).

## Known UX gap (NOT yet fixed) — reaped-sandbox dead-end
Sending into a conversation whose sandbox was **reaped** (idle one-shot runs are
cleaned up server-side) shows a dead-end snackbar:
`Sandbox not found for conversation <id>`. The message stays in the composer
with no recovery action.

- The app DOES already recover from a **paused** sandbox (friendly
  `kPausedSandboxMessage` + inline "Resume" SnackBar action, `chat_screen.dart`).
- But the **reaped/"not found"** case falls through to the generic verbatim
  error with no action. A reaped sandbox can't be `resume`d — it must be
  re-created (re-warmed), so this needs a distinct "Restart sandbox / continue
  this chat" recovery path, not the existing resume path.

Recommended fix (tracked, not done here): detect the "sandbox not found" /
404 send error, swap in a friendly message ("This chat's workspace went to
sleep — tap Continue to wake it up"), and wire a recovery action that
re-initialises the conversation's sandbox (same lifecycle the new-chat
optimistic-open flow uses) before re-sending the queued composer text.

## Key files
- `pockethands/lib/features/conversations/chat_branch_chip.dart`
- `pockethands/lib/features/conversations/git_branches_service.dart`
- `pockethands/lib/features/conversations/chat_screen.dart` (branch chip wiring)
- `pockethands/test/features/conversations/git_branches_service_test.dart` (new)
- `pockethands/test/features/conversations/chat_branch_chip_test.dart`

## Test infra notes (for next session)
- Marionette MCP hangs on `connect` after repeated hot-reloads (stale VM-service
  socket, no connect timeout). Fix: restart the `marionette` MCP from Cursor
  Settings → MCP, then reconnect to the live URI. After a restart it may
  re-register as `project-0-OpenHandApp-marionette` instead of `user-marionette`.
- adb taps: the emulator is **1080×2400** but screenshots render ~461×1024.
  Multiply screenshot coords by ~2.34 to get device tap coords, or taps land in
  the wrong place (this caused earlier "taps not landing" confusion).
- Live VM service this session: `ws://127.0.0.1:51893/g8owcBU_4uY=/ws`.
