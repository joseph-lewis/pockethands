"""Tests for `POST /api/v1/ralph/synthesize` + the synthesis seam (Phase 3).

`server/routes/ralph.py::ralph_synthesize` drafts a checkbox PRD from a plain
message. The actual model call lives behind `ralph_synthesis.synthesize_prd_markdown`
(a guarded seam that returns `None` without upstream OpenHands); the endpoint
falls back to a deterministic checkbox PRD so the result ALWAYS passes
`_require_checkboxes()`.

Covered:
  - fallback path (seam → None) → 200, source=fallback, PRD has `- [ ]`.
  - llm path (seam → checkbox PRD) → 200, source=llm, PRD echoed verbatim.
  - llm returns NO-checkbox text → endpoint falls back (source=fallback).
  - empty/blank message → 422 empty_message.
  - missing JWT → 401.
  - pure seam helpers: deterministic fallback always has a checkbox + an H1.

If FastAPI is not installed (Mac shell during local Ralph iters) the route
tests skip cleanly; the seam-helper tests still run.
"""
from __future__ import annotations

import pytest

from openhands.server.routes import ralph_synthesis


# --------------------------------------------------------------------------
# Pure seam helpers (no FastAPI required)
# --------------------------------------------------------------------------


def test_fallback_prd_always_has_a_checkbox_and_h1():
    prd = ralph_synthesis.build_fallback_prd('add a dark mode toggle to settings')
    assert ralph_synthesis.has_checkboxes(prd)
    assert prd.lstrip().startswith('# ')
    assert '## TL;DR' in prd
    assert '## Tasks' in prd


def test_fallback_prd_handles_blank_message():
    prd = ralph_synthesis.build_fallback_prd('   ')
    assert ralph_synthesis.has_checkboxes(prd)
    assert 'Ralph synthesized task' in prd


def test_has_checkboxes_discriminates():
    assert ralph_synthesis.has_checkboxes('- [ ] do a thing')
    assert not ralph_synthesis.has_checkboxes('# Title\n\njust prose\n')
    assert not ralph_synthesis.has_checkboxes(None)


def test_build_synthesis_messages_includes_repo_and_request():
    msgs = ralph_synthesis.build_synthesis_messages('do X', selected_repository='org/repo')
    assert msgs[0]['role'] == 'system'
    assert msgs[1]['role'] == 'user'
    assert 'do X' in msgs[1]['content']
    assert 'org/repo' in msgs[1]['content']


# --------------------------------------------------------------------------
# Endpoint (FastAPI)
# --------------------------------------------------------------------------

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402

_LLM_PRD = (
    '# Dark mode toggle\n\n'
    '## TL;DR\n\nAdd a dark mode toggle to settings.\n\n'
    '## Tasks\n\n- [ ] T1 — add the toggle widget\n- [ ] T2 — persist the choice\n'
)
_NO_CHECKBOX_PRD = '# Useless\n\nJust prose, no tasks.\n'


class _FakeUserAuth:
    def __init__(self, user_id):
        self._uid = user_id

    async def get_user_id(self):
        return self._uid


def _make_client(monkeypatch, *, user_id='joseph-lewis', seam=None):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    if seam is not None:
        monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', seam)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    return TestClient(app)


def _seam_returning(value):
    async def _seam(user_id, message, *, conversation_id=None, selected_repository=None):
        return value

    return _seam


def test_synthesize_falls_back_when_seam_unavailable(monkeypatch):
    client = _make_client(monkeypatch, seam=_seam_returning(None))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['source'] == 'fallback'
    assert body['ralph_project_id'] is None
    assert body['asked_questions'] is False
    assert body['conversation_id'] == 'c1'
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])


def test_synthesize_uses_llm_prd_when_seam_returns_one(monkeypatch):
    client = _make_client(monkeypatch, seam=_seam_returning(_LLM_PRD))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['source'] == 'llm'
    assert body['prd_markdown'] == _LLM_PRD
    assert body['prd_title'] == 'Dark mode toggle'


def test_synthesize_falls_back_when_llm_prd_has_no_checkboxes(monkeypatch):
    client = _make_client(monkeypatch, seam=_seam_returning(_NO_CHECKBOX_PRD))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['source'] == 'fallback'
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])


def test_synthesize_rejects_empty_message(monkeypatch):
    client = _make_client(monkeypatch, seam=_seam_returning(None))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': '   ', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'empty_message'


def test_synthesize_requires_auth(monkeypatch):
    client = _make_client(monkeypatch, user_id=None, seam=_seam_returning(None))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'do a thing', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 401
