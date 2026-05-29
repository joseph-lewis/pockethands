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

## §2 — Server-side implementation (the overlay)

> **CRITICAL (AGENTS.md rule 1):** ALL server files below live under `.pockethands-patches/v0/openhands/...` in THIS repo. NEVER edit `/openhands/...` on the WSL box directly. The pattern mirrors the existing `host_diagnostics/` and `mcp_catalog/` overlays exactly.

### 2.1 New module: `transcription/`

Create `.pockethands-patches/v0/openhands/server/transcription/` with: `router.py`, `backends.py`, `context.py`, `dictionary.py`.

#### `router.py` — the FastAPI router (copy `host_diagnostics/router.py` structure)

```python
from typing import Any
from fastapi import APIRouter, HTTPException, Request, UploadFile, File, Form
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from .backends import get_backend
from .context import build_context_prompt
from .dictionary import load_user_dictionary

transcription_router = APIRouter(prefix='/api/v1/transcription', tags=['transcription'])

async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()  # canonical sub: github:<id>
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id

@transcription_router.post('')
async def transcribe(
    request: Request,
    audio: UploadFile = File(...),
    conversation_id: str | None = Form(None),
    cursor_context: str | None = Form(None),
    language: str | None = Form(None),
) -> dict[str, Any]:
    user_id = await _require_user_id(request)
    audio_bytes = await audio.read()
    if not audio_bytes:
        raise HTTPException(400, 'Empty audio')
    prompt = build_context_prompt(
        user_id=user_id, conversation_id=conversation_id,
        cursor_context=cursor_context, dictionary=load_user_dictionary(user_id),
    )
    backend = get_backend()  # reads POCKETHANDS_TRANSCRIPTION_BACKEND
    text, detected_language = await backend.transcribe(
        audio_bytes, mime=audio.content_type, prompt=prompt, language=language,
    )
    text = await maybe_postprocess(user_id, text, prompt)
    return {'text': text, 'detectedLanguage': detected_language, 'durationMs': 0}
```

**Auth note:** use `get_user_auth(request)` — NOT `UserAuth.get_instance(...)`. The returned `user_id` (`github:<numeric-id>`) is the per-user isolation key (AGENTS.md rule 3). All temp files / dictionary reads MUST be scoped to it.

#### `backends.py` — the pluggable Whisper backend

```python
import os, httpx
from abc import ABC, abstractmethod

class TranscriptionBackend(ABC):
    @abstractmethod
    async def transcribe(self, audio, *, mime, prompt, language) -> tuple[str, str | None]: ...

class GroqWhisperBackend(TranscriptionBackend):
    # POST https://api.groq.com/openai/v1/audio/transcriptions
    # multipart: file=audio, model=whisper-large-v3, prompt=<context>, language=<opt>
    # Authorization: Bearer ${GROQ_API_KEY}
    ...

class OpenAIWhisperBackend(TranscriptionBackend):
    # POST https://api.openai.com/v1/audio/transcriptions, model=whisper-1, prompt=<context>
    ...

class LocalFasterWhisperBackend(TranscriptionBackend):
    # lazy import faster_whisper; WhisperModel(...).transcribe(tmpfile, initial_prompt=prompt)
    ...

def get_backend() -> TranscriptionBackend:
    kind = os.environ.get('POCKETHANDS_TRANSCRIPTION_BACKEND', 'groq')
    return {'groq': GroqWhisperBackend, 'openai': OpenAIWhisperBackend,
            'local': LocalFasterWhisperBackend}[kind]()
```

