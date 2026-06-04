---
tags: [project-doc, pockethands, chat, sandbox, ide-link, frontend]
date: 2026-06-05
status: complete
---
# Editable / Continuable Chats — Reaped-Sandbox Recovery + Continue-in-GoCode

## Summary

Makes chats **continuable** instead of dead-ending or being read-only. Two
distinct problems were solved:

1. **Reaped-sandbox recovery (native GoCode chats).** Opening an old chat now
   proactively re-warms its sandbox, and a send into a reaped (idle-deleted)
   sandbox now offers a one-tap **"Restart & continue"** instead of a dead-end
   "Sandbox not found" snackbar.
2. **Continue-in-GoCode (imported IDE chats).** Read-only chats synced from
   Cursor / Claude / OpenCode get a **"Continue in GoCode"** button that promotes
   the transcript into a *new, live, editable* GoCode conversation (own sandbox,
   full composer/voice/image) seeded with the transcript as context.

## The three user questions, answered

### Q1: "Reopen an old chat and keep chatting — is this how it works?"

**It wasn't; now it is.** The server's TTL reaper (`sandbox_reaper.py`, ON by
default) fully deletes any sandbox idle > ~30 min (container **and** workspace
volume). Chat *history* survives, but the live sandbox is gone. Previously,
opening an old chat did nothing to revive it, and the first send dead-ended.

**Fix:**
- **Warm-on-open:** `ChatScreen.initState` → `_maybeWarmExistingChat()` resolves
  the conversation's repo (via `conversationRepoIdentityProvider`) and kicks the
  idempotent `SandboxWarmupController` so the sandbox is hot by the time you
  type. Skipped for brand-new chats (their warmup is already driven by the
  new-chat handoff).
- **Reaped recovery on send:** a new `SendMessageService.isSandboxNotFoundError`
  matcher detects the reaped error; the composer shows `kReapedSandboxMessage`
  with a **"Restart & continue"** action that re-warms a fresh sandbox and
  re-sends the held text in one tap.

**Caveat (honest):** a re-warmed sandbox is *fresh* — it re-clones the repo and
replays the full chat history into the agent's context (so the agent is
self-aware of the conversation), but any *uncommitted scratch files* from the
old sandbox are gone (they were never committed). For the push-after-every-chat
workflow this is a non-issue. Idle-retire stays at the server default (~30 min);
the user chose to keep that.

### Q2: "Imported IDE chats are read-only — make them editable/resumable?"

**True 'resume' of an IDE chat is impossible** (documented in
`FUTURE_PRD_IDE_CHAT_LINK.md`): an imported chat is JUST transcript text on the
server (`external_transcripts` table) — there is NO live Cursor/Claude/OpenCode
sandbox to wake, and a server agent would have none of the IDE's local state
(open files, the IDE's own model/tools).

**What we built instead — "Continue in GoCode":** a button on the read-only
viewer that promotes the transcript into a **NEW, live, editable GoCode chat**:
- User taps "Continue in GoCode" → picks which repo to run against (the imported
  chat's `workspace_path` is just a string from another machine; it has no repo
  the server can clone).
- The transcript is built into a seed first-message (`buildIdeSeedMessage`,
  role-tagged, truncated from the front keeping the latest exchange) and staged
  via `pendingIdeSeedProvider` (a **repo-targeted** one-shot — only the matching
  repo's NewChatScreen consumes it).
- The existing new-chat flow boots a **real sandbox** with a full composer
  (voice/image/typing while warming). The agent gets the transcript as context.

This needs **zero server redeploy** — it reuses the already-deployed new-chat
flow. The read-only viewer stays read-only (it's a faithful archive); the button
hands off to the live chat screen.

### Q3: "Do chats sync/update in place between GoCode and Cursor?"

**Partly:**
- **Cursor → Cursor** (same IDE re-syncing the same session): **upserts the same
  chat**, keyed by `external_chat_id = hash(source, workspace_path,
  ide_session_id)`. Re-syncing updates the row in place (verified live earlier).
- **GoCode ↔ Cursor merging into ONE thread: no, and by design.** A GoCode-native
  conversation and a Cursor-imported transcript are **separate identity spaces**
  (different tables, different id schemes). "Continue in GoCode" creates a *new*
  GoCode chat seeded from the transcript — it does not retro-merge into the
  Cursor row. And GoCode → Cursor (injecting a phone chat back into Cursor's UI)
  is flatly impossible (Cursor's private local store, no inject API).

## What Changed

- `send_message_service.dart`: + `isSandboxNotFoundError` matcher (reaped vs
  paused).
- `chat_screen.dart`: + `_maybeWarmExistingChat` (warm-on-open), +
  `kReapedSandboxMessage`, + `ComposerState.isReaped`, + `restartAndContinue()`
  (re-warm + re-send), + reaped "Restart & continue" snackbar action, + debug
  breadcrumbs.
- `continue_in_gocode.dart` (NEW): `PendingIdeSeed`, `pendingIdeSeedProvider`,
  `buildIdeSeedMessage`.
- `external_ide_chat_screen.dart`: + "Continue in GoCode" button +
  `_RepoPickerSheet`.
- `new_chat_screen.dart`: + optional `initialMessage` + consumes the
  repo-matched `pendingIdeSeedProvider`.
- Tests: 5 `isSandboxNotFoundError` unit + 1 reaped-snackbar widget + 4
  `buildIdeSeedMessage` unit.

## Sentinel

`pass_with_warnings` (no blockers). Hardened the seed to be repo-targeted
(was a global one-shot that could be consumed by the wrong NewChatScreen) and
added diagnostic breadcrumbs to the warm/recovery paths. The "old internal chats
still read-only" finding was a false positive (native chats were never
read-only).

## Future

- Per-finding paywall gate on "Continue in GoCode" (currently beta-open, same as
  the IDE-chat link feature).
- Optional: a dedicated server `promote` endpoint if we ever want the seeded
  chat to skip the repo-pick step by matching `workspace_path` to a known repo.
