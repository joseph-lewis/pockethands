"""Launch endpoint `ralph:start` permission gate — the §7 #4 authorization
contract (Remote Autopilot Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.4 invariant 5
("Respect the same `ralph:start` permission gate the JWT path enforces
(`require_ralph_permission`) for the resolved `user_id`") and §7 security
checklist #4 ("`ralph:start` permission gate enforced for the resolved user").

This module pins:

A. **Missing permission → 403** — a bound key→user identity that is NOT on the
   Ralph allow-list cannot launch; the 403 detail names the `ralph:start`
   permission so the client can surface "not on the Ralph allow-list".
B. **Allow-listed user passes the gate** — the resolved identity, once on the
   allow-list, sails past the gate and reaches the (real) mint/spawn.
C. **The gate runs BEFORE the mint** — a forbidden caller is a 403 even with no
   signing secret present, proving the cheap identity check short-circuits
   before the (expensive) credential machinery (never a 503/501 for a
   non-allow-listed user).
D. **The gate uses the `gck_` key→user binding identity ONLY** — the JWT
   identity present on the request never satisfies (or defeats) the gate; only
   the KEY's bound user is checked (PRD §3.4 invariant 1 + 5 compose).

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a
real SQLite session factory, the REAL `_launch_loop` (not monkeypatched — the
gate lives inside it, before the mint). The allow-list is driven through the
`RALPH_ALLOWED_GITHUB_LOGINS` env (read fresh on every check). A bound id like
`github:42229769` sanitises to `github-42229769` for allow-list matching.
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
# Fixtures / helpers (mirrors test_notify_launch_skeleton.py)
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-perm.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              key_id: Optional[str] = None) -> None:
    """Insert an AgentApiKey (a `gck_` CLI key) bound to `user_id`."""
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=key_id or f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=None,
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
# A. Missing permission → 403, detail names `ralph:start`
# ==========================================================================


def test_non_allow_listed_user_is_403(tmp_path, monkeypatch):
    """A valid `gck_` key whose bound user is NOT on the Ralph allow-list is a
    403 — the `ralph:start` gate (§7 #4) rejects the resolved identity even
    though auth + schema both pass."""
    # No allow-list override → the default (`joseph-lewis`) — so `github:owner`
    # is definitively NOT allowed. A signing secret is present so a 403 proves
    # the GATE rejected (not a mint failure).
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 403
    assert 'ralph:start' in resp.json()['detail']


# ==========================================================================
# B. Allow-listed user passes the gate (reaches the real mint + spawn → 202)
# ==========================================================================


def test_allow_listed_user_passes_gate(tmp_path, monkeypatch):
    """Once the bound identity is on the allow-list, the `ralph:start` gate
    passes and the request reaches the (real) mint + the (T3) spawn seam,
    yielding a `202`. The point is: NOT a 403."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    # `github:42229769` sanitises to `github-42229769` for allow-list matching.
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-42229769')

    async def _fake_spawn(**kwargs):  # noqa: ARG001
        return {'loop_id': 'loop-ok', 'status': 'running'}

    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', _fake_spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code != 403
    assert resp.status_code == 202


# ==========================================================================
# C. The gate runs BEFORE the mint (403 even with no signing secret)
# ==========================================================================


def test_permission_gate_runs_before_mint(tmp_path, monkeypatch):
    """A non-allow-listed caller is a 403 even when NO signing secret is set —
    proving the cheap `ralph:start` identity check short-circuits BEFORE the
    (expensive) OH-JWT mint. If the gate ran after the mint this would be a
    `503 mint_unavailable` instead."""
    # No signing secret → the mint would 503 if it were ever reached.
    monkeypatch.delenv('OPENHANDS_JWT_SECRET', raising=False)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 403
    assert resp.json()['detail'] != 'mint_unavailable'


# ==========================================================================
# D. The gate checks the `gck_` key→user binding identity ONLY
# ==========================================================================


def test_gate_uses_key_binding_not_jwt_identity(tmp_path, monkeypatch):
    """The gated identity is the KEY's bound user, never the request's JWT
    identity. Allow-listing the KEY's user (but NOT the JWT user) passes the
    gate — proving the key binding is what `ralph:start` is checked against
    (PRD §3.4 invariant 1 + 5 compose)."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    # Allow-list ONLY the key's bound user (sanitised), NOT the JWT identity. A
    # canonical numeric id so, once the gate passes, the mint SUCCEEDS and we
    # reach the spawn seam (proving the gate let it through).
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-55501')

    async def _fake_spawn(**kwargs):  # noqa: ARG001
        return {'loop_id': 'loop-ok', 'status': 'running'}

    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', _fake_spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:55501', 'gck_launchaaaa')
    # The request's JWT identity is a DIFFERENT, non-allow-listed user.
    client = _make_client(monkeypatch, session_factory, {'id': 'github:someone-else'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    # Gate passed on the KEY's identity → reaches the spawn seam (202), not 403.
    assert resp.status_code == 202


def test_allow_listing_jwt_identity_does_not_satisfy_gate(tmp_path, monkeypatch):
    """Conversely, allow-listing the JWT identity while the KEY's bound user is
    absent is STILL a 403 — the JWT identity cannot smuggle a forbidden key past
    the `ralph:start` gate."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    # Allow-list ONLY the JWT identity — NOT the key's bound user.
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-someone-else')
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:keyowner', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:someone-else'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 403
    assert 'ralph:start' in resp.json()['detail']
