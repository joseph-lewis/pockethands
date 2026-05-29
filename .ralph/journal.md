# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-05-30 01:25
- Task picked: Dictating with the cursor mid-prompt inserts AT the cursor, caret lands after the insert, keep typing — NOT appended to the end.
- Result: success
- Tests: pass (configured echo-true; also flutter test composer_test+mic_button_controller_test = 54 passed, 7 new insert tests)
- Lint: pass (configured echo-true; also flutter analyze = no issues)
- Sentinel: pass (runId rfiwbgpipfxnb1y4g6r8ovul, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/composer_test.dart
- Commit: (this iter)
- Notes: SKIPPED tracker tasks 1 (real-phone recording) & 2 (live transcription accuracy) — E2E/native-build/host-blocked per Joseph's standing E2E policy (SEED guardrail); both need a real phone + live Groq, un-runnable in sandbox. Picked first independent + sandbox-safe task (PRD §4/§5 T1+T2, cursor-insert). Rewrote appendTranscription → insertTranscriptionAtSelection (record {text,caret}); splices at cursor/over selection, caret lands after insert, falls back to end-append when selection invalid. _handleEffect now passes textController.selection. MicEffectAppendTranscription class unchanged.
