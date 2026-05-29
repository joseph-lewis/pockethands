"""FastAPI router for voice-input transcription (PRD §2.1 ``router.py``).

Mounts under ``/api/v1/transcription``:

  - POST ""             — transcribe an uploaded audio clip. Builds the per-user
                          context-injection prompt, calls the configured Whisper
                          backend, optionally LLM-post-processes, returns
                          ``{text, detectedLanguage, durationMs}``.
  - POST "/dictionary"  — learn a term / correction into the CALLER'S OWN
                          per-user dictionary (rule 3).

Security / DI: uses ``get_user_auth(request)`` (NOT ``UserAuth.get_instance``) —
the working factory that resolves the configured ``user_auth_class`` (host
guardrail [2026-05-20 06:58]). The returned ``user_id`` (``github:<id>``) is the
per-user isolation key: dictionary reads/writes and conversation context are ALL
scoped to it, never aggregated across users.
"""
from __future__ import annotations

import logging
import os
from typing import Any

from fastapi import APIRouter, File, Form, HTTPException, Request, UploadFile

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from .backends import TranscriptionError, get_backend
from .context import build_context_prompt
from .dictionary import add_term, load_user_dictionary, record_correction

logger = logging.getLogger(__name__)

transcription_router = APIRouter(prefix='/api/v1/transcription', tags=['transcription'])

#: Coarse cost guard. We can't cheaply decode duration server-side, so we cap the
#: payload at an upper-bound byte size implied by ``MAX_SECONDS`` at a generous
#: ~32 KB/s ceiling (well above opus 64 kbps ≈ 8 KB/s). Rejects runaway uploads
#: without false-positives on real short clips.
_MAX_SECONDS_ENV = 'POCKETHANDS_TRANSCRIPTION_MAX_SECONDS'
_DEFAULT_MAX_SECONDS = 60
_BYTES_PER_SECOND_CEILING = 32 * 1024

_POSTPROCESS_ENV = 'POCKETHANDS_TRANSCRIPTION_POSTPROCESS'


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


def _max_bytes() -> int:
    try:
        seconds = int(os.environ.get(_MAX_SECONDS_ENV, _DEFAULT_MAX_SECONDS))
    except ValueError:
        seconds = _DEFAULT_MAX_SECONDS
    return max(1, seconds) * _BYTES_PER_SECOND_CEILING


async def maybe_postprocess(user_id: str, text: str, prompt: str | None) -> str:
    """Optional LLM cleanup (context-injection layer 3, PRD §2.4).

    When ``POCKETHANDS_TRANSCRIPTION_POSTPROCESS`` is on we run the raw transcript
    through the user's own active LLM profile (punctuation, self-corrections,
    backtick code identifiers). The concrete LLM call lives behind a guarded seam
    so the overlay imports cleanly without upstream; on ANY error — or when the
    seam is absent — we return the RAW transcript. We NEVER throw away the user's
    words (criterion 7 spirit).
    """
    if os.environ.get(_POSTPROCESS_ENV, 'true').strip().lower() in ('0', 'false', 'no'):
        return text
    if not text:
        return text
    try:
        from .postprocess import clean_transcript  # type: ignore[import-not-found]
    except Exception:  # noqa: BLE001 — seam not present → keep raw text
        return text
    try:
        cleaned = await clean_transcript(user_id, text, prompt)
    except Exception:  # noqa: BLE001 — any LLM error → keep raw text
        logger.debug('transcription post-process failed; returning raw text', exc_info=True)
        return text
    return (cleaned or '').strip() or text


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
    if len(audio_bytes) > _max_bytes():
        raise HTTPException(413, 'Audio clip too long')

    prompt = build_context_prompt(
        user_id=user_id,
        conversation_id=conversation_id,
        cursor_context=cursor_context,
        dictionary=load_user_dictionary(user_id),
    )
    backend = get_backend()
    try:
        text, detected_language = await backend.transcribe(
            audio_bytes, mime=audio.content_type, prompt=prompt, language=language
        )
    except TranscriptionError as exc:
        logger.warning('transcription backend error: %s', exc)
        raise HTTPException(502, 'Transcription backend unavailable') from exc

    text = await maybe_postprocess(user_id, text, prompt)
    return {'text': text, 'detectedLanguage': detected_language, 'durationMs': 0}


@transcription_router.post('/dictionary')
async def update_dictionary(
    request: Request,
    term: str | None = Form(None),
    wrong_text: str | None = Form(None),
    correct_text: str | None = Form(None),
) -> dict[str, Any]:
    """Learn a term / correction into the CALLER'S OWN dictionary (rule 3)."""
    user_id = await _require_user_id(request)
    if term:
        ok = add_term(user_id, term)
    elif correct_text:
        ok = record_correction(user_id, wrong_text, correct_text)
    else:
        raise HTTPException(400, 'Provide `term` or `correct_text`')
    if not ok:
        raise HTTPException(400, 'Could not record term')
    return {'ok': True, 'terms': load_user_dictionary(user_id)}
