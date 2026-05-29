---
tags: [project-doc, pockethands, voice-input, speech-to-text, whisper, server, flutter, prd]
date: 2026-05-29
status: planned
---
# PocketHands — Voice Input / Speech-to-Text (Server-Side Whisper) Implementation Plan

> **Audience:** Ralph (or the next AI session) implementing end-to-end voice dictation for the chat composer.
> **Author:** Claude (Cursor session, 2026-05-29), from a full codebase + competitive-research sweep.
> **Status:** Planned — NOT yet built. The mic UI/gesture skeleton already ships; the engine is stubbed.
> **Decision (locked by user 2026-05-29):**
> - Engine = **server-side Whisper on the OpenHands box** (self-hosted, tied into our own server so it self-deploys on a future beefier server).
> - Context injection = **FULL** (conversation history + repo/code symbols + a learned personal dictionary) — Cursor-grade accuracy.
> - Mid-prompt dictation (insert at cursor, not append-to-end) = **REQUIRED**.

> **Read these BEFORE doing anything:**
> 1. `/Users/bigsms/src/Projects/OpenHandApp/AGENTS.md` — hard rules. Especially **rule 1** (NEVER edit live `/openhands/...` Python on the Mac — server endpoints ship as OVERLAY files under `.pockethands-patches/v0/`), **rule 2** (no secrets committed), **rule 3** (per-user isolation is non-negotiable).
> 2. `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md` — the canonical rsync → `Dockerfile.v<N>` → `docker build` → env-tag-swap → `systemctl --user restart openhands-app` flow.
> 3. `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` — master runbook (Mac-side, read-only).

---

## §0 — Why this work exists (the findings)

### 0.1 What the mic button does TODAY

The microphone in the chat composer is a **fully-built UI + gesture skeleton with the actual speech engine deliberately stubbed out.** It does NOT transcribe anything yet.

| Piece | Status | File |
|---|---|---|
| Mic button (hold-to-record, slide-left-to-cancel, slide-up-to-lock-handsfree) | ✅ Built | `pockethands/lib/features/conversations/chat_screen.dart` (`_ComposerMicButton` ~L2646) |
| Gesture state machine + haptics + recording overlay | ✅ Built + unit-tested | `pockethands/lib/features/conversations/mic_button_controller.dart` |
| iOS/Android mic + speech permission declarations | ✅ Present | `ios/Runner/Info.plist` (`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`), `android/app/src/main/AndroidManifest.xml` (`RECORD_AUDIO`) |
| Riverpod seams to swap in a real engine | ✅ Clean | `pockethands/lib/services/mic_button_service.dart` |
| **Audio recording** | ❌ Stub returns empty bytes | `SystemMicButtonService.stop()` → `Uint8List(0)` |
| **Transcription** | ❌ Stub always returns `''` | `SystemTranscriptionService.transcribe()` → `return ''` |
| **Permission gate** | ❌ Hardcoded `return false` | `SystemMicPermissionGate.request()` |
| STT/audio dependency in pubspec | ❌ None installed | `pockethands/pubspec.yaml` |

It was stubbed because the Ralph sandbox can't compile native audio plugins. The comments in `mic_button_service.dart` explicitly say a follow-up iter on a host with Xcode/Android SDK swaps in the real impl, and the `TranscriptionService` interface was split out specifically so "a server-side Whisper endpoint later" could drop in.

### 0.2 Why "use the same logic as Cursor" means "build what Wispr/Willow do"

Research finding (verified against multiple 2026 sources): **Cursor has NO special STT engine. Cursor REMOVED its built-in voice dictation.** The "amazing" Cursor voice experience users describe is a **system-wide third-party tool** (Wispr Flow, Willow Voice, Spokenly) running on top of Cursor. So replicating Cursor = replicating what those tools do. Their accuracy comes from **four stacked layers**, NOT a magic model:

1. **A strong cloud transcription model** (Whisper-large class), not weak on-device Apple/Android STT. Every comparison rates on-device dictation as *worst* for code.
2. **Context injection** — the killer feature. Before transcribing they scrape on-screen symbols (Wispr extracts up to 50 function names + 50 class names + 100 variable names) and pass them as a **biasing prompt** to the transcription API so `handleUserAuthCallback` transcribes exactly, not "handle user auth call back."
3. **LLM post-processing** — a second model fixes self-corrections, adds punctuation, wraps code symbols in backticks, strips filler ("90% zero-edit accuracy").
4. **A personal dictionary** that learns the user's corrections over time.