**Whisper `prompt` field = the context-injection lever.** Both Groq and OpenAI Whisper endpoints accept a `prompt` string that biases the decoder toward supplied vocabulary — exactly how we get Cursor-grade code-symbol accuracy. Keep ≤ ~224 tokens (Whisper's prompt window); `build_context_prompt` truncates.

#### `context.py` — FULL context injection (the accuracy engine)

```python
def build_context_prompt(*, user_id, conversation_id, cursor_context, dictionary) -> str:
    parts = []
    if dictionary:                       # 1. personal dictionary (user's own terms)
        parts.append(' '.join(dictionary[:50]))
    if cursor_context:                   # 2. code/repo symbols near the cursor
        parts.append(_extract_symbols(cursor_context))
    if conversation_id:                  # 3. recent convo turns (JWT-isolated store)
        parts.append(_recent_convo_text(user_id, conversation_id, max_chars=600))
    return _truncate_to_whisper_window(' '.join(p for p in parts if p))
```

Symbol caps mirror Wispr: ~50 function + ~50 class + ~100 variable names, dedup, prefer nearest-cursor. Resolve conversation history from the user's existing JWT-isolated store — NEVER cross users.

#### `dictionary.py` — the learned personal dictionary (layer 4) — PER-USER ISOLATED

> **User-confirmed requirement (2026-05-29):** the learned dictionary is **isolated per-user**. No user ever learns or reuses words learned from another user. Isolation is by **per-user filesystem namespacing** keyed on the JWT `sub` — NOT a global/shared store.

- **Storage:** `~/.openhands/users/<sub>/transcription_dictionary.json` — per-user; physically separate file per user; **never shared, never merged across users**.
- **Read:** `load_user_dictionary(user_id)` → top-weighted terms for ONLY that `user_id`. The function takes `user_id` and reads only that user's path — there is no code path that aggregates across users.
- **Write:** `POST /api/v1/transcription/dictionary` with `{term}` or `{wrongText, correctText}` correction pairs; increment weight on repeat. Writes go ONLY to the caller's own `<sub>` path. Corrections compound over time per-user (Wispr's "gap widens" effect, but private to each user).
- **Seed (optional):** first use seeds from the calling user's OWN repo symbols for day-one accuracy — never another user's.

### 2.2 Wire the router into the app factory

Edit `.pockethands-patches/v0/openhands/app_server/app.py` — add to the `app.include_router(...)` block (~L122-230), following the Phase G/H pattern:

```python
# PocketHands — voice-input transcription (Whisper) endpoint
from openhands.server.transcription.router import transcription_router
app.include_router(transcription_router)
```

### 2.3 Env vars (thread through the systemd drop-in / cloud task def)

Per `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md §6`, the container is `docker run` from the user-mode systemd unit — every new env var needs a `-e VAR=${VAR}` line in the drop-in AND a value in `/home/claude/openhands-app.env`. On a cloud host the equivalent is the ECS task def / EC2 env file (see §9):

| Env var | Default | Secret? | Purpose |
|---|---|---|---|
| `POCKETHANDS_TRANSCRIPTION_BACKEND` | `groq` | no | which backend (`groq`/`openai`/`local`) |
| `GROQ_API_KEY` | — | **YES** | for `groq`. Store `chmod 600`, NEVER commit (rule 2). |
| `OPENAI_API_KEY` | — | **YES** (opt) | for `openai` |
| `POCKETHANDS_TRANSCRIPTION_POSTPROCESS` | `true` | no | toggle LLM cleanup (2.4) |
| `POCKETHANDS_TRANSCRIPTION_MAX_SECONDS` | `60` | no | reject longer clips (cost guard) |

### 2.4 Optional LLM post-processing (layer 3)

When `POCKETHANDS_TRANSCRIPTION_POSTPROCESS=true`, run the raw transcript through the **user's existing active LLM profile** (the per-user infra PRD #4 `LLM_PROFILES_OVERHAUL` shipped) with a tight prompt: *"Fix punctuation and self-corrections in this dictated developer message. Wrap code identifiers, file names, and shell commands in backticks. Do not add content. Return only the cleaned text."* Cheap (low max-tokens, user's own key → no cost to you). Gracefully fall back to the raw transcript on ANY error — NEVER throw away the user's words.

### 2.5 Tests (overlay test suite)

`.pockethands-patches/v0/tests/test_transcription_router.py`:
- Backend env-var selection resolves the right class.
- `_require_user_id` rejects missing/invalid JWT (401).
- **Per-user dictionary isolation: user A's terms NEVER appear in user B's prompt** (the non-negotiable test — rule 3).
- Context prompt truncates to the Whisper window.
- Empty audio → 400; over-length clip → 413/400.
- Post-process fallback returns raw text on LLM error.
- Mock the HTTP backend (respx/httpx-mock — no real Groq calls).

---

## §3 — Flutter implementation

### 3.1 Add the audio-recording dependency

`pockethands/pubspec.yaml` — add (latest stable; let the package manager pin): `record` (captures a short Opus/AAC clip to a temp file; lighter than `flutter_sound`) and `permission_handler` (real mic permission). Do NOT add `speech_to_text` — transcription is server-side now; we only RECORD and POST.

### 3.2 Replace the three stubs in `mic_button_service.dart`

The Riverpod seams already exist — swap the provider bodies:

