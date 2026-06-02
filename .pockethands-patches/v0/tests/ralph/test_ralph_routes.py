"""Endpoint tests for `openhands.server.routes.ralph` (T-RP-J6).

Covers the eleven `/api/v1/ralph/...` endpoints from PRD §5.2:

- 6 core — start (200 / 422 no-checkboxes / 409 conflict / 404), status,
  progress (report.sh JSON), stream (SSE), stop, answer.
- 5 queue — list, add, remove (by position + by id), clear, review (archive
  list + per-archive report).
- The SSE plumbing — `header`/`lines`/`rollover`/`end` frames, the
  `queue_advance` rollover annotation, idle heartbeats, and the
  disconnect → subprocess-reap path.
- The 1-stream-per-project limit surfacing as HTTP 429.

The supervisor is constructed with injected `command_runner` / `stream_factory`
hooks so nothing here needs WSL, tmux, or the bash scripts. If FastAPI is not
installed in the host Python (e.g. when this file is collected on the Mac
shell during local Ralph iters) the module skips cleanly — the deployed
OpenHands image always provides FastAPI.
"""
from __future__ import annotations

import asyncio
import base64
import json
import os
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402
from openhands.server.services.ralph_supervisor import (  # noqa: E402
    CommandResult,
    RalphSupervisor,
)

# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------

_PRD_OK = (
    '# Auth refactor\n\n'
    'Rework the auth layer.\n\n'
    '- [ ] T1 — read existing middleware\n'
    '- [ ] T2 — design the schema\n'
    '- [ ] T3 — ship it\n'
)
_PRD_NO_CHECKBOXES = '# Empty PRD\n\nJust prose, no tasks here.\n'

_REPORT_FIXTURE: dict[str, Any] = {
    'loop_id': 'p-001',
    'header': {'project': 'p', 'current_state': 'running'},
    'progress': {'tasks_done': 2, 'tasks_total': 3, 'iters_run': 3},
    'commits': [{'sha': 'abc1234', 'msg': 'do a thing'}],
}


def _b64(text: str) -> str:
    return base64.b64encode(text.encode('utf-8')).decode('ascii')


def _make_project(root: Path, project_id: str) -> Path:
    """Create `<root>/<id>/workspace/.ralph/` and return the workspace dir."""
    workspace = root / project_id / 'workspace'
    (workspace / '.ralph').mkdir(parents=True, exist_ok=True)
    return workspace


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _fake_command_runner(argv, cwd, timeout):
    """Stand in for the bash scripts the supervisor shells out to."""
    script = os.path.basename(str(argv[0]))
    cwd = Path(cwd)
    if script == 'ralph_init.sh':
        ralph = cwd / '.ralph'
        ralph.mkdir(parents=True, exist_ok=True)
        # Mirror real ralph_init.sh: copy the `--prd` file to `.ralph/prd.md`
        # so a start → GET /prd round-trip is faithful (PRD §6 Phase 3 persist).
        try:
            argv_list = list(argv)
            prd_src = Path(argv_list[argv_list.index('--prd') + 1])
            (ralph / 'prd.md').write_text(
                prd_src.read_text(encoding='utf-8'), encoding='utf-8'
            )
        except (ValueError, IndexError, OSError):
            pass
        (ralph / 'config.json').write_text(
            json.dumps({'loop': {}}), encoding='utf-8'
        )
        (ralph / 'state.json').write_text(
            json.dumps(
                {
                    'status': 'running',
                    'loop_id': 'loop-test',
                    'current_iter': 0,
                    'completed_tasks': 0,
                    'total_tasks': 3,
                    'last_pid': 0,
                }
            ),
            encoding='utf-8',
        )
        return CommandResult(0, '', '')
    if script == 'ralph_run.sh':
        return CommandResult(0, 'spawned', '')
    if script == 'report.sh':
        return CommandResult(0, json.dumps(_REPORT_FIXTURE), '')
    return CommandResult(0, '', '')


def _stream_factory(events, *, hang: bool = False, closed: dict | None = None):
    """Build a `stream_factory` yielding canned NDJSON events.

    `closed['v']` flips True when the generator's `finally` runs — i.e. when
    the `ralph_stream.sh` subprocess would be reaped.
    """
    closed = closed if closed is not None else {}
    closed.setdefault('v', False)

    async def factory(argv, cwd):
        try:
            for event in events:
                if isinstance(event, (bytes, bytearray)):
                    yield bytes(event)
                else:
                    yield (json.dumps(event) + '\n').encode('utf-8')
            if hang:
                while True:
                    await asyncio.sleep(3600)
        finally:
            closed['v'] = True

    return factory


