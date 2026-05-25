"""Tests for `openhands.runtime.tools.ralph` — the eleven MCP tool wrappers
(T-RP-J7, PRD §8.2).

Two layers:

* **Unit** — a recording fake `RalphHttpClient` asserts every tool issues the
  right `(method, path)`, auto-injects `project_id`, and never exposes
  `project_id` as a user argument. No FastAPI / server needed.
* **Integration** — the tool client is wired to a real FastAPI app mounting
  `openhands.server.routes.ralph` (T-RP-J6) via `TestClient`, proving each
  tool actually invokes the corresponding REST endpoint with a body/params
  shape the route accepts (a mismatch would surface as HTTP 422). Skipped
  cleanly when FastAPI is absent from the host Python.
"""
from __future__ import annotations

import asyncio
import base64
import inspect
import json
import os
from pathlib import Path

import pytest

from openhands.runtime.tools import ralph

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------

_EXPECTED_TOOLS = [
    'ralph_start',
    'ralph_status',
    'ralph_progress',
    'ralph_stream',
    'ralph_stop',
    'ralph_answer',
    'ralph_queue_list',
    'ralph_queue_add',
    'ralph_queue_remove',
    'ralph_queue_clear',
    'ralph_review',
]

_PRD_OK = (
    '# Auth refactor\n\nRework auth.\n\n'
    '- [ ] T1 — read middleware\n'
    '- [ ] T2 — design schema\n'
    '- [ ] T3 — ship it\n'
)


def _b64(text: str) -> str:
    return base64.b64encode(text.encode('utf-8')).decode('ascii')


def _run(coro):
    return asyncio.run(coro)


async def _collect(agen):
    return [event async for event in agen]


class RecordingClient:
    """Fake `RalphHttpClient` — records every call, returns canned bodies."""

    def __init__(self, responses=None, sse_events=None):
        self.calls: list[tuple[str, str, dict]] = []
        self._responses = responses or {}
        self._sse_events = sse_events or []

    async def get(self, path, params):
        self.calls.append(('GET', path, dict(params)))
        return dict(self._responses.get(path, {'ok': True, 'path': path}))

    async def post(self, path, body):
        self.calls.append(('POST', path, dict(body)))
        return dict(self._responses.get(path, {'ok': True, 'path': path}))

    async def get_sse(self, path, params):
        self.calls.append(('GET_SSE', path, dict(params)))
        for event in self._sse_events:
            yield event

    @property
    def last(self):
        return self.calls[-1]


@pytest.fixture
def rec():
    """Install a recording client + a deterministic project resolver."""
    client = RecordingClient(
        sse_events=[
            {'event': 'header', 'data': {'iter': 1}},
            {'event': 'lines', 'data': {'text': 'x\n'}},
            {'event': 'end', 'data': {'reason': 'duration_cap'}},
        ]
    )
    ralph.configure_http_client(client)
    ralph.configure_project_resolver(lambda: 'proj-x')
    try:
        yield client
    finally:
        ralph.configure_http_client(None)
        ralph.configure_project_resolver(ralph._default_project_resolver)


# --------------------------------------------------------------------------
# Unit — each tool invokes the corresponding REST endpoint
# --------------------------------------------------------------------------

def test_ralph_start_posts_to_start(rec):
    _run(ralph.ralph_start(_b64(_PRD_OK), branch_suffix='auth',
                           model_override='cc/claude-opus-4-7'))
    method, path, body = rec.last
    assert (method, path) == ('POST', '/start')
    assert body['project_id'] == 'proj-x'
    assert body['branch_suffix'] == 'auth'
    assert body['model_override'] == 'cc/claude-opus-4-7'
    assert body['prd_markdown'] == _b64(_PRD_OK)


def test_ralph_status_gets_status(rec):
    _run(ralph.ralph_status())
    assert rec.last == ('GET', '/status', {'project_id': 'proj-x'})


def test_ralph_progress_gets_progress(rec):
    _run(ralph.ralph_progress())
    assert rec.last == ('GET', '/progress', {'project_id': 'proj-x'})


def test_ralph_stop_posts_to_stop(rec):
    _run(ralph.ralph_stop(graceful=False))
    method, path, body = rec.last
    assert (method, path) == ('POST', '/stop')
    assert body == {'project_id': 'proj-x', 'graceful': False}


def test_ralph_answer_posts_to_answer(rec):
    _run(ralph.ralph_answer('Q-123', 'use RS256'))
    method, path, body = rec.last
    assert (method, path) == ('POST', '/answer')
    assert body == {
        'project_id': 'proj-x',
        'question_id': 'Q-123',
        'answer_markdown': 'use RS256',
    }