- **`SystemMicButtonService`** → real `record`-backed impl: `start()` → `AudioRecorder().start(RecordConfig(encoder: AudioEncoder.opus, bitRate: 64000), path: tmp)`; `stop()` → stop, read temp bytes, return a real `RecordedClip`; `cancel()` → stop + delete temp, empty clip.
- **`SystemMicPermissionGate`** → real `permission_handler`: `Permission.microphone.request()` → `status.isGranted`; on `isPermanentlyDenied` surface the Settings deep-link (PRD §9).
- **`SystemTranscriptionService`** → call the new server endpoint (3.3). No longer returns `''`.

### 3.3 New Flutter transcription client (server call)

Follow the `mcp_catalog_service.dart` pattern (uses `authenticatedDioProvider` so the JWT is auto-attached by `AuthInterceptor`):

```dart
class ServerTranscriptionService implements TranscriptionService {
  ServerTranscriptionService({required Dio dio, required String baseUrl})
      : _dio = dio, _baseUrl = baseUrl;
  final Dio _dio; final String _baseUrl;

  @override
  Future<String> transcribe(RecordedClip clip) async {
    if (clip.bytes.isEmpty) return '';
    final normalized = ApiClient.normalizeBaseUrl(_baseUrl);
    final form = FormData.fromMap({
      'audio': MultipartFile.fromBytes(clip.bytes, filename: 'clip.m4a',
          contentType: MediaType.parse(clip.mimeType)),
      if (_conversationId != null) 'conversation_id': _conversationId,
      if (_cursorContext != null) 'cursor_context': _cursorContext, // see §4
    });
    final res = await _dio.post<Map<String, dynamic>>(
      '$normalized/api/v1/transcription', data: form,
      options: Options(validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30)));
    final code = res.statusCode ?? 0;
    if (code == 401 || code == 403) throw MicButtonException('Sign in again to use voice');
    if (code != 200) throw MicButtonException('Transcription failed ($code)');
    return (res.data?['text'] as String?)?.trim() ?? '';
  }
}
```

Override `transcriptionServiceProvider` to build `ServerTranscriptionService` with `ref.watch(authenticatedDioProvider)` + the active account's base URL (same source the chat screen uses).

### 3.4 `cursor_context` — what the client sends for accuracy

To feed layer-2 (code-symbol) context, the client passes a `cursor_context` string = the current composer text (cheap win: Whisper biases toward continuing it). Richer: include `@`-mentioned filenames and code blocks already in the thread.

---

## §4 — Mid-prompt dictation (insert at cursor — the REQUIRED fix)

> **Broken in the current design even once the engine works.** `ComposerController.appendTranscription` (chat_screen.dart:665) always glues text to the END and jumps the cursor to the end. The user explicitly requires mid-prompt dictation.

### 4.1 Rewrite `appendTranscription` → `insertTranscriptionAtSelection`

```dart
({String text, int caret}) insertTranscriptionAtSelection(
    String transcribed, TextSelection selection) {
  final fragment = transcribed.trim();
  if (fragment.isEmpty) return (text: state.text, caret: selection.baseOffset);
  final existing = state.text;
  final start = selection.start.clamp(0, existing.length);
  final end = selection.end.clamp(0, existing.length);
  final before = existing.substring(0, start);
  final after  = existing.substring(end);
  final needLeading  = before.isNotEmpty && !before.endsWith(' ');
  final needTrailing = after.isNotEmpty && !after.startsWith(' ');
  final glued = '${needLeading ? '$before ' : before}$fragment'
                '${needTrailing ? ' $after' : after}';
  final caret = (needLeading ? before.length + 1 : before.length) + fragment.length;
  state = state.copyWith(text: glued);
  return (text: glued, caret: caret);
}
```

### 4.2 Update the effect handler (chat_screen.dart:2682-2686)

```dart
final sel = widget.textController.selection;
final result = widget.composerNotifier.insertTranscriptionAtSelection(text, sel);
widget.textController.value = TextEditingValue(
  text: result.text,
  selection: TextSelection.collapsed(offset: result.caret), // caret AFTER insert
);
```

### 4.3 "Start dictation in the middle of typing" UX

With §4.1/§4.2: type half a prompt → place cursor anywhere → hold mic → speak → released text appears at that cursor with the caret right after it → keep typing. Keep lock-to-hands-free working with cursor-insert. Update `composer_test.dart` + `mic_button_controller_test.dart` for the new insert semantics (mid-text, start, end, with/without selection range).

---

## §5 — Task breakdown (for Ralph)

Order matters: §4 (cursor-insert) and the server overlay can proceed in parallel; the Flutter recording/client comes after the server endpoint exists. Native-plugin compilation (`record`/`permission_handler`) MUST run on a host with Xcode/Android SDK — Ralph can scaffold + unit-test the Dart logic against fakes, but the on-device build/verify is a Mac/WSL step.

