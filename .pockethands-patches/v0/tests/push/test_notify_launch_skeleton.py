"""Launch endpoint skeleton — the §7 #1 isolation contract (Remote Autopilot
Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.2 (the
`POST /api/v1/notify/launch` body schema, `extra="forbid"`, exactly-one-of
`message`/`prd_markdown`), §3.4 invariant 1 ("`user_id` resolves from the
`gck_` key binding ONLY — never the body"), and §7 security checklist #1
("`user_id` from the `gck_` key binding ONLY; `extra="forbid"` on the launch
schema (no smuggled `user_id`)").

This module pins the SKELETON contract that lands this iteration:

A. **Schema is `extra="forbid"`** — a smuggled `user_id` (or the server-forced
   `origin`, or any other unknown key) is a 422 before the handler runs, so the
   body can never inject identity.
B. **Exactly-one-of `message`/`prd_markdown`** — neither or both → 422.
C. **`user_id` comes from the `gck_` key→user binding ONLY** — proven by giving
   the request a JWT identity for a DIFFERENT user and asserting the launch seam
   receives the KEY's user, and that a body `user_id` never reaches it (422).
D. **Auth failures** — missing/unknown/revoked key → 401, and the launch seam is
   never reached.
E. **The spawn is provably not yet wired** — a valid request reaches the
   `_launch_loop` seam, which (until T2/T3) is a clean `501 launch_not_yet_wired`,
   not a 5xx crash.

Mirrors `test_notify_send_no_regression.py` / `test_inbound_webhooks_fire.py`:
a swappable fake `get_user_auth`, a real SQLite session factory, a recording
seam in place of the (not-yet-built) loop spawn. No Firebase, no real JWT.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _RecordingLaunch:
    """Stand-in for the (not-yet-built) loop spawn. Captures the keyword args
    `_launch_loop` is called with — so a test can assert the resolved `user_id`
    is the KEY's user, never the body — and returns a fixed 202-ish payload so
    the route's success shape is assertable without a real spawn."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, *, user_id: str, body, session_factory) -> dict[str, Any]:
        self.calls.append(
            {
                'user_id': user_id,
                'message': body.message,
                'prd_markdown': body.prd_markdown,
                'ide': body.ide,
            }
        )
        return {'loop_id': 'loop-xyz', 'project_id': 'conv-xyz'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-skeleton.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              revoked: bool = False) -> None:
    """Insert an AgentApiKey (a `gck_` CLI key) bound to `user_id`."""
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=now if revoked else None,
            )
        )


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    notify_routes._reset_rate_limit_state()

    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _launch(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


# ==========================================================================
# A. Schema is `extra="forbid"` — no smuggled identity (§7 #1 / §3.4 inv 1)
# ==========================================================================


def test_smuggled_user_id_rejected_422(tmp_path, monkeypatch):
    """A body-supplied `user_id` is a 422 before the handler runs — the launch
    seam never sees it (PRD §7 #1: `extra="forbid"`, no smuggled `user_id`)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', user_id='github:victim',
    )

    assert resp.status_code == 422
    assert seam.calls == []  # never reached the spawn


def test_smuggled_origin_rejected_422(tmp_path, monkeypatch):
    """`origin` is server-forced (PRD §3.2/§3.3) — a client cannot set it; the
    `extra="forbid"` schema makes it a 422."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', origin='ide-launch',
    )

    assert resp.status_code == 422
    assert seam.calls == []


def test_unknown_field_rejected_422(tmp_path, monkeypatch):
    """Any unrecognized top-level key is rejected (extra="forbid")."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', sneaky='value',
    )

    assert resp.status_code == 422
    assert seam.calls == []


# ==========================================================================
# B. Exactly-one-of `message` / `prd_markdown` (PRD §3.2 behaviour 2)
# ==========================================================================


def test_neither_message_nor_prd_rejected_422(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', selected_repository='acme/widgets')

    assert resp.status_code == 422
    assert seam.calls == []


def test_both_message_and_prd_rejected_422(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='do a thing', prd_markdown='# PRD\n- [ ] step',
    )

    assert resp.status_code == 422
    assert seam.calls == []


def test_blank_message_treated_as_absent_422(tmp_path, monkeypatch):
    """`str_strip_whitespace` trims a whitespace-only `message` to "" → it counts
    as absent, so a blank message with no PRD is the neither-case (422)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='   ')

    assert resp.status_code == 422
    assert seam.calls == []


