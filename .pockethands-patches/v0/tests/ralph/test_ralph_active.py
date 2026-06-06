"""Endpoint tests for `GET /api/v1/ralph/active` (Remote Autopilot Launch T6).

`/active` is the per-user discovery projection the phone app polls to find loops
it did NOT launch — an IDE-launched loop's `project_id` is minted server-side, so
the app can only learn about it here and merge it into Active Runs (PRD §5
client-work #1). These tests assert the security + shape contract:

- auth: missing identity → 401; the caller must hold `ralph:read`.
- ISOLATION (the headline invariant): the list contains ONLY loops whose
  authoritative `owner.json` marker names the caller. User B's running loop is
  NEVER returned to user A, and a loop with no owner marker fails closed (absent).
- shape: each entry is `{project_id, loop_id, origin, ide, prd_title, status,
  started_at}`, with `origin`/`ide` read from the same owner marker (the §3.3
  labels) and `prd_title` from the persisted PRD; a JWT/app-launched loop (no
  origin) reports `origin`/`ide` as `None`.
- "active" == non-terminal: a completed / stopped / failed loop drops off.
- empty list when the caller owns no running loops.

The supervisor is a real `RalphSupervisor` pointed at a tmp `projects_root`; the
on-disk `state.json` / `owner.json` / `prd.md` are written directly (no WSL, tmux,
or bash — `/active` is a pure read projection). If FastAPI is absent (collected on
the Mac shell during local Ralph iters) the module skips cleanly.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402
from openhands.server.services.ralph_supervisor import (  # noqa: E402
    RalphSupervisor,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_loop(
    root: Path,
    project_id: str,
    owner: str | None,
    *,
    status: str = 'running',
    loop_id: str | None = None,
    started_at: str | None = '2026-06-06T13:00:00Z',
    origin: str | None = None,
    ide: str | None = None,
    prd: str | None = None,
) -> None:
    """Lay down one project's on-disk registry under `<root>/<id>/`.

    Writes `workspace/.ralph/state.json` (the loop snapshot `refresh` reads) and,
    when `owner` is given, the SUPERVISOR-OWNED `owner.json` marker (the
    authoritative one outside the bind-mounted workspace) carrying the optional
    §3.3 `origin`/`ide` labels. `prd` (when given) is persisted at
    `workspace/.ralph/prd.md` so `_first_h1` can derive a title.
    """
    ralph_dir = root / project_id / 'workspace' / '.ralph'
    ralph_dir.mkdir(parents=True, exist_ok=True)
    ralph_dir.joinpath('state.json').write_text(
        json.dumps(
            {
                'status': status,
                'loop_id': loop_id or f'loop-{project_id}',
                'started_at': started_at,
                'current_iter': 1,
                'completed_tasks': 0,
                'total_tasks': 3,
                'last_pid': 0,
            }
        )
        + '\n',
        encoding='utf-8',
    )
    if prd is not None:
        ralph_dir.joinpath('prd.md').write_text(prd, encoding='utf-8')
    if owner is not None:
        marker = root / project_id / 'owner.json'
        payload: dict[str, str] = {'owner_user_id': owner}
        if origin:
            payload['origin'] = origin
        if ide:
            payload['ide'] = ide
        marker.write_text(json.dumps(payload) + '\n', encoding='utf-8')


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    supervisor: RalphSupervisor,
    *,
    user_id: str | None = 'alice',
) -> TestClient:
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor
    return TestClient(app)


@pytest.fixture(autouse=True)
def _allowlist(monkeypatch: pytest.MonkeyPatch):
    """`alice` and `bob` are both on the ralph allow-list so the `ralph:read`
    gate passes for both — OWNERSHIP (not the allow-list) is what isolates them."""
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'alice,bob')
    yield


# --------------------------------------------------------------------------
# Auth
# --------------------------------------------------------------------------


def test_unauthenticated_request_is_401(tmp_path, monkeypatch):
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'p', owner='alice')
    client = _make_client(monkeypatch, sup, user_id=None)
    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 401


def test_non_allowlisted_user_is_403(tmp_path, monkeypatch):
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'p', owner='mallory')
    client = _make_client(monkeypatch, sup, user_id='mallory')
    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 403


# --------------------------------------------------------------------------
# Isolation — the headline invariant
# --------------------------------------------------------------------------


def test_lists_only_callers_loops(tmp_path, monkeypatch):
    """User B's running loop is NEVER returned to user A (per-user isolation)."""
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'alice-1', owner='alice')
    _make_loop(sup.projects_root, 'alice-2', owner='alice')
    _make_loop(sup.projects_root, 'bob-1', owner='bob')
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 200, resp.text
    ids = {e['project_id'] for e in resp.json()['loops']}
    assert ids == {'alice-1', 'alice-2'}
    assert 'bob-1' not in ids


