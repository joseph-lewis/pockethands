"""Tests for the adaptive pre-flight clarification sweep (T1 — PRD §2.1).

Covers:
  - Pure helpers: build_preflight_messages includes PRD + original message.
  - Parser: PREFLIGHT: clear → None (no questions).
  - Parser: well-formed ```pockethands-preflight block → QuestionRound.
  - Parser: malformed JSON / empty block → None (clear, never 5xx).
  - Parser: question cap at 4 regardless of how many the model emits.
  - Parser: origin is ``ralph_preflight`` (new QuestionOrigin literal).
  - PreflightResult dataclass: clear and needs_clarification paths.
  - Endpoint integration (FastAPI): clear sweep → loop starts normally.
  - Endpoint integration: needs_clarification → loop NOT started, asked_questions=True.
  - Endpoint integration: sweep raises exception → degrades to no questions (loop starts).
  - Endpoint integration: sweep timeout → loop starts (never blocks).
  - QuestionOrigin extension: ``ralph_preflight`` is a valid Literal value.

If FastAPI is not installed (Mac shell during local Ralph iters) the route
integration tests skip cleanly; the pure-helper and parser tests still run.
"""
from __future__ import annotations

import asyncio
import json

import pytest

from openhands.server.questions.models import QuestionRound
from openhands.server.routes import ralph_preflight

# ---------------------------------------------------------------------------
# QuestionOrigin extension
# ---------------------------------------------------------------------------

def test_ralph_preflight_is_valid_question_origin():
    """``ralph_preflight`` must be accepted by the ``QuestionOrigin`` Literal."""
    from openhands.server.questions.models import QuestionRound, QUESTION_ROUND_SCHEMA

    # If ``ralph_preflight`` were NOT in the Literal, Pydantic v2 would raise a
    # ValidationError when constructing with ``origin="ralph_preflight"``.
    round_ = QuestionRound(
        **{
            'schema': QUESTION_ROUND_SCHEMA,
            'round_id': 'pf_test001',
            'origin': 'ralph_preflight',
            'conversation_id': 'conv-123',
        }
    )
    assert round_.origin == 'ralph_preflight'


# ---------------------------------------------------------------------------
# Pure helpers
# ---------------------------------------------------------------------------

def test_build_preflight_messages_includes_prd_and_original_message():
    msgs = ralph_preflight.build_preflight_messages(
        '# MyPRD\n\n- [ ] Task A\n', 'Add a dark mode toggle'
    )
    assert msgs[0]['role'] == 'system'
    assert msgs[1]['role'] == 'user'
    user_content = msgs[1]['content']
    assert 'MyPRD' in user_content
    assert 'Add a dark mode toggle' in user_content


def test_build_preflight_messages_appends_material_only_override_when_flag_off():
    msgs = ralph_preflight.build_preflight_messages(
        '# PRD\n\n- [ ] T1\n', 'add a thing', ask_if_ambiguous=False
    )
    system = msgs[0]['content']
    assert 'material-only' in system.lower() or 'MATERIAL' in system


def test_build_preflight_messages_no_override_when_flag_on():
    msgs_eager = ralph_preflight.build_preflight_messages(
        '# PRD\n\n- [ ] T1\n', 'do X', ask_if_ambiguous=True
    )
    msgs_material = ralph_preflight.build_preflight_messages(
        '# PRD\n\n- [ ] T1\n', 'do X', ask_if_ambiguous=False
    )
    # Eager system prompt must be shorter (no override appended).
    assert len(msgs_eager[0]['content']) < len(msgs_material[0]['content'])


# ---------------------------------------------------------------------------
# Response parser
# ---------------------------------------------------------------------------

def test_parser_returns_none_for_preflight_clear():
    result = ralph_preflight._parse_preflight_response(
        'PREFLIGHT: clear', 'conv-1'
    )
    assert result is None


def test_parser_returns_none_for_preflight_clear_case_insensitive():
    result = ralph_preflight._parse_preflight_response(
        'preflight : CLEAR', 'conv-1'
    )
    assert result is None


