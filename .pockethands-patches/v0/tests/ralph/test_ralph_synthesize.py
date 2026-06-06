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

from pathlib import Path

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
# "An ambiguous message asks FIRST" (PRD §3.2 / §2 / §4 — tracker Gate-3 tests)
# --------------------------------------------------------------------------
#
# The `/synthesize` ENDPOINT never branches on ambiguity itself — it always
# returns `asked_questions: False`; the actual "ask 1-4 clarifying questions
# BEFORE writing the PRD" behaviour is carried by the synthesis SYSTEM PROMPT.
# When a request is genuinely ambiguous the model emits a `pockethands-question`
# round first; the Phase-2 server text-fallback parser re-emits it as a
# structured card (`pockethands.question.v1`). The model call is behind a
# guarded, non-deterministic seam, so the DETERMINISTIC, testable surface of
# "an ambiguous message asks first" is the prompt contract that instructs that
# behaviour on every synthesis turn — these tests pin it (and pin that the
# overlay asset and the in-chat microagent encode the SAME contract, since a
# drift between the two would make "asks first" model-dependent).


#: Repo root, from `<root>/.pockethands-patches/v0/tests/ralph/<this file>`.
_REPO_ROOT = Path(__file__).resolve().parents[4]
#: The model-agnostic in-chat companion to the overlay synthesis prompt asset.
_MICROAGENT_PATH = (
    _REPO_ROOT
    / 'pockethands'
    / '.openhands'
    / 'microagents'
    / 'ralph_synthesis.md'
)


def test_synthesis_system_prompt_instructs_asking_clarifying_questions_first():
    # The resolved synthesis system prompt (loaded from the overlay asset, or
    # the inline fallback) must instruct the model to ask 1-4 clarifying
    # questions BEFORE writing the PRD when the request is genuinely ambiguous.
    prompt = ralph_synthesis.SYNTHESIS_SYSTEM_PROMPT
    low = prompt.lower()
    assert 'clarifying question' in low
    # Asks FIRST / BEFORE writing — the ordering is the whole point of the rule.
    assert 'first' in low
    assert 'before' in low
    # Cap the round at 1-4 questions (PRD §2 / §4).
    assert '1-4' in prompt or '1–4' in prompt
    assert 'cap at 4' in low or '4 question' in low


def test_synthesis_system_prompt_encodes_the_question_round_contract():
    # An ambiguous request asks via a `pockethands.question.v1` round tagged
    # `origin: ralph_synthesis`, emitted as a triple-backtick
    # ```pockethands-question fenced block (the text-fallback path the server
    # parser scans). The prompt must name all three so a non-tool-calling model
    # still produces a round the server can re-emit identically.
    prompt = ralph_synthesis.SYNTHESIS_SYSTEM_PROMPT
    assert '```pockethands-question' in prompt
    assert 'pockethands.question.v1' in prompt
    assert 'ralph_synthesis' in prompt
    # Always offer a free-text escape hatch (PRD §2 "always allow Other").
    assert 'other' in prompt.lower()


def test_synthesis_system_prompt_defaults_to_eager_asking_and_names_the_flag():
    # T6b / §5.2: the resolved synthesis prompt asks EAGERLY by default (ask
    # whenever genuinely unsure) and names the host flag that dials the threshold
    # back to material-only without a code change.
    prompt = ralph_synthesis.SYNTHESIS_SYSTEM_PROMPT
    low = prompt.lower()
    assert 'ralph_mode_ask_if_ambiguous' in prompt
    assert 'genuinely unsure' in low
    assert 'material-only' in low
    # The threshold was LOWERED: the old "ask SPARINGLY"-as-default framing is
    # gone (it now lives only in the flag-off material-only override).
    assert 'ask sparingly' not in low


def test_build_synthesis_messages_carry_the_ask_first_contract():
    # Every synthesis turn's SYSTEM message IS the resolved prompt, so the
    # ask-first contract reaches the model for any (even ambiguous) request.
    msgs = ralph_synthesis.build_synthesis_messages('add auth somehow')
    assert msgs[0]['role'] == 'system'
    assert msgs[0]['content'] == ralph_synthesis.SYNTHESIS_SYSTEM_PROMPT
    assert 'clarifying question' in msgs[0]['content'].lower()