def test_unregistered_loop_fails_closed(tmp_path, monkeypatch):
    """A running loop with NO owner marker is not listed (ownership unproven)."""
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'orphan', owner=None)
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 200, resp.text
    assert resp.json()['loops'] == []


# --------------------------------------------------------------------------
# Shape
# --------------------------------------------------------------------------


def test_entry_shape_with_origin_and_title(tmp_path, monkeypatch):
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(
        sup.projects_root,
        'ide-launch-xyz',
        owner='alice',
        status='running',
        loop_id='loop-xyz',
        started_at='2026-06-06T13:30:00Z',
        origin='ide-launch',
        ide='cursor',
        prd='# Refactor the auth module\n\n- [ ] T1 — do it\n',
    )
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 200, resp.text
    loops = resp.json()['loops']
    assert len(loops) == 1
    entry = loops[0]
    assert entry == {
        'project_id': 'ide-launch-xyz',
        'loop_id': 'loop-xyz',
        'origin': 'ide-launch',
        'ide': 'cursor',
        'prd_title': 'Refactor the auth module',
        'status': 'running',
        'started_at': '2026-06-06T13:30:00Z',
    }


def test_origin_and_ide_none_for_app_launched_loop(tmp_path, monkeypatch):
    """A JWT/app-launched loop has no origin marker → origin/ide are None."""
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'app-1', owner='alice')  # no origin/ide/prd
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    entry = resp.json()['loops'][0]
    assert entry['origin'] is None
    assert entry['ide'] is None
    assert entry['prd_title'] is None
    assert entry['status'] == 'running'


def test_newest_started_first(tmp_path, monkeypatch):
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'old', owner='alice', started_at='2026-06-06T10:00:00Z')
    _make_loop(sup.projects_root, 'new', owner='alice', started_at='2026-06-06T20:00:00Z')
    _make_loop(sup.projects_root, 'mid', owner='alice', started_at='2026-06-06T15:00:00Z')
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    order = [e['project_id'] for e in resp.json()['loops']]
    assert order == ['new', 'mid', 'old']


# --------------------------------------------------------------------------
# "Active" == non-terminal
# --------------------------------------------------------------------------


@pytest.mark.parametrize(
    'status', ['completed', 'finished', 'stopped', 'killed', 'failed_to_start']
)
def test_terminal_loops_excluded(tmp_path, monkeypatch, status):
    """A loop in a terminal/HALT status is no longer "active" and drops off."""
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'done', owner='alice', status=status)
    _make_loop(sup.projects_root, 'live', owner='alice', status='running')
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    ids = {e['project_id'] for e in resp.json()['loops']}
    assert ids == {'live'}


# --------------------------------------------------------------------------
# Empty
# --------------------------------------------------------------------------


def test_empty_list_when_no_projects(tmp_path, monkeypatch):
    sup = RalphSupervisor(tmp_path / 'projects')
    client = _make_client(monkeypatch, sup, user_id='alice')
    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 200, resp.text
    assert resp.json() == {'loops': []}


def test_empty_list_when_caller_owns_none(tmp_path, monkeypatch):
    """Projects exist, but none owned by the caller → empty list (not other users')."""
    sup = RalphSupervisor(tmp_path / 'projects')
    _make_loop(sup.projects_root, 'bob-1', owner='bob')
    _make_loop(sup.projects_root, 'bob-2', owner='bob')
    client = _make_client(monkeypatch, sup, user_id='alice')

    resp = client.get('/api/v1/ralph/active')
    assert resp.status_code == 200, resp.text
    assert resp.json() == {'loops': []}
