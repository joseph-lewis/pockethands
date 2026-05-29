"""End-to-end context-injection chain test (PRD §7 AC-2, §2.1 ``backends.py``).

Box 2 of the tracker: *"A spoken ``handleUserAuthCallback`` / ``git diff`` /
``pubspec.yaml`` transcribes accurately (context injection working)."*

The *spoken* half (real phone + live Whisper) is Joseph's on-device E2E
(`docs/test-reports/2026-05-30-voice-input-real-phone-joseph-e2e-script.md`).
The *code* half — that those exact code symbols are extracted into the biasing
prompt AND actually forwarded to the Whisper API as the ``prompt`` multipart
field — is fully sandbox-verifiable, and this pins it.

We mock ``httpx.AsyncClient`` (httpx is already a dep; no respx needed) to
capture the outgoing multipart request, so NO real Groq/OpenAI call is made.
This proves the whole lever: ``build_context_prompt`` → ``backend.transcribe``
→ outgoing ``prompt`` field carries the code vocabulary that biases the decoder.
"""
from __future__ import annotations

import asyncio

import pytest

from openhands.server.transcription import backends, context

# The verbatim code symbols from the box-2 / §7 AC-2 acceptance phrase.
_ACCEPTANCE_PHRASE = (
    'call handleUserAuthCallback then run git diff and update pubspec.yaml'
)
_EXPECTED_SYMBOLS = ('handleUserAuthCallback', 'git', 'diff', 'pubspec.yaml')


class _FakeResponse:
    status_code = 200

    @staticmethod
    def json() -> dict:
        return {'text': 'call handleUserAuthCallback then run git diff', 'language': 'en'}


class _CapturingAsyncClient:
    """Stand-in for ``httpx.AsyncClient`` that records the outgoing POST."""

    last_data: dict | None = None
    last_files: dict | None = None

    def __init__(self, *args, **kwargs) -> None:
        pass

    async def __aenter__(self) -> '_CapturingAsyncClient':
        return self

    async def __aexit__(self, *exc) -> bool:
        return False

    async def post(self, url, *, headers=None, data=None, files=None) -> _FakeResponse:
        type(self).last_data = data
        type(self).last_files = files
        return _FakeResponse()


def test_acceptance_symbols_survive_into_context_prompt() -> None:
    """The exact box-2 code symbols are extracted into the biasing prompt."""
    prompt = context.build_context_prompt(
        user_id='github:1',
        conversation_id=None,
        cursor_context=_ACCEPTANCE_PHRASE,
        dictionary=[],
    )
    for symbol in _EXPECTED_SYMBOLS:
        assert symbol in prompt.split(), f'{symbol!r} missing from context prompt'


def test_context_prompt_is_forwarded_to_whisper_api(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Full chain: built prompt is sent to the Whisper backend as ``prompt``."""
    monkeypatch.setenv('GROQ_API_KEY', 'gsk_test_not_a_real_key')
    monkeypatch.setattr(backends.httpx, 'AsyncClient', _CapturingAsyncClient)
    _CapturingAsyncClient.last_data = None

    prompt = context.build_context_prompt(
        user_id='github:1',
        conversation_id=None,
        cursor_context=_ACCEPTANCE_PHRASE,
        dictionary=[],
    )
    backend = backends.get_backend()  # default groq
    text, lang = asyncio.run(
        backend.transcribe(b'fake-audio', mime='audio/m4a', prompt=prompt, language=None)
    )

    sent = _CapturingAsyncClient.last_data
    assert sent is not None, 'backend made no POST'
    assert sent['model'] == backends._GROQ_MODEL
    sent_prompt = sent.get('prompt', '')
    for symbol in _EXPECTED_SYMBOLS:
        assert symbol in sent_prompt.split(), (
            f'{symbol!r} did not reach the Whisper prompt field'
        )
    # The audio rides along as the multipart file, separate from the prompt.
    assert _CapturingAsyncClient.last_files is not None
    assert text  # backend still returns the decoded text


def test_empty_context_sends_no_prompt_field(monkeypatch: pytest.MonkeyPatch) -> None:
    """No cursor/dictionary/convo context → no ``prompt`` field (clean call)."""
    monkeypatch.setenv('GROQ_API_KEY', 'gsk_test_not_a_real_key')
    monkeypatch.setattr(backends.httpx, 'AsyncClient', _CapturingAsyncClient)
    _CapturingAsyncClient.last_data = None

    prompt = context.build_context_prompt(
        user_id='github:1', conversation_id=None, cursor_context=None, dictionary=[]
    )
    assert prompt == ''
    backend = backends.get_backend()
    asyncio.run(
        backend.transcribe(b'fake-audio', mime='audio/m4a', prompt=prompt, language=None)
    )
    assert 'prompt' not in (_CapturingAsyncClient.last_data or {})
