---
tags: [project-doc, pockethands, frontend, ux, ide-chats, new-chat]
date: 2026-06-17
status: complete
---
# Continue-in-GoCode auto-resolves the repo + new chats skip the launcher page

## Summary
Two GoCode UX fixes the user asked for (again): (1) "Continue in GoCode" now
**auto-proceeds** with the synced chat's own repo instead of always popping the
"Continue in which project?" picker, and (2) starting a new chat (the
project-detail FAB **and** Continue-in-GoCode) now jumps **straight into the live
ChatScreen** — no middle-man "Start new chat" launcher page. Branch defaults to
the repo default ("main") / the conversation's captured branch.

## Root cause (why the picker kept showing)
The server already stores and returns `repo_label` / `git_provider` / `branch` /
`synced=1` on every synced IDE transcript (verified live: `external_transcripts`
in WSL `push.db` had 509 rows fully populated, e.g.
`stakksoftware/shopify-stakk-tracking · github · main · synced=1`). So the data
was never the problem.

The picker appeared because the old `_findRepoByLabel` did an **exact
`fullName == repoLabel`** match against the result of a *remote search* for the
full `owner/repo` string. GitHub's repo search frequently does NOT return
org / collaborator repos for that kind of query, so the match failed → the code
fell back to the picker. The prior PRD (D2.1) intentionally kept the picker as a
"graceful degrade", but in practice it fired almost every time.

## What changed
- **NEW `pockethands/lib/features/conversations/new_chat/open_fresh_chat.dart`** —
  `openFreshChat(...)` helper: pre-mints the conversation id, kicks the SAME
  `SandboxWarmupController` the launcher used (so the warming pill /
  first-send-hold / retry all work unchanged), optionally pre-seeds the chat's
  composer **draft** (editable — NOT auto-sent) with a seed message, and
  `pushNamed`s straight to `ChatScreen` with a `NewChatHandoff`. `selectedBranch`
  null ⇒ the repo default branch. It deliberately does NOT pass `initialMessage`
  to `warmUp` (only the handoff carries it when `autoSend`) so the first message
  is never double-sent.
- **`external_ide_chat_screen.dart`** — `_tryAutoResolveRepo` rewritten to be
  SMART: it enumerates the user's repo list by calling
  `gitRepositoriesServiceProvider.search` per linked provider (empty query, so we
  get the recent/cached list) and matches **locally** in tiers:
  1. exact `owner/repo` (case-sensitive)
  2. exact `owner/repo` (case-insensitive)
  3. repo-NAME-only (segment after `/`, case-insensitive) — but ONLY when that
     name is unambiguous (exactly one repo) so we never silently pick wrong.
  `_continueInGoCode` auto-proceeds via `openFreshChat` when matched (no picker);
  the picker is shown ONLY as a genuine last resort (with a "From <repo>" hint).
  Removed the old `_findRepoByLabel` + the `canAutoResolveRepo`/`synced` gate.
- **`project_detail_screen.dart`** — the "New chat" FAB now calls `openFreshChat`
  instead of `pushNamed(NewChatScreen)`, so tapping it drops straight into the
  live chat (full composer: voice / photos / docs / send).
- **`continue_auto_resolve_test.dart`** — rewritten for the new behavior (4
  cases: exact→chat, name-only-unambiguous→chat, unmatched→picker+hint,
  ambiguous→picker).

## Architecture / decisions
- **Seed goes into the composer draft, not auto-send.** Writing the transcript to
  `composerDraftStoreProvider` under the new id's `conv:<id>` key reuses
  ChatScreen's existing post-frame draft-load, so the seed appears in the
  EDITABLE composer — the user can add voice/photos/docs and review before
  sending. This is strictly safer than the old shared `pendingIdeSeedProvider`
  one-shot (no cross-repo contamination possible — the key is the unique id).
- **The new-chat PICKER already went straight to ChatScreen** (`_openNewChatUnder`
  / `_enterLocalFirstFlow` use `pushReplacementNamed`), so it was left unchanged.
- **APK-crash / web-error "Send to AI" flows** still use `NewChatScreen` (separate
  feature with its own tests + `pendingIdeSeedProvider` coupling); the route is
  preserved. They can be migrated later if desired.

## Key files
- `pockethands/lib/features/conversations/new_chat/open_fresh_chat.dart` (new)
- `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart`
- `pockethands/lib/features/projects/project_detail_screen.dart`
- `pockethands/test/features/ide_chats/continue_auto_resolve_test.dart`

## Testing / verification
- `flutter analyze` on all changed files: clean.
- `flutter test test/features/ide_chats/`: 36/36 pass (incl. the 4 new
  auto-resolve cases).
- `project_detail_screen_test.dart` has 4 failing tests (D2.3 "Synced IDE chats
  section") — confirmed **pre-existing** (identical `+0 -4` on baseline with the
  change stashed), introduced by the earlier install-deploy-appbar merge, NOT by
  this change.
- Sentinel review could not run: reviewer model token (`cx/gpt-5.5-review`)
  expired (401) — external provider misconfig, same as earlier this session.

## Dependencies / side effects
- `openFreshChat` depends on `sandboxWarmupController`, `composerDraftStore`,
  and `NewChatHandoff` (all existing). No server/API changes — purely client.
- If you change `NewChatHandoff` fields or the warmup contract, update
  `openFreshChat` too (it mirrors what `NewChatScreen._openChat` did).