# --------------------------------------------------------------------------
# T6b (§5.2): eager-ask default, dial-back to material-only via the host flag
# --------------------------------------------------------------------------
#
# The synthesis turn asks EAGERLY by default (ask 1-4 clarifying questions
# whenever genuinely unsure). `build_synthesis_messages(ask_if_ambiguous=False)`
# appends a material-only override so an operator can dial the threshold back
# WITHOUT a code/asset change. The actual model call is a non-deterministic
# seam, so the deterministic surface is the resolved system message that carries
# whichever threshold applies.


def test_build_synthesis_messages_eager_by_default_carries_no_override():
    # Default (eager): the system message IS the prompt asset verbatim — no
    # material-only override appended, eager wording present.
    msgs = ralph_synthesis.build_synthesis_messages('add settings')
    system = msgs[0]['content']
    assert system == ralph_synthesis.SYNTHESIS_SYSTEM_PROMPT
    low = system.lower()
    assert 'genuinely unsure' in low
    assert 'ask-threshold override' not in low


def test_build_synthesis_messages_appends_material_only_override_when_flag_off():
    # Flag off (material-only): the eager base is kept AND a material-only
    # override is appended so the model asks only on material ambiguity.
    eager = ralph_synthesis.build_synthesis_messages('add settings')[0]['content']
    material = ralph_synthesis.build_synthesis_messages(
        'add settings', ask_if_ambiguous=False
    )[0]['content']
    assert material.startswith(eager)
    assert len(material) > len(eager)
    low = material.lower()
    assert 'ask-threshold override' in low
    assert 'material-only' in low
    assert 'materially changes what gets built' in low
    assert 'ralph_mode_ask_if_ambiguous = false' in low


def test_microagent_and_overlay_prompt_encode_the_same_ask_first_contract():
    # The in-chat microagent (model-agnostic) and the overlay system prompt are
    # two copies of the SAME rules (each file's header says "keep both in
    # sync"). If they diverged, "asks first" would depend on which surface a
    # model reads — so assert the microagent carries the identical contract.
    # Skipped where the Flutter-app tree isn't checked out (e.g. a server-only
    # container); on the host loop the repo is whole and this runs.
    if not _MICROAGENT_PATH.is_file():
        pytest.skip(f'microagent not present at {_MICROAGENT_PATH}')
    text = _MICROAGENT_PATH.read_text(encoding='utf-8')
    low = text.lower()
    assert 'clarifying question' in low
    assert '1-4' in text or '1–4' in text
    assert 'before' in low and 'first' in low
    assert 'cap at 4' in low or '4 question' in low
    assert '```pockethands-question' in text
    assert 'pockethands.question.v1' in text
    assert 'ralph_synthesis' in text
    assert 'ralph_mode_ask_if_ambiguous' in text
    # T6b / §5.2: both surfaces encode the SAME eager-ask default + the
    # material-only dial-back, not the old "never ask" framing.
    assert 'genuinely unsure' in low
    assert 'material-only' in low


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


class _FakeSupervisor:
    """Captures the auto-start `start_loop` call so tests can assert the loop
    was spawned with the right project / runner kind / JWT, without touching the
    real supervisor's filesystem + bash plumbing."""

    def __init__(self, status=None):
        self.status = status or {
            'status': 'running',
            'loop_id': 'loop-syn',
            'completed_tasks': 0,
            'total_tasks': 2,
        }
        self.calls = []

    def start_loop(self, project_id, **kwargs):
        self.calls.append({'project_id': project_id, **kwargs})
        return self.status


def _make_client(
    monkeypatch,
    *,
    user_id='joseph-lewis',
    seam=None,
    supervisor=None,
    with_jwt=True,
):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    if seam is not None:
        monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', seam)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    sup = supervisor if supervisor is not None else _FakeSupervisor()
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: sup
    headers = {'Authorization': 'Bearer test-jwt'} if with_jwt else {}
    client = TestClient(app, headers=headers)
    client.fake_supervisor = sup  # exposed for assertions
    return client


