---
tags: [project-doc, pockethands, local-llm, chat, ux, bugfix]
date: 2026-06-18
status: complete
---
# On-device (local) LLM: timeout fix + typing indicator

## Summary
The on-device chat lane (pick a downloaded GGUF model like "Gemma 3 4B" from the
chat model badge) would hang forever with the user's message stuck greyed and no
reply — the symptom the user reported as "Gemma 3 is timing out". Fixed the hang,
bounded the turn, surfaced failures, and added a "typing" animation while the
on-device model is generating. Also clarified the "why is it using a sandbox?"
confusion (the local SEND never hits the server; the sandbox in the logs was the
new-chat warmup + a separate pre-existing server 500).

## What Changed
- **`llama_cpp_inference_engine.dart`** — native `completion()` was called with
  `nPredict: -1` (unlimited). On a multi-GB 4B model a chatty/looping decode runs
  until it exhausts context, which reads as a hang on phone hardware. Now capped
  to a `maxOutputTokens` budget (default **512**). Ctor takes `maxOutputTokens`.
- **`chat_screen.dart` → `_sendLocalTurn`** rewritten:
  - Adds an **optimistic user bubble** + clears the composer immediately, so the
    local lane feels as instant as the server lane.
  - Sets `_localThinking = true` → shows the new inline `_LocalThinkingBubble`
    (animated three-dot `_TypingDots` + "On-device model is replying…").
  - Wraps `agent.ask(...)` in a hard **`.timeout(_localTurnTimeout)` (90s)**.
    `LocalAskAgent.maxElapsed` only checks the clock BETWEEN engine round-trips,
    so it cannot interrupt a single wedged native `completion()`; the outer
    timeout guarantees the UI never hangs.
  - **Disposes the engine in a `finally`** (type-checked to the concrete
    `LlamaCppInferenceEngine`) so the native context is freed on
    success/failure/timeout — `Future.timeout` does not cancel native work, but
    freeing the context stops it accumulating across sends.
  - **`persisted` flag** set only after BOTH drift appends succeed. The failure
    path does NOT restore composer text once persisted (prevents a retry from
    appending the same user turn twice), and `reloadLocal()` runs OUTSIDE the try
    so a UI-refresh failure isn't misreported as a failed LLM turn.
  - **Error surfacing** via `_failLocalTurn`: removes the optimistic bubble,
    clears `_localThinking`, restores the user's text into the composer, and
    shows a SnackBar — instead of a silent forever-grey bubble. Handles
    `TimeoutException`, `LocalEngineUnavailable`, empty/cap-stopped answers
    (`_LocalTurnException`), and any other error.
  - Mid-turn unmount: the early `if (!mounted)` after the model-manager await now
    removes the optimistic bubble before returning (controller can outlive the
    widget).
- **`ChatEventsController.reloadLocal()`** — new public re-hydrate hook (re-reads
  the on-device transcript from drift; distinct from `refresh()` which polls the
  server).
- **`_LocalThinkingBubble`** wrapped in `Semantics(liveRegion: true)` for
  screen-reader announcement.

## Architecture / Design Decisions
- **Why a 512-token cap, not unlimited:** a bounded budget keeps a single answer
  responsive; the user can always ask a follow-up. Unlimited generation on a
  small/looping model is the primary perceived-hang cause.
- **Why an outer `.timeout` on top of the agent's caps:** the agent's
  iteration/elapsed caps are checked between round-trips and can't break into a
  stalled native call (e.g. a big model still mmap-loading).
- **Why dispose can't cancel the timed-out generation:** llama.cpp's native
  `completion()` is not cancellable from Dart; `dispose()` frees the context once
  it returns, which is the best available mitigation.
- **"Why a sandbox?" answer:** the local lane is fully client-side — the send
  routes to `LocalAskAgent` over a read-only local file root
  (`appSupport/offline/<account>/<repoKey>`), NOT a server sandbox. The sandbox
  events in the user's log were (a) the new-chat server warmup fired at chat
  open before a local model was picked (disposed by `_WarmupSessionDisposer` when
  a local model is selected) and (b) a separate pre-existing server 500
  (`searchAllPages HTTP 500` / "Sandbox entered error state").

## Key Files
- `pockethands/lib/features/conversations/chat_screen.dart`
  (`_sendLocalTurn`, `_failLocalTurn`, `_LocalThinkingBubble`, `_TypingDots`,
  `_LocalTurnException`, `ChatEventsController.reloadLocal`)
- `pockethands/lib/features/local_models/llama_cpp_inference_engine.dart`
  (`maxOutputTokens` / `nPredict` cap)

## Testing / Verification
- `pockethands/test/features/local_models/local_turn_timeout_test.dart` (new):
  stalled engine trips `.timeout` → `TimeoutException`; fast engine completes
  under the cap; empty answer is detectable by the screen's blank-answer guard.
- `flutter analyze` on changed lib files: clean.
- `flutter test local_models/ + conversations/ + local_edit/`: 501 pass
  (1 pre-existing `@Skip`).

## Dependencies / Side Effects
- A direct `nPredict == 512` assertion is NOT unit-tested: `FCllama` has a
  private constructor and no interface, so its `completion()` can't be mocked on
  the host without a binding refactor. The bounded behavior is covered indirectly
  by the timeout test. On-device GGUF generation remains a real-hardware check.
- The engine `dispose()` per-turn means the native model context is reloaded on
  each send. If latency becomes an issue, consider caching one engine per chat
  and disposing on chat close instead of per turn.