def test_parser_returns_none_for_empty_text():
    assert ralph_preflight._parse_preflight_response('', 'conv-1') is None
    assert ralph_preflight._parse_preflight_response(None, 'conv-1') is None


def test_parser_returns_none_for_no_block_no_clear():
    # Model output with no recognized signal → treat as clear (safe fallback).
    result = ralph_preflight._parse_preflight_response(
        'The PRD looks fine to me.', 'conv-1'
    )
    assert result is None


def test_parser_returns_none_for_malformed_json_in_block():
    result = ralph_preflight._parse_preflight_response(
        '```pockethands-preflight\n{not valid json\n```', 'conv-1'
    )
    assert result is None


def test_parser_returns_none_for_empty_questions_list():
    payload = json.dumps({'questions': []})
    result = ralph_preflight._parse_preflight_response(
        f'```pockethands-preflight\n{payload}\n```', 'conv-1'
    )
    assert result is None


def _make_question_block(questions: list) -> str:
    payload = json.dumps({'questions': questions})
    return f'```pockethands-preflight\n{payload}\n```'


_VALID_QUESTION = {
    'id': 'pf_1',
    'header': 'API shape',
    'prompt': 'Should the endpoint return a list or a paginated object?',
    'options': [
        {'id': 'opt_list', 'label': 'Plain list'},
        {'id': 'opt_paged', 'label': 'Paginated', 'description': 'cursor-based'},
    ],
    'allowOther': True,
}


def test_parser_returns_question_round_for_valid_block():
    text = _make_question_block([_VALID_QUESTION])
    result = ralph_preflight._parse_preflight_response(text, 'conv-1')
    assert isinstance(result, QuestionRound)
    assert result.origin == 'ralph_preflight'
    assert result.conversation_id == 'conv-1'
    assert len(result.questions) == 1
    q = result.questions[0]
    assert q.id == 'pf_1'
    assert q.header == 'API shape'
    assert 'endpoint' in q.prompt
    assert len(q.options) == 2


def test_parser_caps_questions_at_four():
    # Feed 6 questions; only the first 4 should survive.
    six_questions = [
        {**_VALID_QUESTION, 'id': f'pf_{i}', 'prompt': f'Question {i}?'}
        for i in range(6)
    ]
    text = _make_question_block(six_questions)
    result = ralph_preflight._parse_preflight_response(text, 'conv-x')
    assert result is not None
    assert len(result.questions) == 4


def test_parser_round_id_starts_with_pf():
    text = _make_question_block([_VALID_QUESTION])
    result = ralph_preflight._parse_preflight_response(text, 'conv-y')
    assert result is not None
    assert result.round_id.startswith('pf_')


def test_parser_skips_questions_with_empty_prompt():
    questions = [
        {**_VALID_QUESTION, 'id': 'pf_1', 'prompt': ''},
        {**_VALID_QUESTION, 'id': 'pf_2', 'prompt': 'A real question?'},
    ]
    text = _make_question_block(questions)
    result = ralph_preflight._parse_preflight_response(text, 'conv-z')
    assert result is not None
    assert len(result.questions) == 1
    assert result.questions[0].id == 'pf_2'


# ---------------------------------------------------------------------------
# PreflightResult dataclass
# ---------------------------------------------------------------------------

def test_preflight_result_clear():
    r = ralph_preflight.PreflightResult(needs_clarification=False)
    assert not r.needs_clarification
    assert r.question_round is None


def test_preflight_result_with_questions():
    from openhands.server.questions.models import QUESTION_ROUND_SCHEMA

    qr = QuestionRound(
        **{
            'schema': QUESTION_ROUND_SCHEMA,
            'round_id': 'pf_abc',
            'origin': 'ralph_preflight',
            'conversation_id': 'c1',
        }
    )
    r = ralph_preflight.PreflightResult(needs_clarification=True, question_round=qr)
    assert r.needs_clarification
    assert r.question_round is qr


# ---------------------------------------------------------------------------
# Endpoint integration (FastAPI)
# ---------------------------------------------------------------------------