| # | Task | Where | Sandbox-safe? |
|---|---|---|---|
| T1 | Rewrite `appendTranscription` → `insertTranscriptionAtSelection` + update `_handleEffect` | `chat_screen.dart` | ✅ yes |
| T2 | Update `composer_test.dart` + `mic_button_controller_test.dart` for cursor-insert | tests | ✅ yes |
| T3 | Create `transcription/` overlay (`router.py`, `backends.py`, `context.py`, `dictionary.py`) | `.pockethands-patches/v0/openhands/server/transcription/` | ✅ yes |
| T4 | Wire `transcription_router` into `app_server/app.py` | overlay | ✅ yes |
| T5 | Overlay tests `test_transcription_router.py` (mock backend, **per-user isolation**, auth) | overlay tests | ✅ yes |
| T6 | Add `record` + `permission_handler` to `pubspec.yaml` | Flutter | ⚠️ build needs host |
| T7 | Real `SystemMicButtonService` (record) + `SystemMicPermissionGate` (permission_handler) | `mic_button_service.dart` | ⚠️ build needs host |
| T8 | `ServerTranscriptionService` + provider override | `mic_button_service.dart` + new file | ✅ Dart logic testable with fake Dio |
| T9 | Send `cursor_context` (composer text) from the mic flow | `chat_screen.dart` | ✅ yes |
| T10 | Dictionary write endpoint + Flutter "add term / correct word" affordance | overlay + Flutter | ✅ logic; UI optional v1.1 |
| T11 | Write `docs/POCKETHANDS_PORTABLE_DEPLOY_README.md` (server-agnostic deploy + env manifest + transcription notes) | docs | ✅ yes |

