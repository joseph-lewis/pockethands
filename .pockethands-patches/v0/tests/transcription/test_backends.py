"""Backend selection + config tests (PRD §1.2 / §2.5).

Pure-Python — runs in the local Ralph shell. We assert env-var → class wiring and
the "missing key raises a clear error BEFORE any network call" contract; we do
NOT make real Groq/OpenAI calls (no respx dependency available locally).
"""
from __future__ import annotations

import asyncio

import pytest

from openhands.server.transcription import backends


def test_default_backend_is_groq(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(backends.BACKEND_ENV, raising=False)
    assert isinstance(backends.get_backend(), backends.GroqWhisperBackend)


@pytest.mark.parametrize(
    'value,cls',
    [
        ('groq', backends.GroqWhisperBackend),
        ('openai', backends.OpenAIWhisperBackend),
        ('local', backends.LocalFasterWhisperBackend),
        ('GROQ', backends.GroqWhisperBackend),  # case-insensitive
    ],
)
def test_backend_env_selection(monkeypatch: pytest.MonkeyPatch, value, cls) -> None:
    monkeypatch.setenv(backends.BACKEND_ENV, value)
    assert isinstance(backends.get_backend(), cls)


def test_unknown_backend_raises(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(backends.BACKEND_ENV, 'nope')
    with pytest.raises(backends.TranscriptionError):
        backends.get_backend()


@pytest.mark.parametrize(
    'mime,expected_ext',
    [
        ('audio/aac', 'm4a'),  # the Flutter recorder's AAC-in-MP4 default
        ('audio/mp4', 'm4a'),
        ('audio/m4a', 'm4a'),
        ('audio/ogg; codecs=opus', 'ogg'),  # Android opus
        ('audio/opus', 'ogg'),
        ('audio/wav', 'wav'),
        ('audio/x-wav', 'wav'),
        ('audio/flac', 'flac'),
        ('audio/webm', 'webm'),
        ('audio/mpeg', 'mp3'),
        ('audio/mp3', 'mp3'),
        (None, 'm4a'),  # missing → recorder's default container
        ('application/octet-stream', 'm4a'),  # unknown → safe default
    ],
)
def test_multipart_filename_has_groq_accepted_extension(mime, expected_ext) -> None:
    """REGRESSION (2026-06-18): Groq/OpenAI Whisper decide the audio container by
    the multipart filename's *extension*, NOT the Content-Type. The old code sent
    the part as ``('clip', ...)`` with NO extension, so EVERY real upload got
    HTTP 400 "file must be one of [... m4a ogg wav ...]", which the router turned
    into a 502 "Transcription backend unavailable" — voice input failed 100% of
    the time. The fix derives a valid extension from the MIME. This pins that the
    multipart part is always named ``clip.<accepted-ext>``.
    """
    files = backends._multipart_files(b'\x00\x01\x02', mime)
    filename = files['file'][0]
    assert filename == f'clip.{expected_ext}'
    # And that extension must be in Groq's documented allow-list.
    assert expected_ext in {
        'flac', 'mp3', 'mp4', 'mpeg', 'mpga', 'm4a', 'ogg', 'opus', 'wav', 'webm',
    }


def test_groq_missing_key_raises_before_network(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv('GROQ_API_KEY', raising=False)
    backend = backends.GroqWhisperBackend()
    with pytest.raises(backends.TranscriptionError):
        asyncio.run(
            backend.transcribe(b'audio', mime='audio/m4a', prompt='ctx', language=None)
        )


def test_openai_missing_key_raises_before_network(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv('OPENAI_API_KEY', raising=False)
    backend = backends.OpenAIWhisperBackend()
    with pytest.raises(backends.TranscriptionError):
        asyncio.run(
            backend.transcribe(b'audio', mime='audio/m4a', prompt='ctx', language=None)
        )