def test_ralph_queue_list_gets_queue(rec):
    _run(ralph.ralph_queue_list())
    assert rec.last == ('GET', '/queue', {'project_id': 'proj-x'})


def test_ralph_queue_add_posts_to_queue_add(rec):
    _run(ralph.ralph_queue_add(_b64(_PRD_OK), 'billing.md',
                               init_args=['--no-sentinel']))
    method, path, body = rec.last
    assert (method, path) == ('POST', '/queue/add')
    assert body['project_id'] == 'proj-x'
    assert body['prd_filename'] == 'billing.md'
    assert body['init_args'] == ['--no-sentinel']


def test_ralph_queue_add_defaults_init_args_to_empty_list(rec):
    _run(ralph.ralph_queue_add(_b64(_PRD_OK), 'billing.md'))
    assert rec.last[2]['init_args'] == []


def test_ralph_queue_remove_posts_to_queue_remove(rec):
    _run(ralph.ralph_queue_remove('2'))
    assert rec.last == ('POST', '/queue/remove',
                        {'project_id': 'proj-x', 'target': '2'})


def test_ralph_queue_clear_posts_to_queue_clear(rec):
    _run(ralph.ralph_queue_clear())
    assert rec.last == ('POST', '/queue/clear', {'project_id': 'proj-x'})


def test_ralph_review_without_slug_lists_archives(rec):
    _run(ralph.ralph_review())
    assert rec.last == ('GET', '/review', {'project_id': 'proj-x'})


def test_ralph_review_with_slug_targets_one_archive(rec):
    _run(ralph.ralph_review('auth-refactor'))
    assert rec.last == ('GET', '/review',
                        {'project_id': 'proj-x', 'archive': 'auth-refactor'})


def test_ralph_stream_opens_sse_and_yields_events(rec):
    events = _run(_collect(ralph.ralph_stream(duration_sec=300,
                                              interval_sec=5, lines=120)))
    assert [e['event'] for e in events] == ['header', 'lines', 'end']
    method, path, params = rec.last
    assert (method, path) == ('GET_SSE', '/stream')
    assert params == {
        'project_id': 'proj-x',
        'duration_sec': 300,
        'interval_sec': 5,
        'lines': 120,
    }


# --------------------------------------------------------------------------
# Unit — per-project invariant + project-id resolution
# --------------------------------------------------------------------------

def test_no_tool_accepts_a_project_id_argument():
    """PRD §8.2: project_id is auto-resolved, never a user-facing argument."""
    for name in _EXPECTED_TOOLS:
        params = inspect.signature(getattr(ralph, name)).parameters
        assert 'project_id' not in params, name


def test_get_current_project_id_raises_without_context():
    ralph.configure_project_resolver(lambda: None)
    try:
        with pytest.raises(ralph.RalphToolError):
            ralph.get_current_project_id()
    finally:
        ralph.configure_project_resolver(ralph._default_project_resolver)


def test_default_resolver_reads_env(monkeypatch):
    monkeypatch.setenv(ralph.PROJECT_ID_ENV, 'env-project')
    ralph.configure_project_resolver(ralph._default_project_resolver)
    try:
        assert ralph.get_current_project_id() == 'env-project'
    finally:
        ralph.configure_project_resolver(ralph._default_project_resolver)


def test_blank_env_project_id_is_treated_as_unset(monkeypatch):
    monkeypatch.setenv(ralph.PROJECT_ID_ENV, '   ')
    assert ralph._default_project_resolver() is None


def test_tool_call_raises_when_no_project_context(rec):
    ralph.configure_project_resolver(lambda: None)
    with pytest.raises(ralph.RalphToolError):
        _run(ralph.ralph_status())


# --------------------------------------------------------------------------
# Unit — tool specs + registry
# --------------------------------------------------------------------------

def test_eleven_tool_specs_with_matching_names():
    assert len(ralph.RALPH_TOOL_SPECS) == 11
    assert len(ralph.RALPH_TOOLS) == 11
    spec_names = [s['name'] for s in ralph.RALPH_TOOL_SPECS]
    assert spec_names == _EXPECTED_TOOLS
    assert set(ralph.RALPH_TOOLS) == set(_EXPECTED_TOOLS)


def test_no_spec_exposes_project_id_in_its_input_schema():
    for spec in ralph.RALPH_TOOL_SPECS:
        props = spec['inputSchema']['properties']
        assert 'project_id' not in props, spec['name']


