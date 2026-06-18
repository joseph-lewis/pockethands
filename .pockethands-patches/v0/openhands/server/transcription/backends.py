"""Pluggable Whisper transcription backends (PRD §1.2 / §2.1 ``backends.py``).

The SAME overlay runs on any host; the backend is chosen at runtime via
``POCKETHANDS_TRANSCRIPTION_BACKEND`` (default ``groq``). This is the one
host-specific decision (PRD §1.2) and it is env-driven, so moving servers is a
config flip — zero code change (the self-deploy guarantee, §9).

| backend  | env value | new dep?            | notes                                   |
|----------|-----------|---------------------|-----------------------------------------|
| Groq     | ``groq``  | none (httpx)        | whisper-large-v3, ``prompt`` biasing    |
| OpenAI   | ``openai``| none (httpx)        | whisper-1, ``prompt`` biasing           |
| local    | ``local`` | faster-whisper+ffmpeg | offline; opt-in on a beefier host     |

Each backend's ``prompt`` argument is the context-injection lever (≤~224 tokens,
already truncated by ``context.build_context_prompt``).
"""
from __future__ import annotations

import logging
import os
import tempfile
from abc import ABC, abstractmethod

import httpx

logger = logging.getLogger(__name__)

BACKEND_ENV = 'POCKETHANDS_TRANSCRIPTION_BACKEND'
DEFAULT_BACKEND = 'groq'

_GROQ_URL = 'https://api.groq.com/openai/v1/audio/transcriptions'
_GROQ_MODEL = 'whisper-large-v3'
_OPENAI_URL = 'https://api.openai.com/v1/audio/transcriptions'
_OPENAI_MODEL = 'whisper-1'

_HTTP_TIMEOUT = 60.0


class TranscriptionError(RuntimeError):
    """Backend could not transcribe (misconfig / upstream error)."""


class TranscriptionBackend(ABC):
    """A speech-to-text backend. Returns ``(text, detected_language | None)``."""

    @abstractmethod
    async def transcribe(
        self, audio: bytes, *, mime: str | None, prompt: str | None, language: str | None
    ) -> tuple[str, str | None]:
        ...


# Groq's (and OpenAI's) Whisper endpoint decides the audio container by the
# *filename extension* of the multipart part — NOT by the Content-Type. A part
# named ``clip`` with no extension is rejected with HTTP 400 "file must be one
# of the following types: [flac mp3 mp4 mpeg mpga m4a ogg opus wav webm]", which
# the router then surfaces as a 502 "Transcription backend unavailable". So we
# MUST give the part a name whose extension is in that allow-list. We derive the
# extension from the incoming MIME (the Flutter recorder sends ``audio/aac`` for
# its AAC-in-MP4/``.m4a`` clips, ``audio/ogg; codecs=opus`` on Android, etc.).
#
# Mapping notes:
#   - ``audio/aac`` → ``.m4a``  (the recorder's container is MP4/M4A; raw "aac"
#     is NOT in Groq's allow-list, but ``m4a`` is and decodes the same bytes).
#   - opus/ogg → ``.ogg`` ; wav → ``.wav`` ; mp3/mpeg → ``.mp3`` ; webm → ``.webm``;
#     mp4/m4a → ``.m4a`` ; flac → ``.flac``.
#   - Unknown/missing MIME falls back to ``.m4a`` (the iOS-default container the
#     recorder produces), so a malformed header never breaks an otherwise-valid
#     upload.
def _extension_for(mime: str | None) -> str:
    m = (mime or '').lower()
    if 'opus' in m or 'ogg' in m:
        return 'ogg'
    if 'wav' in m:
        return 'wav'
    if 'flac' in m:
        return 'flac'
    if 'webm' in m:
        return 'webm'
    if 'mp3' in m or 'mpeg' in m or 'mpga' in m:
        return 'mp3'
    # aac / mp4 / m4a / unknown → the recorder's default MP4/M4A container.
    return 'm4a'


def _multipart_files(audio: bytes, mime: str | None) -> dict:
    filename = f'clip.{_extension_for(mime)}'
    return {'file': (filename, audio, mime or 'application/octet-stream')}