def _seam_returning(value):
    async def _seam(
        user_id,
        message,
        *,
        conversation_id=None,
        selected_repository=None,
        ask_if_ambiguous=True,
    ):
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
    # Auto-start (PRD §3.2 step 4): the loop's project IS the conversation.
    assert body['ralph_project_id'] == 'c1'
    assert body['asked_questions'] is False
    assert body['conversation_id'] == 'c1'
    assert body['status']['status'] == 'running'
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])
    # The synthesized PRD was the one handed to start_loop on the conversation,
    # with the default runner kind + the inbound JWT threaded through.
    assert len(client.fake_supervisor.calls) == 1
    call = client.fake_supervisor.calls[0]
    assert call['project_id'] == 'c1'
    assert call['runner_kind'] == 'openhands-conversation'
    assert call['oh_jwt'] == 'test-jwt'
    assert call['prd_markdown'] == body['prd_markdown']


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
    # The LLM PRD (verbatim) is what auto-starts the loop.
    assert client.fake_supervisor.calls[0]['prd_markdown'] == _LLM_PRD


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


def test_synthesize_uses_per_user_runner_kind_setting(monkeypatch):
    # The auto-start runner kind comes from `ralph_mode_default_runner_kind`
    # (PRD §0.1). A `python` kind needs no JWT, so this also exercises the
    # non-openhands-conversation branch of `_spawn_loop`.
    monkeypatch.setattr(
        ralph_routes, '_ralph_mode_default_runner_kind', lambda uid: 'python'
    )
    client = _make_client(monkeypatch, seam=_seam_returning(_LLM_PRD), with_jwt=False)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['runner_kind'] == 'python'
    assert client.fake_supervisor.calls[0]['runner_kind'] == 'python'


def test_synthesize_missing_jwt_is_401(monkeypatch):
    # The default `openhands-conversation` runner needs the inbound JWT; without
    # it the auto-start cannot authenticate, so the endpoint 401s.
    client = _make_client(monkeypatch, seam=_seam_returning(_LLM_PRD), with_jwt=False)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 401
    assert client.fake_supervisor.calls == []  # never started


def test_synthesize_rejects_empty_message(monkeypatch):
    client = _make_client(monkeypatch, seam=_seam_returning(None))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': '   ', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'empty_message'
    assert client.fake_supervisor.calls == []  # short-circuits before start


def test_synthesize_requires_auth(monkeypatch):
    client = _make_client(monkeypatch, user_id=None, seam=_seam_returning(None))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'do a thing', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 401


def test_two_conversations_synthesize_into_two_isolated_loops(monkeypatch):
    # Concurrency (PRD §3.1 — projectId == conversation id): synthesizing from
    # two DIFFERENT conversations auto-starts two SEPARATE loops, each keyed to
    # its own conversation, with no cross-talk. The supervisor-level isolation
    # is covered in test_ralph_supervisor; here we assert the synthesize SEAM
    # threads each conversation through to its own `start_loop` so two chats
    # never collapse onto one project.
    client = _make_client(monkeypatch, seam=_seam_returning(_LLM_PRD))

    r1 = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'first feature', 'conversation_id': 'conv-A'},
    )
    r2 = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'second feature', 'conversation_id': 'conv-B'},
    )
    assert r1.status_code == 200 and r2.status_code == 200
    assert r1.json()['ralph_project_id'] == 'conv-A'
    assert r2.json()['ralph_project_id'] == 'conv-B'

    # Two distinct loops were spawned — one per conversation, keyed by the
    # conversation id (the Ralph project id). No id reuse, no collapse onto one.
    calls = client.fake_supervisor.calls
    assert len(calls) == 2
    started = [c['project_id'] for c in calls]
    assert started == ['conv-A', 'conv-B']
    assert len(set(started)) == 2


# --------------------------------------------------------------------------
# T6 (§5.2): synthesis-time clarifying questions surface as asked_questions:True
# --------------------------------------------------------------------------
#
# When a request is genuinely ambiguous the synthesis prompt instructs the model
# to emit ONLY a fenced ``pockethands-question`` block (no PRD). T6 makes the
# ENDPOINT detect that block and return ``asked_questions:True`` + a structured
# ``question`` payload WITHOUT starting a loop — instead of silently falling back
# to a deterministic PRD. The contract stays conservative (PRD §7): a malformed /
# absent block synthesizes-and-starts as before (never 5xx, always runnable).

