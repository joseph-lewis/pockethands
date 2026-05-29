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

### iter-002 @ 2026-05-30 01:30
- Task picked: Two users NEVER see each other's dictionary or conversation context (per-user isolation test green — rule 3).
- Result: success
- Tests: pass (configured echo-true; also python3 -m pytest tests/transcription/ = 25 passed, 1 skipped [fastapi-gated router test skips in sandbox])
- Lint: pass (configured echo-true; also py_compile on all 5 overlay modules + app.py = OK)
- Sentinel: pass (runId vrd870ehllisv6gaak92o93b, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/transcription/{__init__,backends,context,dictionary,router}.py, .pockethands-patches/v0/openhands/app_server/app.py, .pockethands-patches/v0/tests/transcription/{conftest,test_backends,test_context,test_dictionary_isolation,test_transcription_router}.py
- Commit: (this iter)
- Notes: SKIPPED tasks 1 & 2 again (real-phone E2E, deferred per Joseph's standing policy); 3 already done. Picked first independent runnable task (#4). Built the server-side Whisper transcription overlay (PRD §2.1/§2.2, T3–T5): per-user dictionary namespaced on sanitized JWT sub (github:ID → github-ID, house _sanitize_user_safe_id pattern, no cross-user read/merge path, unsafe ids touch no disk); context-injection prompt builder (dictionary+symbols+convo-seam, ~224-token truncation); pluggable backends (groq default / openai / local faster-whisper, env-selected, missing key raises before network, never logs body); FastAPI router (get_user_auth per [2026-05-20 06:58] guardrail, 401/400/413/502, postprocess raw-text fallback). Rule-3 isolation proven by pure-Python test_dictionary_isolation.py which RUNS green in-sandbox (not just skip). No secrets committed (keys env-only).
