"""Endpoint tests for `POST /api/v1/ralph/classify` (PRD §4.1 / §4.2).

Covers the four contract branches of the autopilot-routing classify route:

- empty / whitespace `message`        → ``422 empty_message``
- model unavailable (seam → ``None``) → deterministic ``agent`` fallback
- well-formed model JSON              → passthrough (``source:"llm"``)
- malformed model JSON                → deterministic ``agent`` fallback

The route NEVER returns 5xx for a model failure (§4.1): a broken classifier
must silently degrade to a plain agent turn, not break the send. These tests
inject the `classify_task_route` seam directly (monkeypatch) so nothing here
needs an LLM, settings, or the WSL image — the deployed OpenHands image runs
the same code against the real seam.

WSL REBUILD: this is a Mac-side overlay test. The classify route + its
`classify_task_route` seam live under `.pockethands-patches/v0/...` and only
take effect inside the OpenHands server image. A HUMAN must trigger the WSL
rebuild per runbook §2.5 for the route (and therefore this test against the
live image) to pick up the overlay. On the Mac host FastAPI is absent, so this
module `importorskip`s cleanly and is exercised for real only in CI / the image.
"""
from __future__ import annotations

from typing import Optional

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402

# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    *,
    user_id: Optional[str] = 'joseph-lewis',
) -> TestClient:
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    return TestClient(app)


def _set_classifier(monkeypatch: pytest.MonkeyPatch, raw: Optional[str]):
    """Replace the `classify_task_route` seam with an async stub returning `raw`.

    `raw` is what the model layer would hand back (a JSON string, garbage, or
    ``None`` when the seam is unavailable). The route's `_parse_classification`
    is the unit under test on top of it.
    """

    async def _fake_classify(user_id, message, *, conversation_id, selected_repository):
        return raw

    monkeypatch.setattr(ralph_routes, 'classify_task_route', _fake_classify)


_BODY = {'message': 'build the whole thing overnight', 'conversation_id': 'c-1'}


# --------------------------------------------------------------------------
# 422 — empty message
# --------------------------------------------------------------------------


def test_classify_empty_message_is_422(monkeypatch):
    # The seam must never even be consulted for an empty message.
    called = {'v': False}

    async def _boom(*a, **k):
        called['v'] = True
        return '{"route": "autopilot", "confidence": 0.95}'

    monkeypatch.setattr(ralph_routes, 'classify_task_route', _boom)
    client = _make_client(monkeypatch)
    resp = client.post(
        '/api/v1/ralph/classify',
        json={'message': '   ', 'conversation_id': 'c-1'},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'empty_message'
    assert called['v'] is False


# --------------------------------------------------------------------------
# model unavailable → deterministic agent fallback
# --------------------------------------------------------------------------


def test_classify_model_unavailable_falls_back_to_agent(monkeypatch):
    _set_classifier(monkeypatch, None)
    client = _make_client(monkeypatch)
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 200
    body = resp.json()
    assert body['route'] == 'agent'
    assert body['confidence'] == 0.0
    assert body['source'] == 'fallback'


# --------------------------------------------------------------------------
# well-formed model JSON → passthrough
# --------------------------------------------------------------------------


def test_classify_well_formed_json_passes_through(monkeypatch):
    _set_classifier(
        monkeypatch,
        '{"route": "autopilot", "confidence": 0.92, "reason": "big overnight job"}',
    )
    client = _make_client(monkeypatch)
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 200
    body = resp.json()
    assert body['route'] == 'autopilot'
    assert body['confidence'] == 0.92
    assert body['reason'] == 'big overnight job'
    assert body['source'] == 'llm'


def test_classify_fenced_json_with_clamp_passes_through(monkeypatch):
    # A ```json code fence + an out-of-range confidence still parses: the fence
    # is stripped and confidence clamps into [0, 1] (PRD §4.2).
    _set_classifier(
        monkeypatch,
        '```json\n{"route": "agent", "confidence": 1.7}\n```',
    )
    client = _make_client(monkeypatch)
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 200
    body = resp.json()
    assert body['route'] == 'agent'
    assert body['confidence'] == 1.0
    assert body['source'] == 'llm'


# --------------------------------------------------------------------------
# malformed model JSON → deterministic agent fallback
# --------------------------------------------------------------------------


def test_classify_malformed_json_falls_back_to_agent(monkeypatch):
    _set_classifier(monkeypatch, 'not json at all, the model rambled')
    client = _make_client(monkeypatch)
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 200
    body = resp.json()
    assert body['route'] == 'agent'
    assert body['confidence'] == 0.0
    assert body['source'] == 'fallback'


# --------------------------------------------------------------------------
# auth — the route is gated on `ralph:start`
# --------------------------------------------------------------------------


def test_classify_unauthenticated_is_401(monkeypatch):
    _set_classifier(monkeypatch, None)
    client = _make_client(monkeypatch, user_id=None)
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 401


def test_classify_non_allowlisted_user_is_403(monkeypatch):
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    _set_classifier(monkeypatch, None)
    client = _make_client(monkeypatch, user_id='mallory')
    resp = client.post('/api/v1/ralph/classify', json=_BODY)
    assert resp.status_code == 403
    assert 'ralph:start' in resp.json()['detail']
