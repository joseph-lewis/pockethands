---
tags: [project-doc, pockethands, conversations, bugfix, frontend]
date: 2026-06-18
status: complete
---
# Continue-in-GoCode — "Conversation not found" first-send fix + cloud typing indicator

## Summary
The first message sent in a freshly-resumed **Continue-in-GoCode** chat could fail
with the server error **"Conversation not found"**. The resumed chat opens
instantly (painting its imported transcript) while the server-side conversation
is still being created by a background sandbox warmup that takes ~20–60s — so a
quick manual send beat the boot and hit a 404. This change gates the first send
on warmup readiness (fail-soft), maps a stray "Conversation not found" 404 onto
the existing "Restart & continue" recovery, and adds a cloud-lane "typing…"
indicator so BOTH local and cloud models show responding feedback between Send
and the first reply/error.

## Root cause
- "Continue in GoCode" (`openFreshChat`) **mints a brand-new client-side
  conversation UUID**, stages the IDE transcript as a `ResumeSeed`, and kicks
  `SandboxWarmupController.warmUp()` in the background.
- The conversation is **created server-side ONLY** by that warmup's
  `POST /api/v1/app-conversations/stream-start` (the server honours the supplied
  `conversation_id`). Until the warmup stream yields a terminal **READY** frame,
  the id is unknown to the server.
- The resumed chat **paints its transcript instantly** (it deliberately skips the
  bootstrapping spinner) and opens with an **empty composer**, so the user can
  hit Send within ~1s — long before the sandbox finishes booting/cloning.
- `ComposerController._sendImmediate()` POSTed to
  `/app-conversations/{id}/send-message` with **no readiness gate**, so the POST
  404'd: `{"detail":"Conversation not found"}`, surfaced verbatim as a dead-end
  error (no recovery affordance).
- This is a **race + missing gate**, NOT a local-vs-cloud routing bug. The local
  lane self-creates its row in the drift DB and was never affected.

## What changed
- **`sandbox_warmup_controller.dart`** — added a `bool get started` getter.
  The default family-provider state is `warming`, which is indistinguishable by
  phase from a genuine in-flight warmup; `started` lets the composer tell
  "a boot is actually underway, wait for it" from "no warmup was ever kicked for
  this id, don't block". Reset by `retry()` so a re-warm re-arms the gate.
- **`chat_screen.dart` → `ComposerController._awaitWarmupIfPending()`** (new) —
  a **fail-soft** readiness wait inserted in `_sendImmediate()` before the POST:
  - No-op (zero latency) when no warmup was started for this id (ordinary live
    chats) or when warmup is already READY/failed.
  - Otherwise polls the warmup state (1s cadence, 60s ceiling) until READY.
  - **Never hard-blocks**: on warmup failure/timeout it falls through and POSTs
    anyway, preserving the existing "warming is an optimisation, not a hard
    dependency" contract used by `_maybeWarmExistingChat` (warm-on-open of an
    already-live existing chat must still send even if its re-warm fails).
- **`send_message_service.dart` → `isConversationNotFoundError()`** (new) +
  wired into `ComposerController._errorState()` so a bare "Conversation not
  found" 404 is treated **identically to a reaped sandbox**: friendly message,
  typed text preserved, and a **"Restart & continue"** SnackBar action that
  re-warms a fresh sandbox and re-sends the held message.
- **`chat_screen.dart` → `_CloudThinkingBubble`** (new) — a cloud-lane
  "Working on it…" typing indicator (mirrors the existing `_LocalThinkingBubble`).
  Shown after a successful agent-turn POST and cleared the moment the agent
  reports a real non-idle `agentStatus` (the `StatusPill` takes over), via a
  `ref.listen` on `agentStatus`, with a 45s safety `Timer` (cancelled in
  `dispose`) so it can never stick. Mutually exclusive with `_localThinking`.

## Architecture / design decisions
- **Fail-soft gate, not a hard block.** Hard-blocking would regress the
  warm-on-open path: an existing live conversation whose background re-warm fails
  must still send (the conversation already exists). Waiting-then-falling-through
  fixes the new race without breaking that invariant — and any genuinely
  uncreated conversation still 404s, which now routes to the reaped recovery.
- **Reuse the reaped-sandbox recovery.** "Conversation not found" and "Sandbox
  not found" need the identical fix (re-run `stream-start` for the same id, then
  re-send), so they share `restartAndContinue` rather than adding a parallel
  path. Two detectors, one recovery.
- **Mirror the local typing indicator for cloud.** The local lane already had
  `_LocalThinkingBubble`; the cloud lane had only the `StatusPill`, which stays
  blank until the server reports agent state — leaving a "nothing's happening"
  gap right after Send. The new bubble closes that gap for all cloud models.

## Key files
- `pockethands/lib/features/conversations/chat_screen.dart`
- `pockethands/lib/features/conversations/send_message_service.dart`
- `pockethands/lib/features/conversations/new_chat/sandbox_warmup_controller.dart`
- `pockethands/test/composer_test.dart`

## Testing / verification
- `flutter analyze` (4 files) — **No issues found.**
- `flutter test test/composer_test.dart` — **34 pass**, incl. 4 new
  `isConversationNotFoundError` tests (matches bare detail, case-insensitive,
  does not misfire on sandbox/unrelated/null) and the existing reaped-sandbox
  widget test.
- `flutter test test/features/local_models/local_chat_persistence_test.dart` —
  **11 pass** (local lane unaffected).

## Dependencies / side effects
- The warmup gate only ever WAITS; it never drops a send. Existing live chats are
  unaffected (zero added latency — `started` is false for them).
- The cloud typing bubble is purely additive UI; it never blocks sending.
- Sentinel review was attempted but Sentinel Core could not read this repo from
  disk in the current environment (`ANALYZER_NO_REPO_ACCESS` — Core is
  containerized and the repo is not bind-mounted), so the automated second
  opinion was unavailable this session. Verified via `flutter analyze` + tests.
