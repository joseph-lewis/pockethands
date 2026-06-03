"""Endpoint tests for `POST /api/v1/ralph/notify` (Phase 7).

The notify endpoint fires ONE ralph loop-event push (question / halt /
completion / queue-advance) through the unified :class:`PushDispatcher` to the
OWNING user's per-user device-token set. These tests assert:

- auth: missing identity → 401; allow-listed-but-not-owner / non-allow-listed
  callers → 403.
- AUTHZ isolation (Sentinel f_cf6d3c / f_dcbf9a): user B's JWT can NOT notify
  user A's project — even when B is on the ralph allow-list — because the
  `owner.json` marker registered at loop start names A. A project whose owner
  was never registered also fails closed (403).
- AUTHZ hardening (iter-081, Sentinel kigi23as7148ofw824qz79n3): the
  authoritative owner marker lives in the supervisor-owned project dir
  (`<root>/<id>/owner.json`), OUTSIDE the sandbox-bind-mounted `workspace/`, so a
  compromised loop cannot rewrite its own owner; the legacy in-workspace marker is
  still read as a backfill fallback and migrated up on first read.
- contract: an unknown event kind → 400; a real ralph kind → 200 and the
  dispatcher is invoked exactly once with the right `kind` / `user_id` /
  `conversation_id` (== project_id, §3.1); the `oh://conversations/<id>`
  deep-link is surfaced in the response.
- best-effort degrade: no dispatcher wired → 200 with `degraded_reason`
  `no_dispatcher`; FCM disabled → 200 with `fcm_disabled` and no send attempted.

The supervisor is a tiny stub (only `projects_root` is exercised by `/notify`)
and the dispatcher is a fake recording its calls — no WSL, tmux, bash, or real
FCM. If FastAPI is absent (collected on the Mac shell) the module skips cleanly.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402


# --------------------------------------------------------------------------
# Fakes / helpers
# --------------------------------------------------------------------------


class _StubSupervisor:
    """Only `projects_root` is read by `/notify` (workspace + owner marker)."""

    def __init__(self, projects_root: Path) -> None:
        self.projects_root = projects_root


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


class _FakeDispatcher:
    """Records `send_for_event` calls; mimics the dispatcher's contract."""

    def __init__(self, *, fcm_enabled: bool = True, successes: int = 2) -> None:
        self.fcm_enabled = fcm_enabled
        self._successes = successes
        self.calls: list[dict] = []

    async def send_for_event(
        self,
        *,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: str | None = None,
        body: str | None = None,
    ) -> int:
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
            }
        )
        return self._successes


def _make_project(projects_root: Path, project_id: str, owner: str | None) -> Path:
    """Create `<root>/<id>/workspace/.ralph/` and (optionally) stamp the LEGACY
    in-workspace owner.json (pre-iter-081 marker location, still read as a
    backfill fallback)."""
    ralph_dir = projects_root / project_id / 'workspace' / '.ralph'
    ralph_dir.mkdir(parents=True, exist_ok=True)
    if owner is not None:
        (ralph_dir / 'owner.json').write_text(
            json.dumps({'owner_user_id': owner}) + '\n', encoding='utf-8'
        )
    return ralph_dir


def _stamp_supervisor_owner(projects_root: Path, project_id: str, owner: str) -> Path:
    """Write the authoritative SUPERVISOR-OWNED owner marker
    (`<root>/<id>/owner.json`, outside the bind-mounted workspace)."""
    marker = projects_root / project_id / 'owner.json'
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text(
        json.dumps({'owner_user_id': owner}) + '\n', encoding='utf-8'
    )
    return marker


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    projects_root: Path,
    *,
    user_id: str | None = 'alice',
    dispatcher: object | None = None,
) -> TestClient:
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: _StubSupervisor(
        projects_root
    )
    app.dependency_overrides[ralph_routes.get_push_dispatcher] = lambda: dispatcher
    return TestClient(app)


@pytest.fixture(autouse=True)
def _allowlist(monkeypatch: pytest.MonkeyPatch):
    """Both `alice` and `bob` are on the ralph allow-list so the permission
    gate passes for both — ownership (not the allow-list) is what distinguishes
    them in the isolation test."""
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'alice,bob')
    yield


