"""Endpoint tests for `openhands.server.push.routes` (T-FCM-S9).

PRD: `.ralph/prd.md` §2.1 (the two `/api/v1/push/device-tokens` endpoints)
and §2.3 (per-user isolation — `user_id` from JWT `sub` only).

Covers the acceptance criteria from T-FCM-S9:

1. Register a token via POST → 200 ok + row in DB.
2. Re-register the same token → 200 ok + the same row updated (no dup).
3. JWT missing → 401.
4. JWT invalid → 401.

The cross-user isolation gate (T-FCM-S10), the dispatcher fan-out tests
(T-FCM-S11..S15) and the token-rotation/cleanup tests (T-FCM-S17/S18)
each get their own file; this one stays narrowly scoped to register +
auth behaviour for the single-user happy path.

The router is exercised through FastAPI's `TestClient` with both
`get_user_auth` (monkeypatched on the routes module) and the
`get_session_factory` dependency override pointing at a per-test
in-memory SQLite engine — no Firebase, no real JWT minting, no disk.
"""
from __future__ import annotations

from pathlib import Path

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import select  # noqa: E402

from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    DeviceToken,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_session_factory(tmp_path: Path):
    """Build a fresh SQLite-backed session factory rooted in `tmp_path`.

    Using a real file (not `:memory:`) keeps the schema visible across the
    multiple sessions the router opens per request via `asyncio.to_thread`,
    without pulling in a shared StaticPool fixture just for these tests.
    """
    engine = make_engine(str(tmp_path / 'push-test.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    session_factory,
    *,
    user_id: str | None = 'joseph-lewis',
    raise_on_get_user_auth: bool = False,
) -> TestClient:
    """Mount `push_router` on a fresh app with deps overridden for tests.

    `user_id=None` simulates an authenticated-looking request whose JWT
    has no `sub` claim (a "missing identity" — see PRD §2.3 — surfaces as
    401 inside `_require_user_id`).

    `raise_on_get_user_auth=True` simulates the production code path where
    an invalid / expired JWT causes `get_user_auth` itself to raise a 401
    before any handler runs. Both modes converge on HTTP 401 but exercise
    different branches of the auth wiring.
    """
    if raise_on_get_user_auth:
        async def _fake_get_user_auth(request):  # noqa: ARG001
            raise HTTPException(
                status.HTTP_401_UNAUTHORIZED, 'invalid token'
            )
    else:
        async def _fake_get_user_auth(request):  # noqa: ARG001
            return _FakeUserAuth(user_id)

    monkeypatch.setattr(push_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(push_routes.push_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _rows(session_factory) -> list[DeviceToken]:
    with session_factory() as session:
        return list(session.scalars(select(DeviceToken)).all())


# --------------------------------------------------------------------------
# Happy path — register + idempotent re-register
# --------------------------------------------------------------------------


def test_register_token_persists_row(tmp_path, monkeypatch):
    """POST with a fresh token inserts exactly one row for the caller."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-aaa', 'platform': 'android'},
    )

    assert resp.status_code == 200
    assert resp.json() == {'ok': True}

    rows = _rows(session_factory)
    assert len(rows) == 1
    row = rows[0]
    assert row.user_id == 'joseph-lewis'
    assert row.fcm_token == 'fcm-token-aaa'
    assert row.platform == 'android'
    assert row.created_at is not None
    assert row.last_seen_at is not None


def test_reregister_same_token_updates_no_dup(tmp_path, monkeypatch):
    """Re-registering the same (user, token) refreshes the row in place.

    Acceptance: 200 OK + the row's `id` and `created_at` are unchanged
    (no insert), the `platform` reflects the new value, and `last_seen_at`
    is at least as recent as the original.
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory)

    first = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-bbb', 'platform': 'android'},
    )
    assert first.status_code == 200

    rows = _rows(session_factory)
    assert len(rows) == 1
    original_id = rows[0].id
    original_created_at = rows[0].created_at
    original_last_seen = rows[0].last_seen_at

    # Re-register the same token, this time claiming the iOS platform —
    # the row should be updated in place, not duplicated.
    second = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-bbb', 'platform': 'ios'},
    )
    assert second.status_code == 200
    assert second.json() == {'ok': True}

    rows = _rows(session_factory)
    assert len(rows) == 1, 'duplicate row inserted on re-register'
    updated = rows[0]
    assert updated.id == original_id
    assert updated.fcm_token == 'fcm-token-bbb'
    assert updated.platform == 'ios'
    assert updated.created_at == original_created_at
    assert updated.last_seen_at >= original_last_seen


# --------------------------------------------------------------------------
# Auth gate — 401 on missing / invalid JWT
# --------------------------------------------------------------------------


def test_missing_jwt_returns_401(tmp_path, monkeypatch):
    """No identity on the request → 401 and no DB row inserted."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id=None)

    resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-ccc', 'platform': 'android'},
    )

    assert resp.status_code == 401
    assert _rows(session_factory) == []


def test_invalid_jwt_returns_401(tmp_path, monkeypatch):
    """`get_user_auth` raising 401 propagates without touching the DB."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(
        monkeypatch, session_factory, raise_on_get_user_auth=True
    )

    resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-ddd', 'platform': 'android'},
    )

    assert resp.status_code == 401
    assert _rows(session_factory) == []
