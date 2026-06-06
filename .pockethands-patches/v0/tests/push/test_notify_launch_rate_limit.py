"""Launch endpoint rate-limit — the §7 #3 anti-abuse contract (Remote Autopilot
Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.4 invariant 4
("Rate-limit launches: max N launches per key per window … a leaked key cannot
spin up unbounded server loops. Suggested: 10 launches / 10 min / key.
Over-limit → 429") and §7 security checklist #3 ("Rate-limit per key
(10/10min); over-limit → 429").

This module pins:

A. **Cap + window match the PRD** — 10 launches / 10 min.
B. **Over-limit → 429** — the 11th authenticated launch in the window is a 429,
   and it never reaches the loop-spawn seam.
C. **The limit is per KEY, not per user** — a second key for the SAME user has
   its OWN budget (exhausting key1 never blocks key2).
D. **Cross-key isolation** — exhausting user A's key never touches user B's key.
E. **A bad key (401) never consumes budget** — the rate-limiter only counts
   authenticated launches, so a valid key keeps its full budget after a 401.

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a
real SQLite session factory, a recording seam in place of the loop spawn so a
launch returns 200 (otherwise the real seam returns 501 and the over-limit
test would still hold, but a 200 keeps "what got rate-limited" unambiguous).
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


class _RecordingLaunch:
    """Stand-in for the loop spawn — captures every call so a test can assert
    HOW MANY launches reached the seam (vs were rate-limited before it), and
    returns a 202-ish payload so a non-limited launch is a clean 200."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, *, user_id: str, body, session_factory) -> dict[str, Any]:
        self.calls.append({'user_id': user_id, 'message': body.message})
        return {'loop_id': 'loop-xyz', 'project_id': 'conv-xyz'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-rate.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              revoked: bool = False, key_id: Optional[str] = None) -> None:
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
# A. Cap + window match the PRD ("10 launches / 10 min")
# ==========================================================================


def test_rate_limit_constants_match_prd():
    """The cap is 10 launches per 10-minute (600s) window (PRD §3.4 #4 / §7 #3)."""
    assert notify_routes.LAUNCH_RATE_MAX == 10
    assert notify_routes.LAUNCH_RATE_WINDOW_S == 600.0


# ==========================================================================
# B. Over-limit → 429, and the 11th never reaches the spawn seam
# ==========================================================================


def test_eleventh_launch_in_window_is_429(tmp_path, monkeypatch):
    """The first 10 authenticated launches pass; the 11th in the window → 429
    and never reaches the loop-spawn seam (PRD §3.4 #4 over-limit → 429)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        assert _launch(client, 'gck_launchaaaa', message='go').status_code == 200

    resp = _launch(client, 'gck_launchaaaa', message='one too many')
    assert resp.status_code == 429
    assert resp.json()['detail'] == 'too many launches'
    # Exactly the 10 allowed launches reached the seam — the 429'd one did not.
    assert len(seam.calls) == notify_routes.LAUNCH_RATE_MAX


def test_rate_limit_runs_before_spawn(tmp_path, monkeypatch):
    """Once over budget, EVERY further launch is a 429 with no further seam
    calls — the limiter short-circuits before the (expensive) mint/spawn."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        _launch(client, 'gck_launchaaaa', message='go')
    calls_at_cap = len(seam.calls)

    for _ in range(3):
        assert _launch(client, 'gck_launchaaaa', message='blocked').status_code == 429
    assert len(seam.calls) == calls_at_cap  # no further spawns


# ==========================================================================
# C. Per-KEY budget — a second key for the SAME user is independent
# ==========================================================================


def test_limit_is_per_key_not_per_user(tmp_path, monkeypatch):
    """Exhausting one key's budget never blocks a DIFFERENT key bound to the
    SAME user — the cap binds to the credential, not the user (PRD §3.4 #4
    'per key')."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_keyoneaaaaa', key_id='key-1')
    _seed_key(session_factory, 'github:owner', 'gck_keytwobbbbb', key_id='key-2')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    # Exhaust key 1.
    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        assert _launch(client, 'gck_keyoneaaaaa', message='go').status_code == 200
    assert _launch(client, 'gck_keyoneaaaaa', message='blocked').status_code == 429

    # Key 2 (same user) still has its FULL budget.
    assert _launch(client, 'gck_keytwobbbbb', message='go').status_code == 200


# ==========================================================================
# D. Cross-key/user isolation — one key's flood never starves another's budget
# ==========================================================================


def test_one_keys_flood_does_not_starve_another(tmp_path, monkeypatch):
    """User A exhausting their key never affects user B's key budget."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:alice', 'gck_alicekeyaa', key_id='key-a')
    _seed_key(session_factory, 'github:bob', 'gck_bobkeybbbb', key_id='key-b')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:noise'})

    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        _launch(client, 'gck_alicekeyaa', message='go')
    assert _launch(client, 'gck_alicekeyaa', message='blocked').status_code == 429

    # Bob's key is untouched.
    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        assert _launch(client, 'gck_bobkeybbbb', message='go').status_code == 200


# ==========================================================================
# E. A failed-auth attempt never consumes launch budget
# ==========================================================================


def test_bad_auth_does_not_consume_budget(tmp_path, monkeypatch):
    """An unknown-key 401 is rejected BEFORE the limiter runs, so a valid key
    keeps its full budget afterwards (the limiter only counts authenticated
    launches — a leaked-but-bad token can't pre-burn a victim's budget)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    # A pile of 401s (unknown key) must NOT touch the real key's bucket.
    for _ in range(20):
        assert _launch(client, 'gck_doesnotexist', message='go').status_code == 401

    # The real key still has its full 10-launch budget.
    for _ in range(notify_routes.LAUNCH_RATE_MAX):
        assert _launch(client, 'gck_launchaaaa', message='go').status_code == 200
    assert _launch(client, 'gck_launchaaaa', message='blocked').status_code == 429
