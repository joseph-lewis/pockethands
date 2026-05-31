"""Endpoint tests for `openhands.server.questions.router` (PRD §4, T14).

`POST /api/v1/conversation/{id}/answer-round` exercised through FastAPI's
`TestClient`, with `get_user_auth` monkeypatched on the router module and the
process-wide answer registry / injector swapped for per-test fakes.

Covers:

1. Happy path — resolve a pending round + inject the next user turn → 200
   {resolved:true, injected:true}.
2. Unknown round (none pending) → 200 {resolved:false} (best-effort inject).
3. Missing JWT → 401.
4. Bad payload (wrong schema discriminator / missing round_id) → 422.
5. Cross-conversation answer for a pending round → 403, no resolve.
6. ISOLATION: user B cannot resolve user A's pending round → 403, A's Future
   stays pending (answer scoped to the caller's conversation/identity only).
7. Duplicate answer for an already-resolved round → 409.
8. Injection failure never 500s the resume → 200 {resolved:true, injected:false}.
"""
from __future__ import annotations

import asyncio

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('pydantic')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.questions import router as qrouter  # noqa: E402
from openhands.server.questions.answer_registry import (  # noqa: E402
    AnswerRoundRegistry,
)
from openhands.server.questions.router import (  # noqa: E402
    AnswerTurnInjector,
    answer_round_router,
)


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _run(coro):
    """Run *coro* to completion on a fresh, explicitly-managed event loop.

    Replaces ``asyncio.get_event_loop().run_until_complete(...)``, which on
    Python 3.12+ warns when there is no running loop and is removed outright in
    3.14 (so the bare idiom fails on a 3.14 dev host even though it passes in the
    Py3.12 container). Creating + setting our own loop keeps the registry's
    ``create_future()`` deterministic on every host Python version.
    """
    loop = asyncio.new_event_loop()
    try:
        asyncio.set_event_loop(loop)
        return loop.run_until_complete(coro)
    finally:
        asyncio.set_event_loop(None)
        loop.close()


# --------------------------------------------------------------------------
# Fakes
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


class _RecordingInjector(AnswerTurnInjector):
    def __init__(self, *, succeed: bool = True, raises: bool = False) -> None:
        self.calls: list[tuple[str, str, str]] = []
        self._succeed = succeed
        self._raises = raises

    async def inject(self, *, conversation_id, user_id, answer) -> bool:
        self.calls.append((conversation_id, user_id, answer.round_id))
        if self._raises:
            raise RuntimeError('boom')
        return self._succeed


def _answer_body(round_id: str) -> dict:
    return {
        'schema': 'pockethands.answer.v1',
        'round_id': round_id,
        'answers': [
            {'question_id': 'q1', 'selected_option_ids': ['o1'], 'other_text': None}
        ],
    }


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    *,
    registry: AnswerRoundRegistry,
    injector: AnswerTurnInjector | None = None,
    user_id: str | None = 'alice',
    raise_on_auth: bool = False,
) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        if raise_on_auth:
            from fastapi import HTTPException, status

            raise HTTPException(status.HTTP_401_UNAUTHORIZED, 'bad token')
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(qrouter, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(qrouter, 'get_answer_round_registry', lambda: registry)
    if injector is not None:
        monkeypatch.setattr(qrouter, 'get_answer_turn_injector', lambda: injector)

    app = FastAPI()
    app.include_router(answer_round_router)
    return TestClient(app)


# --------------------------------------------------------------------------
# Tests
# --------------------------------------------------------------------------


def test_happy_path_resolves_and_injects(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(succeed=True)
    future = _run(
        registry.register('qr_a', conversation_id='conv-1', user_id='alice')
    )
    client = _make_client(monkeypatch, registry=registry, injector=injector)

    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 200
    assert resp.json() == {'round_id': 'qr_a', 'resolved': True, 'injected': True}
    assert injector.calls == [('conv-1', 'alice', 'qr_a')]
    assert future.done()
    assert future.result().round_id == 'qr_a'


def test_unknown_round_still_injects_resolved_false(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(succeed=True)
    client = _make_client(monkeypatch, registry=registry, injector=injector)

    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_none')
    )
    assert resp.status_code == 200
    assert resp.json() == {
        'round_id': 'qr_none',
        'resolved': False,
        'injected': True,
    }
    assert injector.calls == [('conv-1', 'alice', 'qr_none')]


def test_missing_jwt_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    client = _make_client(monkeypatch, registry=registry, raise_on_auth=True)
    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 401


def test_no_user_identity_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    client = _make_client(monkeypatch, registry=registry, user_id=None)
    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 401


def test_bad_schema_discriminator_is_422(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    client = _make_client(monkeypatch, registry=registry)
    body = _answer_body('qr_a')
    body['schema'] = 'pockethands.question.v1'  # wrong literal
    resp = client.post('/api/v1/conversation/conv-1/answer-round', json=body)
    assert resp.status_code == 422


def test_missing_round_id_is_422(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    client = _make_client(monkeypatch, registry=registry)
    body = _answer_body('qr_a')
    del body['round_id']
    resp = client.post('/api/v1/conversation/conv-1/answer-round', json=body)
    assert resp.status_code == 422


def test_cross_conversation_answer_is_403(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(succeed=True)
    future = _run(
        registry.register('qr_a', conversation_id='conv-1', user_id='alice')
    )
    client = _make_client(monkeypatch, registry=registry, injector=injector)

    # Answer posted to a DIFFERENT conversation than the round was raised in.
    resp = client.post(
        '/api/v1/conversation/conv-OTHER/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 403
    assert injector.calls == []  # no side effect
    assert not future.done()


def test_isolation_user_b_cannot_resolve_user_a_round(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """T15 isolation gate: an answer round is scoped to its owner only."""
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(succeed=True)
    # Round owned by alice in conv-1.
    future = _run(
        registry.register('qr_a', conversation_id='conv-1', user_id='alice')
    )
    # Mallory is authenticated as a different user, posting to alice's conv.
    client = _make_client(
        monkeypatch, registry=registry, injector=injector, user_id='mallory'
    )

    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 403
    assert injector.calls == []  # no injection on a refused round
    assert not future.done()  # alice's paused turn is untouched


def test_duplicate_answer_is_409(monkeypatch: pytest.MonkeyPatch) -> None:
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(succeed=True)
    _run(
        registry.register('qr_a', conversation_id='conv-1', user_id='alice')
    )
    client = _make_client(monkeypatch, registry=registry, injector=injector)

    first = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert first.status_code == 200
    second = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert second.status_code == 409


def test_injection_failure_does_not_500_the_resume(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    registry = AnswerRoundRegistry()
    injector = _RecordingInjector(raises=True)
    future = _run(
        registry.register('qr_a', conversation_id='conv-1', user_id='alice')
    )
    client = _make_client(monkeypatch, registry=registry, injector=injector)

    resp = client.post(
        '/api/v1/conversation/conv-1/answer-round', json=_answer_body('qr_a')
    )
    assert resp.status_code == 200
    assert resp.json() == {'round_id': 'qr_a', 'resolved': True, 'injected': False}
    # The paused turn was resolved despite the injection blowing up.
    assert future.done()
