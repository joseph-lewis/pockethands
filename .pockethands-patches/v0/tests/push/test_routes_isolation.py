"""Per-user isolation tests for `openhands.server.push.routes` (T-FCM-S10).

PRD: `.ralph/prd.md` §2.3 — the highest-priority correctness invariant.
The two `/api/v1/push/device-tokens` endpoints MUST:

- Read `user_id` from the JWT `sub` claim ONLY (never from the body).
- Refuse to let user A see, modify, or delete user B's device-token row.
- Refuse to let user A claim a token that already belongs to user B.

This file is the T-A1-style audit gate. It drives the router through
FastAPI's `TestClient` with a fake `get_user_auth` whose returned
identity is swapped between requests, then asserts the SQLite store
remains partitioned along `user_id`. No Firebase, no real JWT minting.

T-FCM-S9 covers the single-user happy path + 401 handling; this file
stays narrowly scoped to the two-user case.
"""
from __future__ import annotations

from pathlib import Path

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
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
    """Build a SQLite-backed session factory rooted in `tmp_path`.

    Real file (not `:memory:`) so the schema is visible across the
    multiple sessions the router opens per request via `asyncio.to_thread`.
    """
    engine = make_engine(str(tmp_path / 'push-isolation.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    session_factory,
    current_user: dict,
) -> TestClient:
    """Mount `push_router` on a fresh app; identity is read from `current_user`.

    `current_user` is a one-key dict (e.g. `{"id": "user-a"}`) that the
    test mutates between requests to swap the active caller — the fake
    `get_user_auth` reads from the dict at request time, so flipping the
    value before a call changes the JWT identity for the next request
    without rebuilding the client or the dependency overrides.
    """
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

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


def _rows_for(session_factory, user_id: str) -> list[DeviceToken]:
    with session_factory() as session:
        stmt = select(DeviceToken).where(DeviceToken.user_id == user_id)
        return list(session.scalars(stmt).all())


# --------------------------------------------------------------------------
# Isolation gate — two callers, one store
# --------------------------------------------------------------------------


def test_each_users_lookup_sees_only_their_own_token(
    tmp_path, monkeypatch
):
    """A registers token_A, B registers token_B → each store partition is
    scoped strictly to that user. Neither row leaks into the other's view.

    This is the core invariant from PRD §2.3: the SQL queries the router
    uses to look up tokens MUST filter on `user_id = :sub`, so user A's
    `WHERE user_id = 'user-a'` lookup never returns user B's row, and
    vice versa.
    """
    session_factory = _make_session_factory(tmp_path)
    current_user = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, current_user)

    # User A registers token_A.
    current_user['id'] = 'user-a'
    resp_a = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-A', 'platform': 'android'},
    )
    assert resp_a.status_code == 200

    # User B (different JWT sub) registers token_B.
    current_user['id'] = 'user-b'
    resp_b = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-B', 'platform': 'ios'},
    )
    assert resp_b.status_code == 200

    # Two distinct rows in the store — one per user.
    all_rows = _rows(session_factory)
    assert len(all_rows) == 2

    a_rows = _rows_for(session_factory, 'user-a')
    assert len(a_rows) == 1
    assert a_rows[0].fcm_token == 'token-A'
    assert a_rows[0].platform == 'android'

    b_rows = _rows_for(session_factory, 'user-b')
    assert len(b_rows) == 1
    assert b_rows[0].fcm_token == 'token-B'
    assert b_rows[0].platform == 'ios'


def test_user_a_cannot_unregister_user_b_token(tmp_path, monkeypatch):
    """A's unregister with B's token MUST NOT delete or disclose B's row.

    Per PRD §2.3 and the router contract documented in
    `register_device_token`, a token registered to a DIFFERENT user is
    opaque to the caller — the `WHERE user_id = :sub` filter sees nothing
    and the response is the same `404 not registered` the caller would
    get for a token they never owned. No leak about whether the row
    exists in some other user's name.
    """
    session_factory = _make_session_factory(tmp_path)
    current_user = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, current_user)

    # Seed: A registers token_A, B registers token_B.
    current_user['id'] = 'user-a'
    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-A', 'platform': 'android'},
    ).status_code == 200

    current_user['id'] = 'user-b'
    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-B', 'platform': 'ios'},
    ).status_code == 200

    # A attempts to unregister B's token — must NOT succeed AND must NOT
    # leak whether token-B exists by returning a status distinct from the
    # one A would see for a completely unknown token.
    current_user['id'] = 'user-a'
    leak_resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-B', 'unregister': True},
    )
    bogus_resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-never-existed', 'unregister': True},
    )
    assert leak_resp.status_code == bogus_resp.status_code
    assert leak_resp.status_code in (404, 200)

    # B's row is intact — A's call did NOT delete it.
    b_rows = _rows_for(session_factory, 'user-b')
    assert len(b_rows) == 1
    assert b_rows[0].fcm_token == 'token-B'

    # And the cross-user store still holds exactly two rows.
    assert len(_rows(session_factory)) == 2


def test_user_a_cannot_claim_user_b_token_via_reregister(
    tmp_path, monkeypatch
):
    """A re-registering B's token MUST NOT capture B's row.

    Per PRD §2.3 the router refuses a Bearer-for-A POST that would let A
    claim B's existing device row. The router translates the UNIQUE
    `fcm_token` collision into a 409 Conflict instead of silently
    overwriting the `user_id` column.
    """
    session_factory = _make_session_factory(tmp_path)
    current_user = {'id': 'user-b'}
    client = _make_client(monkeypatch, session_factory, current_user)

    # B registers token_B first.
    current_user['id'] = 'user-b'
    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-B', 'platform': 'ios'},
    ).status_code == 200

    # A then tries to register the same token under their own JWT.
    current_user['id'] = 'user-a'
    capture_resp = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'token-B', 'platform': 'android'},
    )
    assert capture_resp.status_code == 409

    # B's row is unchanged — same owner, same platform.
    b_rows = _rows_for(session_factory, 'user-b')
    assert len(b_rows) == 1
    assert b_rows[0].user_id == 'user-b'
    assert b_rows[0].platform == 'ios'

    # And no shadow row was inserted under A.
    a_rows = _rows_for(session_factory, 'user-a')
    assert a_rows == []


def test_body_user_id_field_is_rejected_not_honored(tmp_path, monkeypatch):
    """Smuggling a `user_id` body field MUST be refused (PRD §2.3).

    The Pydantic request schema is `extra="forbid"` so an attacker cannot
    POST `{"token": ..., "platform": ..., "user_id": "victim"}` to
    impersonate another user. FastAPI surfaces the rejected body as a
    422 Unprocessable Entity — the request never reaches the handler.
    """
    session_factory = _make_session_factory(tmp_path)
    current_user = {'id': 'attacker'}
    client = _make_client(monkeypatch, session_factory, current_user)

    resp = client.post(
        '/api/v1/push/device-tokens',
        json={
            'token': 'token-evil',
            'platform': 'android',
            'user_id': 'victim',
        },
    )
    assert resp.status_code == 422
    assert _rows(session_factory) == []