# --------------------------------------------------------------------------
# Auth / AUTHZ
# --------------------------------------------------------------------------


def test_unauthenticated_request_is_401(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='alice')
    client = _make_client(monkeypatch, root, user_id=None, dispatcher=_FakeDispatcher())
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'p'},
    )
    assert resp.status_code == 401


def test_non_allowlisted_user_is_403(tmp_path, monkeypatch):
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='mallory')
    client = _make_client(
        monkeypatch, root, user_id='mallory', dispatcher=_FakeDispatcher()
    )
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'p'},
    )
    assert resp.status_code == 403


def test_owner_can_notify_returns_200_and_sends(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    _make_project(root, 'conv-1', owner='alice')
    disp = _FakeDispatcher(successes=3)
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/notify',
        json={
            'event': 'ralph_completed',
            'project_id': 'conv-1',
            'detail': 'all tasks done',
        },
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['ok'] is True
    assert payload['event'] == 'ralph_completed'
    assert payload['user_id'] == 'alice'
    assert payload['conversation_id'] == 'conv-1'
    assert payload['deep_link'] == 'oh://conversations/conv-1'
    assert payload['send_attempted'] is True
    assert payload['successes'] == 3
    assert payload['degraded_reason'] is None

    # Exactly one dispatcher send, with the right kind + per-user routing.
    assert len(disp.calls) == 1
    call = disp.calls[0]
    assert call['user_id'] == 'alice'
    assert call['conversation_id'] == 'conv-1'
    assert call['kind'] == 'ralph_completed'
    assert call['body'] == 'all tasks done'  # detail overrides the default body


def test_notify_carries_last_block_reason_to_halt_body_and_payload(tmp_path, monkeypatch):
    """`/notify` threads `last_block_reason` to the halt body + response (PRD §4.3/T2).

    A `ralph_halted` notify carrying the `RALPH_BLOCKED:` marker (and no explicit
    `detail`) uses the marker as the push body so the tray shows the SPECIFIC
    reason, and echoes it in the response payload for the dashboard.
    """
    root = tmp_path / 'projects'
    _make_project(root, 'conv-1', owner='alice')
    disp = _FakeDispatcher(successes=2)
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)

    reason = 'RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?)'
    resp = client.post(
        '/api/v1/ralph/notify',
        json={
            'event': 'ralph_halted',
            'project_id': 'conv-1',
            'last_block_reason': reason,
        },
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['last_block_reason'] == reason
    # No explicit detail → the block reason becomes the dispatcher body.
    assert len(disp.calls) == 1
    assert disp.calls[0]['body'] == reason


def test_isolation_other_user_cannot_notify_foreign_project(tmp_path, monkeypatch):
    """User B (allow-listed) cannot notify user A's project → 403, no send."""
    root = tmp_path / 'projects'
    _make_project(root, 'alice-conv', owner='alice')
    disp = _FakeDispatcher()
    # bob is on the allow-list (passes the permission gate) but does NOT own it.
    client = _make_client(monkeypatch, root, user_id='bob', dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'alice-conv'},
    )
    assert resp.status_code == 403
    assert resp.json()['detail']['reason'] == 'not_project_owner'
    assert disp.calls == []  # never reached the dispatcher


def test_unregistered_owner_fails_closed_403(tmp_path, monkeypatch):
    """A project with no owner.json marker is unowned → 403 (fail-closed)."""
    root = tmp_path / 'projects'
    _make_project(root, 'orphan', owner=None)  # workspace exists, no owner marker
    disp = _FakeDispatcher()
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_halted', 'project_id': 'orphan'},
    )
    assert resp.status_code == 403
    assert disp.calls == []


# --------------------------------------------------------------------------
# AUTHZ hardening (iter-081) — supervisor-owned marker
# --------------------------------------------------------------------------