def test_every_spec_has_a_description_and_object_schema():
    for spec in ralph.RALPH_TOOL_SPECS:
        assert spec['description'], spec['name']
        assert spec['inputSchema']['type'] == 'object'
        # Required keys must be declared properties.
        props = spec['inputSchema']['properties']
        for req in spec['inputSchema']['required']:
            assert req in props, (spec['name'], req)


def test_register_ralph_tools_into_mapping_registry():
    registry: dict = {}
    names = ralph.register_ralph_tools(registry)
    assert names == _EXPECTED_TOOLS
    assert set(registry) == set(_EXPECTED_TOOLS)
    assert registry['ralph_start'] is ralph.ralph_start


def test_register_ralph_tools_into_register_tool_object():
    class Registry:
        def __init__(self):
            self.items = []

        def register_tool(self, spec, fn):
            self.items.append((spec['name'], fn))

    registry = Registry()
    ralph.register_ralph_tools(registry)
    assert [name for name, _ in registry.items] == _EXPECTED_TOOLS


def test_register_ralph_tools_into_register_object():
    class Registry:
        def __init__(self):
            self.items = []

        def register(self, name, fn, spec):
            self.items.append((name, fn, spec['name']))

    registry = Registry()
    ralph.register_ralph_tools(registry)
    assert [name for name, _, _ in registry.items] == _EXPECTED_TOOLS


def test_register_ralph_tools_rejects_unsupported_registry():
    with pytest.raises(ralph.RalphToolError):
        ralph.register_ralph_tools(object())


# --------------------------------------------------------------------------
# Unit — HTTP result normalisation + SSE parsing
# --------------------------------------------------------------------------

def test_wrap_result_marks_http_errors():
    ok = ralph._wrap_result(200, {'loop_id': 'x'})
    assert ok == {'loop_id': 'x'}
    err = ralph._wrap_result(404, {'detail': 'no loop'})
    assert err['error'] == 'http_error'
    assert err['_http_status'] == 404
    non_dict = ralph._wrap_result(500, 'boom')
    assert non_dict['result'] == 'boom'
    assert non_dict['_http_status'] == 500


def test_parse_sse_block_decodes_event_and_json_data():
    frame = ralph.parse_sse_block('event: header\ndata: {"iter": 7}')
    assert frame == {'event': 'header', 'data': {'iter': 7}}


def test_parse_sse_block_ignores_empty_and_comment_only_blocks():
    assert ralph.parse_sse_block('') is None
    assert ralph.parse_sse_block(': keep-alive comment') is None


def test_parse_sse_block_keeps_non_json_data_as_string():
    frame = ralph.parse_sse_block('event: note\ndata: plain text')
    assert frame == {'event': 'note', 'data': 'plain text'}


# --------------------------------------------------------------------------
# Integration — wire the tool client to the real T-RP-J6 routes
# --------------------------------------------------------------------------

class _TestClientRalphClient:
    """`RalphHttpClient` backed by a FastAPI `TestClient` — drives the real
    `openhands.server.routes.ralph` router in-process."""

    def __init__(self, test_client, prefix='/api/v1/ralph'):
        self._tc = test_client
        self._prefix = prefix

    @staticmethod
    def _body(resp):
        try:
            return resp.json()
        except ValueError:
            return {'raw': resp.text}

    async def get(self, path, params):
        resp = self._tc.get(self._prefix + path, params=params)
        return ralph._wrap_result(resp.status_code, self._body(resp))

    async def post(self, path, body):
        resp = self._tc.post(self._prefix + path, json=body)
        return ralph._wrap_result(resp.status_code, self._body(resp))

    async def get_sse(self, path, params):
        resp = self._tc.get(self._prefix + path, params=params)
        if resp.status_code >= 400:
            yield {'event': 'error',
                   'data': ralph._wrap_result(resp.status_code,
                                              self._body(resp))}
            return
        for block in resp.text.split('\n\n'):
            frame = ralph.parse_sse_block(block)
            if frame is not None:
                yield frame