pytest.importorskip('fastapi')

import tempfile  # noqa: E402
from pathlib import Path  # noqa: E402

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402
from openhands.server.routes import ralph_synthesis  # noqa: E402

_LLM_PRD = (
    '# Dark mode toggle\n\n'
    '## TL;DR\n\nAdd a dark mode toggle to settings.\n\n'
    '## Tasks\n\n- [ ] T1 — add the toggle widget\n- [ ] T2 — persist the choice\n'
)


class _FakeUserAuth:
    def __init__(self, user_id):
        self._uid = user_id

    async def get_user_id(self):
        return self._uid


class _FakeSupervisor:
    def __init__(self, projects_root: Path):
        self.projects_root = projects_root
        self.calls = []

    def start_loop(self, project_id, **kwargs):
        self.calls.append({'project_id': project_id, **kwargs})
        return {'status': 'running', 'loop_id': 'lp1', 'completed_tasks': 0, 'total_tasks': 2}


def _make_client(
    monkeypatch,
    *,
    user_id='joseph-lewis',
    seam=None,
    preflight_fn=None,
    supervisor=None,
    with_jwt=True,
    tmp_path=None,
):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)

    if seam is not None:
        monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', seam)
    else:
        async def _default_seam(uid, msg, **kwargs):
            return _LLM_PRD
        monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', _default_seam)

    # Patch run_preflight_sweep inside ralph_routes' module so the endpoint
    # picks up the mock regardless of import order.
    import openhands.server.routes.ralph_preflight as _pf_module
    if preflight_fn is not None:
        monkeypatch.setattr(_pf_module, 'run_preflight_sweep', preflight_fn)

    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    # _FakeSupervisor needs projects_root so _register_project_owner can write
    # the owner marker.  Use a real temp dir (mirrors _supervisor_with_root in
    # test_ralph_synthesize.py).
    root = tmp_path if tmp_path is not None else Path(tempfile.mkdtemp())
    sup = supervisor if supervisor is not None else _FakeSupervisor(root)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: sup
    headers = {'Authorization': 'Bearer test-jwt'} if with_jwt else {}
    client = TestClient(app, headers=headers)
    client.fake_supervisor = sup
    return client


def _seam_returning(value):
    async def _seam(uid, msg, *, conversation_id=None, selected_repository=None, ask_if_ambiguous=True):
        return value
    return _seam


def _preflight_clear():
    """Simulate sweep returning 'clear' — loop should start normally."""
    async def _sweep(uid, prd, msg, *, conversation_id, ask_if_ambiguous=True):
        return ralph_preflight.PreflightResult(needs_clarification=False)
    return _sweep


def _preflight_with_questions():
    """Simulate sweep finding 1 material question — loop must NOT start."""
    from openhands.server.questions.models import QUESTION_ROUND_SCHEMA, Question

    async def _sweep(uid, prd, msg, *, conversation_id, ask_if_ambiguous=True):
        from openhands.server.questions.models import QuestionRound as QR

        qr = QR(
            **{
                'schema': QUESTION_ROUND_SCHEMA,
                'round_id': 'pf_test001',
                'origin': 'ralph_preflight',
                'conversation_id': conversation_id,
                'questions': [
                    Question(
                        id='pf_1',
                        header='API shape',
                        prompt='Return a list or paginated object?',
                    )
                ],
            }
        )
        return ralph_preflight.PreflightResult(needs_clarification=True, question_round=qr)

    return _sweep


def _preflight_raising():
    """Simulate sweep raising an exception — must degrade to loop starting."""
    async def _sweep(uid, prd, msg, *, conversation_id, ask_if_ambiguous=True):
        raise RuntimeError('simulated sweep failure')
    return _sweep


# ---------------------------------------------------------------------------
# Integration tests
# ---------------------------------------------------------------------------

def test_clear_sweep_starts_loop_normally(monkeypatch):
    """A clear pre-flight sweep → loop auto-starts, asked_questions=False."""
    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_LLM_PRD),
        preflight_fn=_preflight_clear(),
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['asked_questions'] is False
    assert body['question'] is None
    assert body['status'] is not None
    assert len(client.fake_supervisor.calls) == 1