def test_supervisor_owned_marker_is_authoritative(tmp_path, monkeypatch):
    """A loop registered post-hardening has ONLY the supervisor-owned marker
    (no in-workspace owner.json) — the owner can still notify (200) and a
    non-owner is rejected (403)."""
    root = tmp_path / 'projects'
    _make_project(root, 'conv-1', owner=None)  # workspace exists, no legacy marker
    _stamp_supervisor_owner(root, 'conv-1', 'alice')

    # Owner alice → 200.
    disp = _FakeDispatcher()
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text
    assert len(disp.calls) == 1

    # Non-owner bob (allow-listed) → 403, no send.
    disp_b = _FakeDispatcher()
    client_b = _make_client(monkeypatch, root, user_id='bob', dispatcher=disp_b)
    resp_b = client_b.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'conv-1'},
    )
    assert resp_b.status_code == 403
    assert disp_b.calls == []


def test_workspace_marker_cannot_override_supervisor_marker(tmp_path, monkeypatch):
    """Tamper-resistance: a compromised loop rewrites its in-workspace owner.json
    to its own attacker id, but the authoritative supervisor-owned marker wins —
    the real owner can notify, the attacker cannot."""
    root = tmp_path / 'projects'
    # Legacy in-workspace marker claims `bob` (simulating sandbox tampering)...
    _make_project(root, 'conv-1', owner='bob')
    # ...but the supervisor-owned marker (outside the sandbox) names alice.
    _stamp_supervisor_owner(root, 'conv-1', 'alice')

    # alice (real owner) → 200.
    disp = _FakeDispatcher()
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_halted', 'project_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text

    # bob (the in-workspace marker's claim) → 403: the tampered marker is ignored.
    disp_b = _FakeDispatcher()
    client_b = _make_client(monkeypatch, root, user_id='bob', dispatcher=disp_b)
    resp_b = client_b.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_halted', 'project_id': 'conv-1'},
    )
    assert resp_b.status_code == 403
    assert disp_b.calls == []


def test_legacy_workspace_marker_is_migrated_backfill(tmp_path, monkeypatch):
    """Backfill: a pre-hardening loop has ONLY the legacy in-workspace marker.
    The owner can still notify (200) AND the marker is migrated up to the
    supervisor-owned location so subsequent reads are authoritative."""
    root = tmp_path / 'projects'
    _make_project(root, 'conv-1', owner='alice')  # legacy marker only
    supervisor_marker = root / 'conv-1' / 'owner.json'
    assert not supervisor_marker.exists()  # not yet migrated

    disp = _FakeDispatcher()
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text
    assert len(disp.calls) == 1

    # The legacy marker was migrated up to the supervisor-owned location.
    assert supervisor_marker.exists()
    assert json.loads(supervisor_marker.read_text())['owner_user_id'] == 'alice'


def test_unknown_project_is_404(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    root.mkdir(parents=True, exist_ok=True)
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=_FakeDispatcher())
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'nope'},
    )
    assert resp.status_code == 404


# --------------------------------------------------------------------------
# Contract / degrade
# --------------------------------------------------------------------------


def test_unknown_event_kind_is_400(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='alice')
    disp = _FakeDispatcher()
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)
    resp = client.post(
        '/api/v1/ralph/notify',
        # `finished` is a chat kind, NOT a ralph loop kind — must be rejected.
        json={'event': 'finished', 'project_id': 'p'},
    )
    assert resp.status_code == 400
    assert resp.json()['detail']['reason'] == 'unknown_event_kind'
    assert disp.calls == []


def test_body_user_id_is_rejected(tmp_path, monkeypatch):
    """`extra='forbid'` blocks any smuggled identity field (422)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='alice')
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=_FakeDispatcher())
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'p', 'user_id': 'bob'},
    )
    assert resp.status_code == 422


def test_no_dispatcher_degrades_to_200_noop(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='alice')
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=None)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_advanced', 'project_id': 'p'},
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['ok'] is True
    assert payload['send_attempted'] is False
    assert payload['successes'] == 0
    assert payload['degraded_reason'] == 'no_dispatcher'


def test_fcm_disabled_degrades_to_200_noop(tmp_path, monkeypatch):
    root = tmp_path / 'projects'
    _make_project(root, 'p', owner='alice')
    disp = _FakeDispatcher(fcm_enabled=False)
    client = _make_client(monkeypatch, root, user_id='alice', dispatcher=disp)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_question', 'project_id': 'p'},
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['send_attempted'] is False
    assert payload['degraded_reason'] == 'fcm_disabled'
    assert disp.calls == []  # dispatcher never invoked when FCM disabled