def _make_supervisor(tmp_path: Path, *, stream_factory=None) -> RalphSupervisor:
    return RalphSupervisor(
        tmp_path / 'projects',
        command_runner=_fake_command_runner,
        stream_factory=stream_factory or _stream_factory([b'x\n']),
    )


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    supervisor: RalphSupervisor,
    *,
    user_id: str | None = 'joseph-lewis',
) -> TestClient:
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor
    return TestClient(app)


def _parse_sse(text: str) -> list[tuple[str, dict]]:
    """Parse an SSE body into `(event, data)` pairs."""
    out: list[tuple[str, dict]] = []
    for block in text.split('\n\n'):
        block = block.strip()
        if not block:
            continue
        event = 'message'
        data = ''
        for line in block.splitlines():
            if line.startswith('event:'):
                event = line[len('event:'):].strip()
            elif line.startswith('data:'):
                data = line[len('data:'):].strip()
        out.append((event, json.loads(data) if data else {}))
    return out


# --------------------------------------------------------------------------
# Auth
# --------------------------------------------------------------------------


def test_unauthenticated_request_is_401(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup, user_id=None)
    resp = client.get('/api/v1/ralph/status', params={'project_id': 'p'})
    assert resp.status_code == 401


def test_non_allowlisted_user_is_403(tmp_path, monkeypatch):
    # T-RP-J10: an authenticated identity that is not on the `ralph:*`
    # GitHub-OAuth allow-list gets a 403 naming the missing permission.
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup, user_id='mallory')
    resp = client.get('/api/v1/ralph/status', params={'project_id': 'p'})
    assert resp.status_code == 403
    assert 'ralph:read' in resp.json()['detail']


# --------------------------------------------------------------------------
# /start
# --------------------------------------------------------------------------


def test_start_loop_returns_running_status(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/start',
        json={
            'project_id': 'p',
            'prd_markdown': _b64(_PRD_OK),
            'branch_suffix': 'auth',
        },
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'running'
    assert body['tracker_total'] == 3


def test_start_loop_rejects_prd_without_checkboxes(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'p', 'prd_markdown': _b64(_PRD_NO_CHECKBOXES)},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'no_tracker_checkboxes'


def test_start_loop_rejects_bad_base64(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'p', 'prd_markdown': 'not%%%base64'},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'invalid_base64'


def test_start_loop_unknown_project_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'ghost', 'prd_markdown': _b64(_PRD_OK)},
    )
    assert resp.status_code == 404


def test_start_loop_conflict_when_live_loop_exists(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    # A loop with this process's own PID is unambiguously "alive".
    (workspace / '.ralph' / 'state.json').write_text(
        json.dumps(
            {'status': 'running', 'loop_id': 'live-1', 'last_pid': os.getpid()}
        ),
        encoding='utf-8',
    )
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'p', 'prd_markdown': _b64(_PRD_OK)},
    )
    assert resp.status_code == 409
    assert resp.json()['detail']['loop_id'] == 'live-1'


# --------------------------------------------------------------------------
# /status, /progress, /stop
# --------------------------------------------------------------------------


def test_status_reflects_state_json(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    (workspace / '.ralph' / 'state.json').write_text(
        json.dumps(
            {
                'status': 'running',
                'loop_id': 'p-001',
                'current_iter': 4,
                'completed_tasks': 2,
                'total_tasks': 5,
            }
        ),
        encoding='utf-8',
    )
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/status', params={'project_id': 'p'})
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'running'
    assert body['tracker_done'] == 2
    assert body['tracker_total'] == 5
    assert 'current_iter_hang_budget_sec' in body


def test_status_unknown_project_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/status', params={'project_id': 'ghost'})
    assert resp.status_code == 404


# --------------------------------------------------------------------------
# /prd (persisted PRD for "View PRD")
# --------------------------------------------------------------------------


def test_prd_returns_persisted_markdown_after_start(tmp_path, monkeypatch):
    # PRD §6 Phase 3: starting a loop persists the PRD at `.ralph/prd.md`; the
    # app fetches it on demand for "View PRD" (round-trip start → GET /prd).
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    start = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'p', 'prd_markdown': _b64(_PRD_OK)},
    )
    assert start.status_code == 200

    resp = client.get('/api/v1/ralph/prd', params={'project_id': 'p'})
    assert resp.status_code == 200
    body = resp.json()
    assert body['project_id'] == 'p'
    assert body['prd_markdown'] == _PRD_OK
    assert body['prd_title'] == 'Auth refactor'