#: A model reply that asks a clarifying question instead of drafting a PRD.
_QUESTION_REPLY = (
    '```pockethands-question\n'
    '{\n'
    '  "schema": "pockethands.question.v1",\n'
    '  "origin": "ralph_synthesis",\n'
    '  "questions": [\n'
    '    {\n'
    '      "header": "Storage",\n'
    '      "prompt": "Where should preferences persist?",\n'
    '      "multiSelect": false,\n'
    '      "options": [\n'
    '        {"label": "On device", "description": "local only"},\n'
    '        {"label": "Synced", "description": "server-backed"}\n'
    '      ]\n'
    '    }\n'
    '  ]\n'
    '}\n'
    '```\n'
)

#: A reply with a `pockethands-question` fence but malformed JSON body.
_MALFORMED_QUESTION_REPLY = (
    '```pockethands-question\n'
    '{ this is not valid json }\n'
    '```\n'
)


def _supervisor_with_root(tmp_path):
    # The owner-marker registration in `_spawn_loop` writes under
    # `supervisor.projects_root`; give the fake a real dir so a loop-starting
    # synthesize completes cleanly.
    sup = _FakeSupervisor()
    sup.projects_root = tmp_path
    return sup


def test_synthesize_surfaces_clarifying_question_when_model_asks(monkeypatch):
    # vague → the model emits a `pockethands-question` block instead of a PRD.
    # The endpoint surfaces it as asked_questions:True + a question payload and
    # does NOT start a loop (the PRD is deferred until the user answers).
    client = _make_client(monkeypatch, seam=_seam_returning(_QUESTION_REPLY))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add settings', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['asked_questions'] is True
    assert body['source'] == 'question'
    assert body['prd_markdown'] is None
    assert body['status'] is None
    assert body['runner_kind'] is None
    # No loop was spawned — the user answers first.
    assert client.fake_supervisor.calls == []
    # The question payload is the SAME structured round every surface uses.
    q = body['question']
    assert q['schema'] == 'pockethands.question.v1'
    assert q['origin'] == 'ralph_synthesis'
    assert q['conversation_id'] == 'c1'
    assert len(q['questions']) == 1
    only = q['questions'][0]
    assert only['header'] == 'Storage'
    # Ids are server-assigned; a free-text "Other" row is always offered.
    assert only['id'] == 'q1'
    assert only['allowOther'] is True
    assert [o['label'] for o in only['options']] == ['On device', 'Synced']


def test_synthesize_builds_prd_and_starts_loop_when_model_does_not_ask(
    monkeypatch, tmp_path
):
    # clear → a checkbox PRD comes back, asked_questions stays False, the loop
    # auto-starts, and no question payload is attached (the uniform contract).
    sup = _supervisor_with_root(tmp_path)
    client = _make_client(monkeypatch, seam=_seam_returning(_LLM_PRD), supervisor=sup)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['asked_questions'] is False
    assert body['source'] == 'llm'
    assert body['question'] is None
    assert body['prd_markdown'] == _LLM_PRD
    assert len(client.fake_supervisor.calls) == 1


def test_synthesize_malformed_question_block_falls_back_to_prd(monkeypatch, tmp_path):
    # A present-but-malformed `pockethands-question` block must NOT 5xx and must
    # NOT strand the user: the endpoint degrades to the deterministic checkbox
    # PRD and auto-starts (synthesize-and-start as today) — the §7 never-5xx +
    # always-runnable-fallback contract.
    sup = _supervisor_with_root(tmp_path)
    client = _make_client(
        monkeypatch, seam=_seam_returning(_MALFORMED_QUESTION_REPLY), supervisor=sup
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a thing', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['asked_questions'] is False
    assert body['source'] == 'fallback'
    assert body['question'] is None
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])
    assert len(client.fake_supervisor.calls) == 1


def test_detect_synthesis_question_helper_discriminates():
    # Valid block → a round; plain PRD prose → None; malformed block → None
    # (the conservative degrade, NOT a raise).
    round_ = ralph_routes._detect_synthesis_question(_QUESTION_REPLY, 'c1')
    assert round_ is not None
    assert round_.origin == 'ralph_synthesis'
    assert round_.conversation_id == 'c1'
    assert ralph_routes._detect_synthesis_question(_LLM_PRD, 'c1') is None
    assert ralph_routes._detect_synthesis_question(None, 'c1') is None
    assert ralph_routes._detect_synthesis_question(
        _MALFORMED_QUESTION_REPLY, 'c1'
    ) is None


