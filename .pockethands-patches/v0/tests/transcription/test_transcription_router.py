"""Transcription router HTTP-contract tests (PRD §2.5).

FastAPI-gated: skips cleanly in the local Ralph shell (no FastAPI), runs on the
deployed image. The pure-Python isolation guarantee is covered unconditionally by
``test_dictionary_isolation.py``; this module proves the HTTP surface (auth,
empty/over-length audio, backend wiring, and end-to-end per-user isolation
through the actual router).
"""
from __future__ import annotations

from pathlib import Path

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.transcription import dictionary as dict_module  # noqa: E402
from openhands.server.transcription import router as router_module  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


class _CapturingBackend:
    """Echoes back the prompt it was handed so tests can inspect context."""

    last_prompt: str | None = None

    async def transcribe(self, audio, *, mime, prompt, language):
        type(self).last_prompt = prompt
        return 'transcribed text', 'en'


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.transcription_router)
    return app


def _patch_user(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


@pytest.fixture(autouse=True)
def _isolated_state(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv(dict_module.STATE_DIR_ENV, str(tmp_path))
    # Deterministic backend + no post-process LLM seam in unit tests.
    monkeypatch.setattr(router_module, 'get_backend', lambda: _CapturingBackend())
    monkeypatch.setenv(router_module._POSTPROCESS_ENV, 'false')


def test_unauthenticated_caller_gets_401(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user(monkeypatch, None)
    resp = TestClient(_make_app()).post(
        '/api/v1/transcription', files={'audio': ('clip.m4a', b'abc', 'audio/m4a')}
    )
    assert resp.status_code == 401


def test_empty_audio_gets_400(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user(monkeypatch, 'github:1')
    resp = TestClient(_make_app()).post(
        '/api/v1/transcription', files={'audio': ('clip.m4a', b'', 'audio/m4a')}
    )
    assert resp.status_code == 400


def test_over_length_audio_gets_413(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user(monkeypatch, 'github:1')
    monkeypatch.setenv(router_module._MAX_SECONDS_ENV, '1')  # tiny cap
    big = b'x' * (64 * 1024)  # > 1s * 32KB/s ceiling
    resp = TestClient(_make_app()).post(
        '/api/v1/transcription', files={'audio': ('clip.m4a', big, 'audio/m4a')}
    )
    assert resp.status_code == 413


def test_happy_path_returns_text(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user(monkeypatch, 'github:1')
    resp = TestClient(_make_app()).post(
        '/api/v1/transcription',
        files={'audio': ('clip.m4a', b'audio-bytes', 'audio/m4a')},
        data={'cursor_context': 'call handleUserAuthCallback'},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['text'] == 'transcribed text'
    assert body['detectedLanguage'] == 'en'
    # Cursor symbols made it into the biasing prompt.
    assert 'handleUserAuthCallback' in (_CapturingBackend.last_prompt or '')


def test_dictionary_isolation_through_router(monkeypatch: pytest.MonkeyPatch) -> None:
    """User A learns a term; user B's transcription prompt never includes it."""
    client = TestClient(_make_app())

    _patch_user(monkeypatch, 'github:42229769')  # user A
    add = client.post(
        '/api/v1/transcription/dictionary', data={'term': 'SecretTermA'}
    )
    assert add.status_code == 200, add.text
    assert 'SecretTermA' in add.json()['terms']

    _patch_user(monkeypatch, 'github:99999999')  # user B
    client.post(
        '/api/v1/transcription', files={'audio': ('c.m4a', b'b', 'audio/m4a')}
    )
    assert 'SecretTermA' not in (_CapturingBackend.last_prompt or '')


def test_dictionary_requires_a_term(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user(monkeypatch, 'github:1')
    resp = TestClient(_make_app()).post('/api/v1/transcription/dictionary', data={})
    assert resp.status_code == 400
