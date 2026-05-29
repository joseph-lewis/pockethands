# Voice Input — Real-Phone E2E Script (Joseph runs)

> **Date:** 2026-05-30
> **Feature:** Server-side Whisper voice dictation (PocketHands PRD `.ralph/prd.md`)
> **Why this exists:** Two acceptance criteria require a **real phone + a live
> Whisper backend** and the **native recording plugins compiled with the
> iOS/Android SDKs** — none of which the Ralph sandbox can do (Joseph's standing
> E2E policy, `.ralph/guardrails.md` SEED rule). Ralph has landed everything
> that is sandbox-safe; this script is the manual handoff for the remaining
> host-build + on-device verification.

## Acceptance criteria this script verifies

- [ ] **AC-1** — Holding the mic on a real phone records audio and returns real
  transcribed text (not the stub).
- [ ] **AC-2** — A spoken `handleUserAuthCallback` / `git diff` / `pubspec.yaml`
  transcribes accurately (context injection working).

## What Ralph already completed (sandbox-safe)

| Piece | Status | Where |
|---|---|---|
| Cursor-insert dictation (caret lands after insert) | ✅ done | `chat_screen.dart` `insertTranscriptionAtSelection` |
| Server-side Whisper overlay (router/backends/context/dictionary) | ✅ done | `.pockethands-patches/v0/openhands/server/transcription/` |
| Per-user dictionary isolation (rule 3) + tests | ✅ done | overlay tests |
| `GROQ_API_KEY` not in git; backend env-swappable | ✅ done | overlay + regression test |
| Portable / cloud self-deploy README | ✅ done | `docs/POCKETHANDS_PORTABLE_DEPLOY_README.md` |
| Typed text never discarded on failure (SnackBar) | ✅ done | `mic_button_controller.dart` + tests |
| **Transcription client (T8) — POSTs clip, returns real text** | ✅ done | `lib/services/server_transcription_service.dart` (replaces the `''` stub; `transcriptionServiceProvider` now defaults to it) |

## What remains for Joseph (host build + real device)

These need a Mac/host with Xcode + Android SDK, then a physical phone — the two
things Ralph cannot do.

### Step 1 — Wire the native recording plugins (PRD §3.1/§3.2, tasks T6/T7)

The recording + permission halves are still the sandbox stubs
(`SystemMicButtonService.stop()` returns empty bytes,
`SystemMicPermissionGate.request()` returns `false`). On the build host:

1. Add to `pockethands/pubspec.yaml` (latest stable):
   ```yaml
   record: ^5.1.2
   permission_handler: ^11.3.1
   ```
   then `flutter pub get`.
2. Replace the three stubs in `lib/services/mic_button_service.dart`:
   - `SystemMicButtonService.start()` → `AudioRecorder().start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000), path: tmp)`.
   - `SystemMicButtonService.stop()` → stop, read the temp bytes, return a real
     `RecordedClip` (set `mimeType` to match the encoder, e.g. `audio/aac`).
   - `SystemMicButtonService.cancel()` → stop + delete the temp file.
   - `SystemMicPermissionGate.request()` → `Permission.microphone.request()` →
     `status.isGranted`; surface the Settings deep-link on
     `status.isPermanentlyDenied` (PRD §3.2).
   - Leave `transcriptionServiceProvider` as-is — it already builds the real
     `ServerTranscriptionService`.
3. Confirm the permission strings are present (they already are):
   `ios/Runner/Info.plist` → `NSMicrophoneUsageDescription`;
   `android/app/src/main/AndroidManifest.xml` → `RECORD_AUDIO`.
4. `flutter analyze` clean, then build for a device:
   `flutter build apk --debug` (Android) / run via Xcode (iOS).

### Step 2 — Stand up a live Whisper backend

Per `docs/POCKETHANDS_PORTABLE_DEPLOY_README.md`:
- Set `POCKETHANDS_TRANSCRIPTION_BACKEND=groq` and inject a real `GROQ_API_KEY`
  into the server env (never commit it).
- Rebuild/restart the OpenHands image so the `transcription/` overlay is live.
- Smoke the endpoint before touching the phone:
  ```bash
  curl -F audio=@sample.m4a \
       -H "Authorization: Bearer <jwt>" \
       https://<your-host>/api/v1/transcription
  # → {"text": "...", "detectedLanguage": "...", "durationMs": N}
  ```

### Step 3 — On-device verification (the actual acceptance test)

Install the build on a real phone, sign in, open a chat.

**AC-1 — records + returns real text:**
1. Tap into the composer, hold the mic button, say a short plain sentence
   ("the quick brown fox jumps over the lazy dog"), release.
2. ✅ PASS if real transcribed text appears in the composer (not empty, not the
   "couldn't catch that" SnackBar). ❌ FAIL if empty/SnackBar — check the
   backend smoke (Step 2) and that recording captured non-empty bytes.

**AC-2 — code-symbol accuracy (context injection):**
1. With some existing composer text and/or an active conversation, hold the mic
   and speak a code-heavy sentence, e.g.:
   *"call handleUserAuthCallback then run git diff and update pubspec dot yaml"*.
2. ✅ PASS if the symbols transcribe exactly — `handleUserAuthCallback`,
   `git diff`, `pubspec.yaml` (not "handle user auth call back" / "get diff" /
   "pub spec dot yaml"). The server biases Whisper via the context prompt
   (dictionary + cursor symbols + recent turns).
3. Optionally confirm mid-prompt insert still works: place the caret mid-text,
   dictate, verify the text lands **at the cursor** and the caret sits right
   after it (already unit-verified; re-confirm on device).

## Record the result here

| AC | Result | Notes (device, OS, backend, sample phrases) |
|---|---|---|
| AC-1 | ⬜ pass / ⬜ fail | |
| AC-2 | ⬜ pass / ⬜ fail | |

> When both pass on a real phone, flip the corresponding boxes in
> `.ralph/tracker.md` (tasks 1 and 2).