def test_prd_unknown_project_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/prd', params={'project_id': 'ghost'})
    assert resp.status_code == 404


def test_prd_missing_file_is_404(tmp_path, monkeypatch):
    # Workspace exists but no loop has been started → no `.ralph/prd.md` yet.
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/prd', params={'project_id': 'p'})
    assert resp.status_code == 404


def test_prd_requires_read_permission(tmp_path, monkeypatch):
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup, user_id='mallory')
    resp = client.get('/api/v1/ralph/prd', params={'project_id': 'p'})
    assert resp.status_code == 403
    assert 'ralph:read' in resp.json()['detail']


def test_progress_returns_report_json(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/progress', params={'project_id': 'p'})
    assert resp.status_code == 200
    assert resp.json() == _REPORT_FIXTURE


def test_stop_graceful_drops_stop_sentinel(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    (workspace / '.ralph' / 'state.json').write_text(
        json.dumps({'status': 'running', 'last_pid': 0}), encoding='utf-8'
    )
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/stop', json={'project_id': 'p', 'graceful': True}
    )
    assert resp.status_code == 200
    assert resp.json()['stopped_via'] == 'stop_sentinel'
    assert (workspace / '.ralph' / 'STOP').is_file()


# --------------------------------------------------------------------------
# /answer
# --------------------------------------------------------------------------


def test_answer_writes_answered_and_resolves_pending(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    pending = workspace / '.ralph' / 'questions' / 'pending'
    pending.mkdir(parents=True, exist_ok=True)
    qfile = pending / 'Q-20260520-040112.md'
    qfile.write_text('# Question\nHS256 or RS256?\n', encoding='utf-8')

    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/answer',
        json={
            'project_id': 'p',
            'question_id': 'Q-20260520-040112',
            'answer_markdown': 'Use RS256.',
        },
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'answered'

    answered = workspace / '.ralph' / 'questions' / 'answered'
    resolved = workspace / '.ralph' / 'questions' / 'resolved'
    answered_file = answered / 'Q-20260520-040112.md'
    assert answered_file.is_file()
    assert 'Use RS256.' in answered_file.read_text(encoding='utf-8')
    assert (resolved / 'Q-20260520-040112.md').is_file()
    assert not qfile.exists()


def test_answer_unknown_question_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/answer',
        json={
            'project_id': 'p',
            'question_id': 'Q-does-not-exist',
            'answer_markdown': 'x',
        },
    )
    assert resp.status_code == 404


# --------------------------------------------------------------------------
# Queue round-trip
# --------------------------------------------------------------------------


def test_queue_round_trip(tmp_path, monkeypatch):
    """Add 3 / list / remove pos 2 / list / clear / list empty (PRD §5.2 exit)."""
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    # Empty queue on a fresh project is normal, not an error.
    resp = client.get('/api/v1/ralph/queue', params={'project_id': 'p'})
    assert resp.status_code == 200
    assert resp.json()['entries'] == []

    ids = []
    for name in ('billing', 'notifications', 'analytics'):
        prd = f'# {name.title()} PRD\n\n- [ ] T1 — do {name}\n'
        resp = client.post(
            '/api/v1/ralph/queue/add',
            json={
                'project_id': 'p',
                'prd_markdown': _b64(prd),
                'prd_filename': f'{name}-prd.md',
            },
        )
        assert resp.status_code == 200
        entry = resp.json()
        assert entry['tracker_count'] == 1
        ids.append(entry['id'])

    resp = client.get('/api/v1/ralph/queue', params={'project_id': 'p'})
    entries = resp.json()['entries']
    assert [e['position'] for e in entries] == [1, 2, 3]
    assert entries[1]['prd_title'] == 'Notifications PRD'

    # Remove the middle entry by 1-based position.
    resp = client.post(
        '/api/v1/ralph/queue/remove', json={'project_id': 'p', 'target': '2'}
    )
    assert resp.status_code == 200
    assert resp.json()['removed']['id'] == ids[1]
    assert len(resp.json()['entries']) == 2

    # Remove a remaining entry by its id.
    resp = client.post(
        '/api/v1/ralph/queue/remove',
        json={'project_id': 'p', 'target': ids[0]},
    )
    assert resp.status_code == 200

    resp = client.post('/api/v1/ralph/queue/clear', json={'project_id': 'p'})
    assert resp.status_code == 200
    assert resp.json()['cleared'] == 1

    resp = client.get('/api/v1/ralph/queue', params={'project_id': 'p'})
    assert resp.json()['entries'] == []


def test_queue_add_rejects_prd_without_checkboxes(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/queue/add',
        json={'project_id': 'p', 'prd_markdown': _b64(_PRD_NO_CHECKBOXES)},
    )
    assert resp.status_code == 422
    assert resp.json()['detail']['reason'] == 'no_tracker_checkboxes'


def test_queue_remove_unknown_target_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/queue/remove',
        json={'project_id': 'p', 'target': '99'},
    )
    assert resp.status_code == 404