**v1 minimum (ship-blocking):** T1–T9 + T11. T10 (learned dictionary WRITES) can land in v1.1 — the READ side (seeded from the user's own repo symbols) is enough for Cursor-grade day-one accuracy.

## §6 — Deploy (server overlay → live)

Follow `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md` exactly. Delta for this feature:

1. **Pre-flight (Mac):** commit everything; `flutter analyze` + `flutter test` green; overlay pytest green.
2. **Get a Groq API key** → store at `~/.config/openhandapp/groq_api_key` (`chmod 600`, NEVER commit — rule 2). Add its value to `/home/claude/openhands-app.env` on WSL.
3. **Rsync overlay** Mac → WSL (`.pockethands-patches/v0/` → `…/patches/v0/`).
4. **New `Dockerfile.v<N>`** on WSL: `FROM` previous tag + `COPY patches/v0/openhands/server/transcription/ /app/openhands/server/transcription/` + `COPY patches/v0/openhands/app_server/app.py /app/openhands/app_server/app.py` + strip `__pycache__`. (For `local` backend later: add `RUN pip install faster-whisper` + ffmpeg.)
5. **`docker build`** → tag `pockethands-openhands:<sha>-patches-v<N>`.
6. **systemd drop-in:** add `-e POCKETHANDS_TRANSCRIPTION_BACKEND=${POCKETHANDS_TRANSCRIPTION_BACKEND}` + `-e GROQ_API_KEY=${GROQ_API_KEY}` (+ optional vars) to `ExecStart`.
7. **Swap image tag** in `/home/claude/openhands-app.env`; `systemctl --user restart openhands-app`.
8. **Smoke:** `curl -F audio=@sample.m4a -H "Authorization: Bearer <jwt>" https://oh.jeltechsolutions.com/api/v1/transcription` → `{text: ...}`. Then phone: hold mic, speak a code-heavy sentence, confirm backticks + symbol accuracy + cursor-insert.

## §7 — Acceptance criteria

- [ ] Holding the mic on a real phone records audio and returns real transcribed text (not the stub).
- [ ] A spoken `handleUserAuthCallback` / `git diff` / `pubspec.yaml` transcribes accurately (context injection working).
- [ ] Dictating with the cursor mid-prompt inserts AT the cursor, caret lands after the insert, keep typing — NOT appended to the end.
- [ ] **Two users NEVER see each other's dictionary or conversation context (per-user isolation test green — rule 3).**
- [ ] `GROQ_API_KEY` is NOT in git; backend is swappable via env with zero code change.
- [ ] Moving to a new server = same overlay + env vars; transcription works with no extra code (self-deploy verified).
- [ ] On permission-denied / empty / network failure, the user's typed text is NEVER discarded; a non-blocking SnackBar shows instead.

## §8 — Open questions / future

- **Streaming/partial results:** v1 is record-then-transcribe. Real-time streaming is a bigger lift (websocket + streaming Whisper) — defer.
- **Dictionary UI:** v1.1 — a "tap a word → correct it → learns" affordance + a Settings screen to manage terms.
- **Latency:** Groq `whisper-large-v3` is fast (~sub-second for short clips). If slow, the `local` backend on a GPU server is the escape hatch.
- **Cost guard:** `POCKETHANDS_TRANSCRIPTION_MAX_SECONDS` caps clip length; consider a per-user daily quota if multi-user opens up.

---

## §9 — Portable deploy: host this on ANY server (AWS, etc.) seamlessly

> **User requirement (2026-05-29):** today the server is a local box at home; later it'll move to AWS (or any cloud host). Moving must be **seamless** — the Whisper transcription feature (and everything else) must come along automatically with zero re-plumbing. This is a first-class property, not an afterthought.

### 9.1 The portability guarantee (why it already mostly works)

The transcription subsystem is **server-agnostic by construction**:

- **It ships as an overlay in THIS git repo** (`.pockethands-patches/v0/openhands/server/transcription/`). Any host that runs the standard PocketHands rebuild gets it baked into the image. NOTHING is hand-installed on the home box that a new server wouldn't get from the repo.
- **All host-specific behaviour is env-var driven** (§2.3): backend choice, API keys, post-process toggle, max-seconds. No code references the home box. Moving hosts = move the env file.
- **Per-user state is path-namespaced** (`~/.openhands/users/<sub>/...`), so it travels with whatever volume the new host mounts for OpenHands state — same as every other per-user OpenHands artifact (chats, settings, MCP config, **transcription dictionaries**).

### 9.2 What must NOT leak a host assumption (build this in)

When implementing, enforce these so an AWS move is a no-op:

- **No hardcoded `100.74.102.102` / `oh.jeltechsolutions.com` / home-box paths** anywhere in `transcription/`. The router binds to the app; the Flutter client uses the user's configured base URL (already the case via `authenticatedDioProvider`).
- **No assumption of a local GPU.** The default `groq` backend is a pure HTTP call — identical on a tiny AWS `t3.micro` or a home box. `local` faster-whisper is the ONLY host-capability-dependent path, and it's opt-in via env.
- **Secrets via env, never baked into the image.** `GROQ_API_KEY` is injected at `docker run` / task-launch time — same image runs on home + AWS with different keys.
- **No reliance on WSL-specifics** in the transcription code. The WSL bits (systemd `--user`, `wsl -d Ubuntu-24.04`) are deploy-mechanism only; on AWS the equivalent is a plain Linux systemd unit or an ECS/Docker task. The overlay code is identical.

### 9.3 New task — write a portable deploy README (T11)

Add `docs/POCKETHANDS_PORTABLE_DEPLOY_README.md`. It must cover hosting the WHOLE PocketHands server (not just Whisper) on a fresh server, written so a future operator can stand up an AWS box from scratch. Contents:

1. **Prereqs:** Docker, a domain + TLS (Caddy or ALB), the GitHub OAuth app callback URL pointed at the new host, the JWT secret.
2. **Bring the image:** either (a) rebuild from this repo's overlay on the new host (`FROM` pinned OpenHands → `COPY patches/v0/...` → `docker build`), or (b) push the built image to ECR/GHCR and `docker pull` on AWS. Document both.
3. **The full env-var manifest** (one table): every `POCKETHANDS_*`, `OPENHANDS_*`, `GROQ_API_KEY`, JWT secret, OAuth client id/secret, allowed-logins, etc. — marking which are secret (inject at runtime, never commit) vs config.
4. **Per-user state volume:** mount a persistent disk/EBS at the OpenHands state dir so `~/.openhands/users/<sub>/...` (chats, settings, **transcription dictionaries**) survive restarts/redeploys.
5. **The transcription feature specifically:** set `POCKETHANDS_TRANSCRIPTION_BACKEND` + key; note the `local` backend needs `pip install faster-whisper` + ffmpeg + (optionally) a GPU instance.
6. **Smoke checklist:** `/api/v1/web-client/config` 200, OAuth round-trip, a transcription POST returns text, two-user isolation spot-check.
7. **AWS-flavoured notes:** ECS/Fargate task def vs a single EC2 + systemd; where env/secrets live (SSM Parameter Store / Secrets Manager) so `GROQ_API_KEY` is never in the image or repo.

> Keep the README server-agnostic (AWS as the worked example, applicable to any Linux/Docker host). Reference — don't duplicate — the existing WSL flow in `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`; the new README is the "different/cloud host" companion. This task is **part of v1** — the user wants the portability story landed alongside the feature.