async def _post_openai_compatible(
    url: str,
    model: str,
    api_key: str,
    audio: bytes,
    *,
    mime: str | None,
    prompt: str | None,
    language: str | None,
) -> tuple[str, str | None]:
    """Shared multipart POST for the Groq + OpenAI Whisper-compatible APIs."""
    data: dict[str, str] = {'model': model, 'response_format': 'verbose_json'}
    if prompt:
        data['prompt'] = prompt
    if language:
        data['language'] = language
    async with httpx.AsyncClient(timeout=_HTTP_TIMEOUT) as client:
        resp = await client.post(
            url,
            headers={'Authorization': f'Bearer {api_key}'},
            data=data,
            files=_multipart_files(audio, mime),
        )
    if resp.status_code != 200:
        # Never log the body verbatim (may echo the key); log status only.
        logger.warning('transcription backend HTTP %s from %s', resp.status_code, url)
        raise TranscriptionError(f'backend returned HTTP {resp.status_code}')
    body = resp.json()
    text = (body.get('text') or '').strip()
    return text, body.get('language')


class GroqWhisperBackend(TranscriptionBackend):
    """Groq cloud ``whisper-large-v3`` (PRD-recommended v1 backend)."""

    async def transcribe(self, audio, *, mime, prompt, language):
        key = os.environ.get('GROQ_API_KEY')
        if not key:
            raise TranscriptionError('GROQ_API_KEY is not set')
        return await _post_openai_compatible(
            _GROQ_URL, _GROQ_MODEL, key, audio, mime=mime, prompt=prompt, language=language
        )


class OpenAIWhisperBackend(TranscriptionBackend):
    """OpenAI cloud ``whisper-1`` (fallback if Groq unavailable)."""

    async def transcribe(self, audio, *, mime, prompt, language):
        key = os.environ.get('OPENAI_API_KEY')
        if not key:
            raise TranscriptionError('OPENAI_API_KEY is not set')
        return await _post_openai_compatible(
            _OPENAI_URL, _OPENAI_MODEL, key, audio, mime=mime, prompt=prompt, language=language
        )


class LocalFasterWhisperBackend(TranscriptionBackend):
    """Offline ``faster-whisper`` — opt-in on a host with the dep + ffmpeg.

    Lazily imports ``faster_whisper`` so the overlay imports cleanly on hosts
    (and in unit tests) where the package is absent; selecting ``local`` without
    the dep installed raises a clear :class:`TranscriptionError`.
    """

    async def transcribe(self, audio, *, mime, prompt, language):
        try:
            from faster_whisper import WhisperModel  # type: ignore[import-not-found]
        except ImportError as exc:
            raise TranscriptionError(
                'local backend selected but faster-whisper is not installed'
            ) from exc
        model_name = os.environ.get('POCKETHANDS_WHISPER_MODEL', 'base')
        with tempfile.NamedTemporaryFile(suffix='.audio', delete=True) as tmp:
            tmp.write(audio)
            tmp.flush()
            model = WhisperModel(model_name)
            segments, info = model.transcribe(
                tmp.name, initial_prompt=prompt or None, language=language or None
            )
            text = ' '.join(seg.text for seg in segments).strip()
        detected = getattr(info, 'language', None)
        return text, detected


_BACKENDS: dict[str, type[TranscriptionBackend]] = {
    'groq': GroqWhisperBackend,
    'openai': OpenAIWhisperBackend,
    'local': LocalFasterWhisperBackend,
}


def get_backend() -> TranscriptionBackend:
    """Instantiate the backend named by ``POCKETHANDS_TRANSCRIPTION_BACKEND``.

    Read at call time so a deploy can flip the backend without a restart of this
    module's import. Unknown value → :class:`TranscriptionError`.
    """
    kind = os.environ.get(BACKEND_ENV, DEFAULT_BACKEND).strip().lower()
    cls = _BACKENDS.get(kind)
    if cls is None:
        raise TranscriptionError(
            f'unknown {BACKEND_ENV}={kind!r}; expected one of {sorted(_BACKENDS)}'
        )
    return cls()