# ==========================================================================
# C. `user_id` is the key→user binding ONLY (PRD §3.4 invariant 1)
# ==========================================================================


def test_user_id_is_key_binding_not_jwt(tmp_path, monkeypatch):
    """The launch seam receives the KEY's bound user — even when a DIFFERENT JWT
    identity is present — proving the body/JWT can't change the owner."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:keyowner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    # JWT identity is a DIFFERENT user — must NOT win.
    client = _make_client(monkeypatch, session_factory, {'id': 'github:someone-else'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing', ide='cursor')

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    assert seam.calls[0]['user_id'] == 'github:keyowner'
    assert seam.calls[0]['message'] == 'build me a thing'
    assert seam.calls[0]['ide'] == 'cursor'


def test_cross_user_keys_never_cross(tmp_path, monkeypatch):
    """Two keys for two users each resolve to their OWN bound user at the seam —
    user A's key can never launch as user B (PRD §3.4 invariant 1)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:alice', 'gck_alicekeyaa')
    _seed_key(session_factory, 'github:bob', 'gck_bobkeybbbb')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:noise'})

    assert _launch(client, 'gck_alicekeyaa', message='alice task').status_code == 200
    assert _launch(client, 'gck_bobkeybbbb', message='bob task').status_code == 200

    owners = [c['user_id'] for c in seam.calls]
    assert owners == ['github:alice', 'github:bob']


# ==========================================================================
# D. Auth failures → 401, seam never reached (PRD §3.2 behaviour 1)
# ==========================================================================


@pytest.mark.parametrize(
    'header',
    [None, '', 'Bearer ', 'Bearer gck_doesnotexist', 'Token gck_launchaaaa'],
    ids=['missing', 'empty', 'no-token', 'unknown-key', 'wrong-scheme'],
)
def test_bad_auth_is_401(tmp_path, monkeypatch, header):
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    headers = {} if header is None else {'Authorization': header}
    resp = client.post('/api/v1/notify/launch',
                       json={'message': 'x'}, headers=headers)

    assert resp.status_code == 401
    assert seam.calls == []


def test_revoked_key_is_401(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa', revoked=True)
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 401
    assert seam.calls == []


# ==========================================================================
# E. Spawn is wired (T3) — valid request reaches the spawn seam → 202
# ==========================================================================


def test_valid_launch_reaches_spawn_seam_202(tmp_path, monkeypatch):
    """With the REAL (unmonkeypatched) `_launch_loop`, a valid authed request
    passes auth + schema, mints the loop OH credential (T2 — secret present),
    resolves the PRD, and reaches the (T3) spawn seam — which here is a recording
    fake so no real supervisor/bash is needed — yielding a clean `202` with the
    PRD §3.2-step-8 projection (loop id + ids + origin + deep link), not a 5xx.

    A signing secret is provided so the mint SUCCEEDS; the mint-unavailable → 503
    path is pinned in `test_loop_oh_jwt_mint.py`. The bound identity is
    allow-listed so the `ralph:start` gate (§7 #4) passes — the
    missing-permission → 403 path is pinned in
    `test_notify_launch_permission.py`."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    # `github:42229769` sanitises to `github-42229769` for allow-list matching.
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-42229769')

    spawn_calls: list[dict[str, Any]] = []

    async def _fake_spawn(**kwargs):
        spawn_calls.append(kwargs)
        return {'loop_id': 'loop-spawned', 'status': 'running'}

    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', _fake_spawn)

    session_factory = _make_session_factory(tmp_path)
    # A canonical numeric id (`github:<digits>`) so the real mint succeeds.
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 202
    body = resp.json()
    assert body['loop_id'] == 'loop-spawned'
    assert body['origin'] == 'ide-launch'
    # PRD §3.1: the loop's project IS its conversation — same server-minted id.
    assert body['project_id'] == body['conversation_id']
    assert body['deep_link'] == f"gocode://conversation/{body['project_id']}"
    # The spawn seam received the bound user + the minted token (never the body).
    assert len(spawn_calls) == 1
    assert spawn_calls[0]['user_id'] == 'github:42229769'
    assert spawn_calls[0]['oh_jwt']
    assert spawn_calls[0]['project_id'] == body['project_id']