@pytest.fixture
def integration(tmp_path, monkeypatch):
    """A real FastAPI app + supervisor with the tool client pointed at it."""
    pytest.importorskip('fastapi')
    from fastapi import FastAPI
    from fastapi.testclient import TestClient

    from openhands.server.routes import ralph as ralph_routes
    from openhands.server.services.ralph_supervisor import (
        CommandResult,
        RalphSupervisor,
    )

    _report = {
        'loop_id': 'p-001',
        'header': {'project': 'p', 'current_state': 'running'},
        'progress': {'tasks_done': 2, 'tasks_total': 3, 'iters_run': 3},
    }

    def _command_runner(argv, cwd, timeout):
        script = os.path.basename(str(argv[0]))
        cwd = Path(cwd)
        if script == 'ralph_init.sh':
            ralph_dir = cwd / '.ralph'
            ralph_dir.mkdir(parents=True, exist_ok=True)
            (ralph_dir / 'config.json').write_text(
                json.dumps({'loop': {}}), encoding='utf-8'
            )
            (ralph_dir / 'state.json').write_text(
                json.dumps({
                    'status': 'running',
                    'loop_id': 'loop-test',
                    'current_iter': 0,
                    'completed_tasks': 0,
                    'total_tasks': 3,
                    'last_pid': 0,
                }),
                encoding='utf-8',
            )
            return CommandResult(0, '', '')
        if script == 'report.sh':
            return CommandResult(0, json.dumps(_report), '')
        return CommandResult(0, 'ok', '')

    def _stream_factory(events):
        async def factory(argv, cwd):
            for event in events:
                yield (json.dumps(event) + '\n').encode('utf-8')

        return factory

    stream_events = [
        {'event': 'header', 'iter': 13, 'project': 'p', 'tasks_done': 2},
        {'event': 'lines', 'iter': 13, 'text': '> running tests\n'},
        {'event': 'end', 'reason': 'duration_cap'},
    ]
    supervisor = RalphSupervisor(
        tmp_path / 'projects',
        command_runner=_command_runner,
        stream_factory=_stream_factory(stream_events),
    )
    workspace = supervisor.projects_root / 'p' / 'workspace'
    (workspace / '.ralph').mkdir(parents=True, exist_ok=True)

    class _FakeUserAuth:
        async def get_user_id(self):
            return 'joseph-lewis'

    async def _fake_get_user_auth(request):
        return _FakeUserAuth()

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor

    tool_client = _TestClientRalphClient(TestClient(app))
    ralph.configure_http_client(tool_client)
    ralph.configure_project_resolver(lambda: 'p')
    try:
        yield
    finally:
        ralph.configure_http_client(None)
        ralph.configure_project_resolver(ralph._default_project_resolver)


def test_integration_start_status_progress(integration):
    started = _run(ralph.ralph_start(_b64(_PRD_OK), branch_suffix='auth'))
    assert '_http_status' not in started
    assert started['status'] == 'running'
    assert started['tracker_total'] == 3

    status = _run(ralph.ralph_status())
    assert status['status'] == 'running'

    progress = _run(ralph.ralph_progress())
    assert progress['progress']['tasks_done'] == 2


def test_integration_queue_roundtrip(integration):
    _run(ralph.ralph_start(_b64(_PRD_OK)))

    add = _run(ralph.ralph_queue_add(_b64(_PRD_OK), 'billing.md'))
    assert '_http_status' not in add

    listed = _run(ralph.ralph_queue_list())
    assert len(listed['entries']) == 1

    removed = _run(ralph.ralph_queue_remove('1'))
    assert '_http_status' not in removed
    assert len(_run(ralph.ralph_queue_list())['entries']) == 0

    _run(ralph.ralph_queue_add(_b64(_PRD_OK), 'b.md'))
    cleared = _run(ralph.ralph_queue_clear())
    assert '_http_status' not in cleared
    assert len(_run(ralph.ralph_queue_list())['entries']) == 0


def test_integration_review_lists_archives(integration):
    _run(ralph.ralph_start(_b64(_PRD_OK)))
    review = _run(ralph.ralph_review())
    assert '_http_status' not in review
    assert 'archives' in review


def test_integration_answer_body_shape_is_accepted(integration):
    """A 404 (question not found) — not a 422 — proves the request body
    field names match the route's `AnswerRequest` model."""
    _run(ralph.ralph_start(_b64(_PRD_OK)))
    result = _run(ralph.ralph_answer('Q-does-not-exist', 'an answer'))
    assert result.get('_http_status') != 422


def test_integration_stop(integration):
    _run(ralph.ralph_start(_b64(_PRD_OK)))
    stopped = _run(ralph.ralph_stop())
    assert stopped.get('_http_status') != 422


def test_integration_stream_yields_real_sse_events(integration):
    _run(ralph.ralph_start(_b64(_PRD_OK)))
    events = _run(_collect(ralph.ralph_stream(duration_sec=60)))
    kinds = [e['event'] for e in events]
    assert 'header' in kinds
    assert kinds[-1] == 'end'