def test_ralph_mode_default_runner_kind_reads_per_user_setting(monkeypatch, tmp_path):
    # Reader unit test (PRD §0.1): a valid recognized value wins; anything else
    # (unknown kind / missing key / invalid user_id) falls back to the default.
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(tmp_path))
    import json as _json

    def _write_settings(uid, agent_settings):
        d = tmp_path / uid
        d.mkdir(parents=True, exist_ok=True)
        (d / 'settings.json').write_text(
            _json.dumps({'agent_settings': agent_settings}), encoding='utf-8'
        )

    _write_settings('github:1', {'ralph_mode_default_runner_kind': 'python'})
    assert ralph_routes._ralph_mode_default_runner_kind('github:1') == 'python'

    _write_settings('github:2', {'ralph_mode_default_runner_kind': 'bogus-kind'})
    assert (
        ralph_routes._ralph_mode_default_runner_kind('github:2')
        == 'openhands-conversation'
    )

    # No settings file at all → default.
    assert (
        ralph_routes._ralph_mode_default_runner_kind('github:999')
        == 'openhands-conversation'
    )

    # Path-traversal-unsafe / malformed user_id → default (never raises).
    assert (
        ralph_routes._ralph_mode_default_runner_kind('joseph-lewis')
        == 'openhands-conversation'
    )


def test_ralph_mode_ask_if_ambiguous_reads_per_user_setting(monkeypatch, tmp_path):
    # Reader unit test (T6b / §5.2): a boolean value wins; anything else
    # (non-bool / missing key / missing file / unsafe user_id) falls back to the
    # EAGER default (True) so a corrupt setting never silently disables asking.
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(tmp_path))
    import json as _json

    def _write_settings(uid, agent_settings):
        d = tmp_path / uid
        d.mkdir(parents=True, exist_ok=True)
        (d / 'settings.json').write_text(
            _json.dumps({'agent_settings': agent_settings}), encoding='utf-8'
        )

    # Explicit False dials it back to material-only.
    _write_settings('github:1', {'ralph_mode_ask_if_ambiguous': False})
    assert ralph_routes._ralph_mode_ask_if_ambiguous('github:1') is False

    # Explicit True is the eager setting.
    _write_settings('github:2', {'ralph_mode_ask_if_ambiguous': True})
    assert ralph_routes._ralph_mode_ask_if_ambiguous('github:2') is True

    # Non-boolean (e.g. a string) → eager default.
    _write_settings('github:3', {'ralph_mode_ask_if_ambiguous': 'nope'})
    assert ralph_routes._ralph_mode_ask_if_ambiguous('github:3') is True

    # Key absent → eager default.
    _write_settings('github:4', {'something_else': 1})
    assert ralph_routes._ralph_mode_ask_if_ambiguous('github:4') is True

    # No settings file at all → eager default.
    assert ralph_routes._ralph_mode_ask_if_ambiguous('github:999') is True

    # Path-traversal-unsafe / malformed user_id → eager default (never raises).
    assert ralph_routes._ralph_mode_ask_if_ambiguous('joseph-lewis') is True


def test_synthesize_threads_ask_if_ambiguous_flag_into_the_seam(monkeypatch, tmp_path):
    # The endpoint resolves the per-user threshold and threads it into the SAME
    # synthesis seam (so eager + material-only share one path). Assert the bool
    # the reader returns reaches `synthesize_prd_markdown`.
    captured = {}

    async def _seam(
        user_id,
        message,
        *,
        conversation_id=None,
        selected_repository=None,
        ask_if_ambiguous=True,
    ):
        captured['ask_if_ambiguous'] = ask_if_ambiguous
        return _LLM_PRD

    monkeypatch.setattr(
        ralph_routes, '_ralph_mode_ask_if_ambiguous', lambda uid: False
    )
    sup = _supervisor_with_root(tmp_path)
    client = _make_client(monkeypatch, seam=_seam, supervisor=sup)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a thing', 'conversation_id': 'c1'},
    )
    assert resp.status_code == 200
    assert captured['ask_if_ambiguous'] is False

    # Default (eager) is threaded through when the reader returns True.
    monkeypatch.setattr(
        ralph_routes, '_ralph_mode_ask_if_ambiguous', lambda uid: True
    )
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a thing', 'conversation_id': 'c2'},
    )
    assert resp.status_code == 200
    assert captured['ask_if_ambiguous'] is True
