"""D1.4 tests: "Mine now" endpoint + should_mine_on_idle truth table (PRD §1.4).

Tests for:
  1. The POST /api/v1/admin/knowledge-health/mine-now endpoint
     - User-scoped: JWT required, returns 401 if missing
     - Isolation: user A's JWT can never mine user B's container
     - Success case: calls mine_user_now and returns structured result
  2. should_mine_on_idle truth table (pure function tests)
"""
from __future__ import annotations

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.knowledge_health import router as router_module  # noqa: E402
from openhands.server.mcp_catalog.per_user_mining import (  # noqa: E402
    MineOutcome,
    should_mine_on_idle,
)

# ─── Test should_mine_on_idle truth table ──────────────────────────────────

def test_should_mine_on_idle_active_session_never_mines():
    """With session_active=True, never mine regardless of age."""
    # Fresh store
    assert should_mine_on_idle(age_hours=1.0, session_active=True) is False
    # Stale store
    assert should_mine_on_idle(age_hours=48.0, session_active=True) is False
    # Unknown age
    assert should_mine_on_idle(age_hours=None, session_active=True) is False

def test_should_mine_on_idle_inactive_unknown_age_mines():
    """With session_active=False and age_hours=None, always mine (unknown age)."""
    assert should_mine_on_idle(age_hours=None, session_active=False) is True

def test_should_mine_on_idle_inactive_fresh_store_no_mine():
    """With session_active=False but store fresh (< stale_after_hours), no mine."""
    assert (
        should_mine_on_idle(
            age_hours=12.0, session_active=False, stale_after_hours=24.0
        )
        is False
    )

def test_should_mine_on_idle_inactive_stale_store_mines():
    """With session_active=False and store stale (>= stale_after_hours), mine."""
    assert (
        should_mine_on_idle(
            age_hours=24.0, session_active=False, stale_after_hours=24.0
        )
        is True
    )
    assert (
        should_mine_on_idle(
            age_hours=48.0, session_active=False, stale_after_hours=24.0
        )
        is True
    )

def test_should_mine_on_idle_boundary_exactly_stale():
    """At the boundary age == stale_after_hours, mine."""
    assert (
        should_mine_on_idle(
            age_hours=24.0, session_active=False, stale_after_hours=24.0
        )
        is True
    )

# ─── Test mine-now endpoint ────────────────────────────────────────────────

class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid

def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.knowledge_health_router)
    return app

def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)

def _make_fake_mine_now(outcomes_by_user: dict[str, MineOutcome]):
    """Factory to create a fake mine_user_now that returns different outcomes per user."""
    def fake_mine(user_safe_id: object, **kwargs):  # type: ignore[no-untyped-def]
        from openhands.server.mcp_catalog.per_user_mining import MineResult
        outcome = outcomes_by_user.get(
            str(user_safe_id), MineOutcome.MINE_FAILED
        )
        return MineResult(
            outcome=outcome,
            user_safe_id=str(user_safe_id) if user_safe_id else None,
            container=(
                f'oh-mcp-mempalace-{user_safe_id}'
                if user_safe_id
                else None
            ),
            detail='test mine',
        )
    return fake_mine

def test_mine_now_requires_jwt(monkeypatch: pytest.MonkeyPatch) -> None:
    """Missing/invalid JWT returns 401."""
    _patch_user_auth(monkeypatch, user_id=None)
    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 401

def test_mine_now_successful_mine(monkeypatch: pytest.MonkeyPatch) -> None:
    """Successful mine returns 200 with outcome=mined."""
    user_id = 'github:42229769'
    user_safe_id = 'github-42229769'
    _patch_user_auth(monkeypatch, user_id=user_id)

    fake_mine = _make_fake_mine_now({user_safe_id: MineOutcome.MINED})
    monkeypatch.setattr(router_module, 'mine_user_now', fake_mine)

    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 200
    data = response.json()
    assert data['outcome'] == 'mined'
    assert data['user_safe_id'] == user_safe_id
    assert data['container'] == f'oh-mcp-mempalace-{user_safe_id}'

def test_mine_now_container_not_running(monkeypatch: pytest.MonkeyPatch) -> None:
    """When container not running, returns outcome=container_not_running."""
    user_id = 'github:42229769'
    user_safe_id = 'github-42229769'
    _patch_user_auth(monkeypatch, user_id=user_id)

    fake_mine = _make_fake_mine_now(
        {user_safe_id: MineOutcome.CONTAINER_NOT_RUNNING}
    )
    monkeypatch.setattr(router_module, 'mine_user_now', fake_mine)

    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 200
    data = response.json()
    assert data['outcome'] == 'container_not_running'
    assert data['user_safe_id'] == user_safe_id

def test_mine_now_isolation_user_a_cannot_mine_user_b(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """User A's JWT never mines user B's container (isolation proof)."""
    user_a_id = 'github:42229769'
    user_a_safe_id = 'github-42229769'
    user_b_safe_id = 'github-99887766'

    # Set up auth to return user A
    _patch_user_auth(monkeypatch, user_id=user_a_id)

    # Track which user was requested to be mined
    mined_user = None

    def tracking_mine(user_safe_id: object, **kwargs):  # type: ignore[no-untyped-def]
        nonlocal mined_user
        mined_user = str(user_safe_id)
        from openhands.server.mcp_catalog.per_user_mining import MineResult
        return MineResult(
            outcome=MineOutcome.MINED,
            user_safe_id=str(user_safe_id),
            container=f'oh-mcp-mempalace-{user_safe_id}',
            detail='',
        )

    monkeypatch.setattr(router_module, 'mine_user_now', tracking_mine)

    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 200
    data = response.json()

    # Verify that ONLY user A was requested to be mined, never user B
    assert mined_user == user_a_safe_id
    assert mined_user != user_b_safe_id
    assert data['user_safe_id'] == user_a_safe_id

def test_mine_now_normalizes_colon_to_dash(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """User ID with colon (github:id) is normalized to dash (github-id)."""
    user_id = 'gitlab:99887766'  # Colon form
    user_safe_id = 'gitlab-99887766'  # Expected dash form

    _patch_user_auth(monkeypatch, user_id=user_id)

    fake_mine = _make_fake_mine_now({user_safe_id: MineOutcome.MINED})
    monkeypatch.setattr(router_module, 'mine_user_now', fake_mine)

    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 200
    data = response.json()
    assert data['user_safe_id'] == user_safe_id

def test_mine_now_mine_failed_result(monkeypatch: pytest.MonkeyPatch) -> None:
    """When mine fails, returns outcome=mine_failed with detail."""
    user_id = 'github:42229769'
    user_safe_id = 'github-42229769'
    _patch_user_auth(monkeypatch, user_id=user_id)

    def failing_mine(user_safe_id: object, **kwargs):  # type: ignore[no-untyped-def]
        from openhands.server.mcp_catalog.per_user_mining import MineResult
        return MineResult(
            outcome=MineOutcome.MINE_FAILED,
            user_safe_id=str(user_safe_id),
            container=f'oh-mcp-mempalace-{user_safe_id}',
            detail='mine command failed: rc=1 err=permission denied',
        )

    monkeypatch.setattr(router_module, 'mine_user_now', failing_mine)

    app = _make_app()
    client = TestClient(app)

    response = client.post('/api/v1/admin/knowledge-health/mine-now')
    assert response.status_code == 200
    data = response.json()
    assert data['outcome'] == 'mine_failed'
    assert 'permission denied' in data['detail']
