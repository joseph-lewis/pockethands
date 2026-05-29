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