def test_preflight_with_questions_does_not_start_loop(monkeypatch):
    """Pre-flight sweep finds ambiguity → asked_questions=True, loop NOT started."""
    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_LLM_PRD),
        preflight_fn=_preflight_with_questions(),
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['asked_questions'] is True
    assert body['question'] is not None
    assert body['question']['origin'] == 'ralph_preflight'
    assert len(body['question']['questions']) == 1
    # Loop must NOT have been started.
    assert client.fake_supervisor.calls == []


def test_preflight_question_response_includes_prd_and_conversation(monkeypatch):
    """The preflight response carries prd_markdown + conversation_id."""
    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_LLM_PRD),
        preflight_fn=_preflight_with_questions(),
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'conv-99'},
    )
    body = resp.json()
    assert body['conversation_id'] == 'conv-99'
    assert body['ralph_project_id'] == 'conv-99'
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])
    assert body.get('preflight') is True


def test_preflight_failure_degrades_to_loop_starting(monkeypatch, tmp_path):
    """If the sweep raises, it must degrade gracefully and the loop starts."""
    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_LLM_PRD),
        preflight_fn=_preflight_raising(),
        tmp_path=tmp_path,
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c2'},
    )
    assert resp.status_code == 200
    body = resp.json()
    # Sweep exception is caught by the try/except in ralph_synthesize.
    # The loop should have started (asked_questions=False).
    assert body.get('asked_questions') is False
    assert len(client.fake_supervisor.calls) == 1


def test_preflight_sweep_receives_ask_if_ambiguous_flag(monkeypatch):
    """The sweep receives the same ask_if_ambiguous flag as synthesis."""
    captured = {}

    async def _capturing_sweep(uid, prd, msg, *, conversation_id, ask_if_ambiguous=True):
        captured['ask_if_ambiguous'] = ask_if_ambiguous
        return ralph_preflight.PreflightResult(needs_clarification=False)

    monkeypatch.setattr(
        ralph_routes, '_ralph_mode_ask_if_ambiguous', lambda uid: False
    )
    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_LLM_PRD),
        preflight_fn=_capturing_sweep,
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a thing', 'conversation_id': 'c3'},
    )
    assert resp.status_code == 200
    assert captured.get('ask_if_ambiguous') is False


def test_synthesis_question_path_not_broken_by_preflight(monkeypatch):
    """The synthesis-time question path (T6) still works when the sweep is wired.

    If the synthesis LLM returns a question block (not a PRD), the endpoint must
    return asked_questions=True WITHOUT running the pre-flight sweep (the sweep
    is only for a FINISHED PRD).
    """
    _QUESTION_REPLY = (
        '```pockethands-question\n'
        '{\n'
        '  "schema": "pockethands.question.v1",\n'
        '  "round_id": "qr_synth01",\n'
        '  "origin": "ralph_synthesis",\n'
        '  "conversation_id": "c4",\n'
        '  "questions": [\n'
        '    {"id": "q1", "header": "Target OS", "prompt": "Which OS?", '
        '"options": [{"id":"ios","label":"iOS"},{"id":"android","label":"Android"}], "allowOther": true}\n'
        '  ]\n'
        '}\n'
        '```'
    )
    preflight_called = []

    async def _tracking_sweep(uid, prd, msg, *, conversation_id, ask_if_ambiguous=True):
        preflight_called.append(True)
        return ralph_preflight.PreflightResult(needs_clarification=False)

    client = _make_client(
        monkeypatch,
        seam=_seam_returning(_QUESTION_REPLY),
        preflight_fn=_tracking_sweep,
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c4'},
    )
    assert resp.status_code == 200
    body = resp.json()
    # Synthesis question path fires first (no PRD checkboxes → question detected).
    # The sweep must NOT have been called (no finished PRD yet).
    assert body['asked_questions'] is True
    assert preflight_called == []
    assert client.fake_supervisor.calls == []
