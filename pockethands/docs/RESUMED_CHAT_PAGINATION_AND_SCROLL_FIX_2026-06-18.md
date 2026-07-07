---
tags: [project-doc, pockethands, conversations, performance, frontend]
date: 2026-06-18
status: complete
---
# Resumed IDE chat — fast load, paginated transcript, reliable auto-scroll-to-bottom

## Summary
A "Continue in GoCode" resumed chat loaded the first part of the imported IDE
transcript quickly but **disappeared (blank) when it tried to scroll to the
bottom**, and overall felt slow. Root causes: (1) the **entire uncapped
transcript** was materialized + laid out at once, and (2) a fragile 8-frame
`jumpTo(maxScrollExtent)` settle loop ran against a **forward** lazy `ListView`
whose tall markdown/code bubbles hadn't measured yet, landing the viewport on
unbuilt/blank rows. This change **paginates** the seeded transcript (render the
last ~30 turns, "Load earlier messages" reveals more), **merges consecutive
same-role records** like the read-only viewer (fewer/larger bubbles), and makes
the **bottom-settle robust** (require consecutive stable frames + re-pin if
drifted). Result: fast open and a reliable land-at-the-bottom.

## What changed
- **`external_ide_chat_screen.dart`** — `_continueInGoCode` now builds the
  `ResumeSeed` from `_mergeConsecutiveByRole(detail.messages)` instead of the raw
  records. A single agent turn (text + tool call + more text …) becomes ONE
  bubble, matching the viewer the user just saw — far fewer widgets to lay out.
- **`chat_screen.dart` → seeded-history pagination**:
  - New `_seededVisibleCount` (default `_kSeededInitialPage = 30`); `_body`
    windows the **tail** of the materialized seed (`allSeeded.sublist(len - N)`)
    and reports `hasMoreSeeded` / `seededShown` to `_MessageList`.
  - `_MessageList` renders a **`_LoadEarlierHeader`** ("Load earlier messages")
    at index 0 when older turns are hidden; tapping it grows the window by
    `_kSeededPageSize = 30` (scroll-up-to-load-more).
  - `_preserveOffsetAfterPrepend()` keeps the viewport visually stable when a
    page of older turns is prepended (captures distance-from-bottom, restores it
    post-layout) so "Load earlier" doesn't yank the user to the top.
- **`chat_screen.dart` → robust bottom-settle** (`_settleToBottom`):
  - Now requires `_kSettleStableFrames = 2` **consecutive** stable frames before
    concluding the layout settled (a single plateau frame between measurement
    batches used to terminate early and strand the user mid-list).
  - **Re-pins to the current bottom on every stable frame** if `pixels` drifted
    off the bottom (a row above re-measured and shifted the viewport).
  - Attempt budget raised to `_kSettleMaxFrames = 24` (pagination keeps the real
    frame count far below this; the headroom prevents stranding on long lists).

## Architecture / design decisions
- **Pagination over `reverse: true`.** The subagent's cleanest single fix was
  flipping the message ListView to `reverse: true` (bottom = offset 0, no extent
  estimate). That's the canonical chat pattern but a large, risky refactor here
  (separators, padding, the question-card `ensureVisible`, `_isAtBottom`, and the
  stick-to-bottom all assume forward order). Pagination + a hardened settle loop
  fixes BOTH symptoms with far less blast radius, and gives the user an explicit
  "Load earlier" affordance.
- **Window the TAIL, not the head.** A resumed chat should open "where you left
  off" — the newest turns — so we keep the last N and reveal older on demand.
- **Merge same-role at seed-build time.** Reusing the viewer's existing
  `_mergeConsecutiveByRole` keeps the two surfaces consistent and cuts bubble
  count (the dominant layout cost) without new logic.

## Key files
- `pockethands/lib/features/conversations/chat_screen.dart`
- `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart`
- `pockethands/test/chat_screen_test.dart`

## Testing / verification
- `flutter analyze` (3 files) — **No issues found.**
- `flutter test test/chat_screen_test.dart` — **56 pass**, incl. 2 new resume
  pagination tests: (a) a 70-message seed shows only the last 30 (oldest absent),
  surfaces "Load earlier", and tapping it reveals the next page; (b) a 5-message
  seed shows NO pagination header.
- `flutter test test/composer_test.dart` — 34 pass (unchanged).
- Telemetry confirms windowing: `instant-resume: painted 30/70 seeded history
  bubble(s) … (paginated)`.

## Dependencies / side effects
- Pagination is **resume-only** (gated on `hasMoreSeeded`); ordinary chats render
  unchanged (no header, no windowing).
- The hardened `_settleToBottom` is shared by all chats' open-time anchor — it
  only ever re-pins toward the bottom and still bails the moment the user scrolls
  up to read history, so existing "don't yank me while reading" behavior holds
  (covered by the existing `scrolling up to read history is NOT undone` test).