def test_queue_add_writes_prd_inside_queue_dir(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.post(
        '/api/v1/ralph/queue/add',
        json={
            'project_id': 'p',
            'prd_markdown': _b64('# Q\n- [ ] T1\n'),
            'prd_filename': '../../../etc/passwd',
        },
    )
    assert resp.status_code == 200
    prd_path = Path(resp.json()['prd_path'])
    prds_dir = workspace / '.ralph' / 'queue' / 'prds'
    assert prd_path.resolve().is_relative_to(prds_dir.resolve())


def test_queue_reorder_rewrites_pending_order(tmp_path, monkeypatch):
    """`/queue/reorder` rewrites the pending order to match `ordered_ids`."""
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    ids = []
    for name in ('billing', 'notifications', 'analytics'):
        resp = client.post(
            '/api/v1/ralph/queue/add',
            json={
                'project_id': 'p',
                'prd_markdown': _b64(f'# {name.title()}\n\n- [ ] T1 — {name}\n'),
                'prd_filename': f'{name}-prd.md',
            },
        )
        assert resp.status_code == 200
        ids.append(resp.json()['id'])

    # Reverse the order: analytics, notifications, billing.
    new_order = [ids[2], ids[1], ids[0]]
    resp = client.post(
        '/api/v1/ralph/queue/reorder',
        json={'project_id': 'p', 'ordered_ids': new_order},
    )
    assert resp.status_code == 200
    entries = resp.json()['entries']
    assert [e['id'] for e in entries] == new_order
    assert [e['position'] for e in entries] == [1, 2, 3]

    # The new order is persisted — a fresh list reflects it.
    resp = client.get('/api/v1/ralph/queue', params={'project_id': 'p'})
    assert [e['id'] for e in resp.json()['entries']] == new_order


def test_queue_reorder_omitted_ids_keep_trailing_order(tmp_path, monkeypatch):
    """A partial `ordered_ids` never drops a PRD — omitted ids stay last."""
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    ids = []
    for name in ('a', 'b', 'c'):
        resp = client.post(
            '/api/v1/ralph/queue/add',
            json={
                'project_id': 'p',
                'prd_markdown': _b64(f'# {name}\n\n- [ ] T1\n'),
                'prd_filename': f'{name}.md',
            },
        )
        ids.append(resp.json()['id'])

    # Only name the last entry first; the rest keep their relative order.
    resp = client.post(
        '/api/v1/ralph/queue/reorder',
        json={'project_id': 'p', 'ordered_ids': [ids[2]]},
    )
    assert resp.status_code == 200
    assert [e['id'] for e in resp.json()['entries']] == [ids[2], ids[0], ids[1]]


def test_queue_reorder_rejects_active_entry(tmp_path, monkeypatch):
    """Naming the active PRD in `ordered_ids` is a 400 (PRD §7 constraint 4)."""
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    # Seed a queue with one active + one pending entry directly.
    queue_file = workspace / '.ralph' / 'queue.json'
    queue_file.write_text(
        json.dumps(
            {
                'version': 1,
                'entries': [
                    {'id': 'q-active', 'prd_path': '', 'status': 'active'},
                    {'id': 'q-pending', 'prd_path': '', 'status': 'pending'},
                ],
            }
        ),
        encoding='utf-8',
    )

    resp = client.post(
        '/api/v1/ralph/queue/reorder',
        json={'project_id': 'p', 'ordered_ids': ['q-active', 'q-pending']},
    )
    assert resp.status_code == 400
    assert resp.json()['detail']['reason'] == 'cannot_reorder_active'


# --------------------------------------------------------------------------
# /review
# --------------------------------------------------------------------------


def test_review_lists_archives(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    workspace = _make_project(sup.projects_root, 'p')
    archive = workspace / '.ralph-auth-refactor'
    archive.mkdir(parents=True, exist_ok=True)
    (archive / 'state.json').write_text(
        json.dumps(
            {
                'status': 'completed',
                'completed_at': '2026-05-20T08:14:22Z',
                'completed_tasks': 18,
                'total_tasks': 18,
                'branch': 'ralph/20260519-2200-auth-refactor',
            }
        ),
        encoding='utf-8',
    )
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/review', params={'project_id': 'p'})
    assert resp.status_code == 200
    archives = resp.json()['archives']
    assert len(archives) == 1
    assert archives[0]['slug'] == 'auth-refactor'
    assert archives[0]['tracker_done'] == 18


def test_review_with_archive_returns_report(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)
    resp = client.get(
        '/api/v1/ralph/review',
        params={'project_id': 'p', 'archive': 'auth-refactor'},
    )
    assert resp.status_code == 200
    assert resp.json() == _REPORT_FIXTURE


# --------------------------------------------------------------------------
# /stream (SSE)
# --------------------------------------------------------------------------


def test_stream_emits_header_lines_and_end(tmp_path, monkeypatch):
    closed: dict = {}
    events = [
        {'event': 'header', 'iter': 13, 'project': 'p', 'tasks_done': 2},
        {'event': 'lines', 'iter': 13, 'text': '> running tests\n'},
        {'event': 'rollover', 'prev_iter': 13, 'next_iter': 1},
        {'event': 'end', 'reason': 'loop_completed'},
    ]
    sup = _make_supervisor(
        tmp_path, stream_factory=_stream_factory(events, closed=closed)
    )
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    with client.stream(
        'GET', '/api/v1/ralph/stream', params={'project_id': 'p'}
    ) as resp:
        assert resp.status_code == 200
        assert resp.headers['content-type'].startswith('text/event-stream')
        body = ''.join(resp.iter_text())

    frames = _parse_sse(body)
    kinds = [event for event, _ in frames]
    assert kinds == ['header', 'lines', 'rollover', 'end']
    rollover = next(data for event, data in frames if event == 'rollover')
    # A rollover into iter-001 is a queue auto-advance — router annotates it.
    assert rollover['reason'] == 'queue_advance'
    # Generator finished → underlying stream subprocess reaped.
    assert closed['v'] is True


def test_stream_busy_returns_429(tmp_path, monkeypatch):
    sup = _make_supervisor(
        tmp_path, stream_factory=_stream_factory([b'x\n'], hang=True)
    )
    _make_project(sup.projects_root, 'p')
    client = _make_client(monkeypatch, sup)

    # Occupy the single per-project stream slot, then hit the endpoint.
    handle = sup.open_stream('p')
    try:
        resp = client.get(
            '/api/v1/ralph/stream', params={'project_id': 'p'}
        )
        assert resp.status_code == 429
    finally:
        asyncio.run(handle.aclose())


def test_stream_unknown_project_is_404(tmp_path, monkeypatch):
    sup = _make_supervisor(tmp_path)
    client = _make_client(monkeypatch, sup)
    resp = client.get('/api/v1/ralph/stream', params={'project_id': 'ghost'})
    assert resp.status_code == 404


def test_sse_event_stream_reaps_on_disconnect():
    """Closing the SSE generator (client disconnect) reaps the stream."""

    async def _check() -> bool:
        closed = {'v': False}

        async def source():
            try:
                yield b'{"event": "header", "iter": 1}\n'
                yield b'{"event": "lines", "text": "x"}\n'
                while True:
                    await asyncio.sleep(3600)
            finally:
                closed['v'] = True

        gen = ralph_routes._sse_event_stream(source(), heartbeat_sec=0.05)
        first = await gen.__anext__()
        second = await gen.__anext__()
        await gen.aclose()  # simulate client disconnect
        assert 'event: header' in first
        assert 'event: lines' in second
        return closed['v']

    assert asyncio.run(_check()) is True


def test_sse_event_stream_emits_idle_heartbeats():
    async def _check() -> list[str]:
        async def source():
            yield b'{"event": "header", "iter": 1}\n'
            await asyncio.sleep(3600)

        gen = ralph_routes._sse_event_stream(source(), heartbeat_sec=0.05)
        frames = [await gen.__anext__(), await gen.__anext__()]
        await gen.aclose()
        return frames

    frames = asyncio.run(_check())
    assert 'event: header' in frames[0]
    assert 'event: heartbeat' in frames[1]