The plain `speech_to_text` plugin that the current code's TODO references gives you NONE of layers 1–4. This plan implements all four, server-side.

> **Note on §0.3 below — this plan's architecture (§1.x) supersedes the simpler picture here; §0.3 is just the high-level guarantee.**

### 0.3 The deployment guarantee (user's explicit concern)

> *"tie it into our OpenHands server code directly so when I redeploy onto a more powerful server it self-deploys with it — no issues?"*

**Yes, no issues — because the endpoint ships as an OVERLAY in THIS repo** (`.pockethands-patches/v0/`), not as a hand-edit on the live server. The rebuild flow rsyncs the overlay → `COPY`s it into a new `Dockerfile.v<N>` → bakes it into the image. When you move to a beefier server you run the same rebuild and the transcription subsystem comes with it automatically. The ONLY server-host-specific concern is the model backend choice (§1.2) — covered below so it travels too.

---

## §1 — Architecture

### 1.1 End-to-end flow

```
[Flutter composer]                    [OpenHands server overlay]              [Whisper backend]
 hold mic
   → record Opus/AAC clip (record pkg)
   → release
   → POST /api/v1/transcription   ──────►  transcription/router.py
       multipart:                          _require_user_id(request)  (per-user JWT)
         - audio file                       │
         - conversationId (opt)             ├─ build context prompt:
         - cursorContext (opt)              │    · recent convo messages (history)
                                            │    · repo/code symbols (variable/fn/class names)
                                            │    · user's personal dictionary
                                            ├─ call Whisper backend ──────────►  transcribe(audio, prompt=context)
                                            │                                    returns raw text
                                            ├─ (optional) LLM post-process ───►  user's LLM profile
                                            │    punctuation + backtick code symbols + strip filler
                                            └─ return { text, detectedLanguage, durationMs }
   ◄──────────────────────────────────────  200 OK
   → splice text at CURSOR position (not append!)
```

### 1.2 Whisper backend choice (the one host-specific decision — make it pluggable)

Implement the backend behind a small Python interface (`TranscriptionBackend`) so the SAME overlay works on any server. Selection via env var `POCKETHANDS_TRANSCRIPTION_BACKEND` (default `groq`). Three implementations:

| Backend | `POCKETHANDS_TRANSCRIPTION_BACKEND` | New Python dep? | Notes |
|---|---|---|---|
| **Groq cloud Whisper** (RECOMMENDED for v1) | `groq` | ❌ None (`httpx` already present) | `whisper-large-v3` via Groq API, ~fast, tiny per-call cost, supports a `prompt` field for context biasing. Needs `GROQ_API_KEY` env. Zero image-size impact — works on the current ~2.2GB image AND any future server. |
| **OpenAI cloud Whisper** | `openai` | ❌ None (`httpx`) | `whisper-1` transcription endpoint, also supports `prompt`. Needs `OPENAI_API_KEY`. Fallback if Groq unavailable. |
| **Local faster-whisper** | `local` | ✅ `RUN pip install faster-whisper` in `Dockerfile.v<N>` + ffmpeg + model weights | True zero-per-call-cost + fully offline, but heavyweight image, needs CPU/GPU on the host. Turn this on ONLY once you're on the "more powerful server". |

**Why this satisfies the self-deploy requirement:** the router + the `groq`/`openai`/`local` backend classes ALL ship in the overlay. Moving to a beefier server = flip `POCKETHANDS_TRANSCRIPTION_BACKEND=local` in the env + add the one `pip install` line to that server's `Dockerfile.v<N>`. The cloud backends need only an API-key env var threaded through the systemd drop-in (`-e GROQ_API_KEY=${GROQ_API_KEY}`). No code change to move between hosts.

> **v1 ship target = `groq`.** It's the path of least resistance (no new deps, no image bloat, context-prompt support built in), gives Cursor-grade accuracy immediately, and self-deploys everywhere. Local faster-whisper is a documented switch-flip for later.

### 1.3 Why server-side beats on-device (the rejected option)

On-device `speech_to_text` would mean: weakest model for code, no context injection, no shared personal dictionary, no LLM cleanup, and a native-plugin compile that Ralph can't do anyway. The ONLY thing it buys is offline use — which a mobile coding client rarely needs (you're always talking to the server to run the agent). Rejected.

---
