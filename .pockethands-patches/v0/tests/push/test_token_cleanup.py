"""Token-cleanup tests for `openhands.server.push.routes` (T-FCM-S18).

PRD: `.ralph/prd.md` §2.1 (the two `/api/v1/push/device-tokens` endpoints)
and §2.3 (per-user isolation — `user_id` from JWT `sub` only). The Flutter
client POSTs ``{token: <same>, unregister: true}`` on sign-out so the
server stops fanning pushes out to a device the user no longer owns.

This file pins the invariant the tracker spells out for T-FCM-S18:

> Register a token, then POST with `{token: <same>, unregister: true}`.
> Assert row is deleted.

T-FCM-S9 covers register / idempotent re-register; T-FCM-S17 covers
multi-token coexistence (rotation); T-FCM-S10 covers the cross-user
isolation gate (including the unregister-someone-else's-token branch).
This file stays narrowly scoped to the single-user cleanup happy path:
the row must be physically removed from the DB so the dispatcher's
`_list_tokens_for_user` query stops returning it.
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
    """Build a fresh SQLite-backed session factory rooted in `tmp_path`.

    Real file (not `:memory:`) so the schema is visible across the
    multiple sessions the router opens per request via `asyncio.to_thread`.
    """
    engine = make_engine(str(tmp_path / 'push-cleanup.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    session_factory,
    *,
    user_id: str = 'user-a',
) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(push_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(push_routes.push_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _rows_for(session_factory, user_id: str) -> list[DeviceToken]:
    with session_factory() as session:
        stmt = select(DeviceToken).where(DeviceToken.user_id == user_id)
        return list(session.scalars(stmt).all())


def _tokens_for(session_factory, user_id: str) -> list[str]:
    """Mirror `PushDispatcher._list_tokens_for_user` exactly.

    The dispatcher's direct-fan-out leg runs
    `select(DeviceToken.fcm_token).where(DeviceToken.user_id == user_id)`;
    using the same query here lets the test prove what the production
    fan-out path would actually see after cleanup.
    """
    with session_factory() as session:
        stmt = select(DeviceToken.fcm_token).where(
            DeviceToken.user_id == user_id
        )
        return list(session.scalars(stmt).all())


# --------------------------------------------------------------------------
# Cleanup happy path — register then unregister deletes the row
# --------------------------------------------------------------------------


def test_unregister_deletes_the_row(tmp_path, monkeypatch):
    """Register then `unregister=true` → 200 OK + row physically gone.

    Core T-FCM-S18 contract: after a successful unregister, the
    `(user_id, fcm_token)` row MUST no longer exist in the DB so the
    dispatcher stops sending to that device.
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    register = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-cleanup', 'platform': 'android'},
    )
    assert register.status_code == 200
    assert register.json() == {'ok': True}
    assert len(_rows_for(session_factory, 'user-a')) == 1

    unregister = client.post(
        '/api/v1/push/device-tokens',
        json={
            'token': 'fcm-token-cleanup',
            'platform': 'android',
            'unregister': True,
        },
    )
    assert unregister.status_code == 200
    assert unregister.json() == {'ok': True}

    assert _rows_for(session_factory, 'user-a') == [], (
        'unregister must physically delete the row so the dispatcher '
        "stops fanning pushes out to a device the user no longer owns"
    )
    assert _tokens_for(session_factory, 'user-a') == []


def test_unregister_unknown_token_returns_404(tmp_path, monkeypatch):
    """`unregister=true` against a never-registered token → 404.

    The routes contract (`_delete_for_user` returning False) maps a miss
    to 404 so the Flutter client can distinguish "row was deleted" from
    "nothing to delete" (it logs the latter and moves on rather than
    treating it as a real cleanup failure).
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    resp = client.post(
        '/api/v1/push/device-tokens',
        json={
            'token': 'fcm-token-never-seen',
            'platform': 'android',
            'unregister': True,
        },
    )

    assert resp.status_code == 404
    assert _rows_for(session_factory, 'user-a') == []


def test_unregister_is_scoped_to_one_token(tmp_path, monkeypatch):
    """Unregister token_v1 → token_v2 stays, register/lookup unaffected.

    Cleanup must be surgical: removing one device's token must NOT touch
    the user's other registered tokens (T-FCM-S17 keeps both rows alive
    during rotation; this test pins the complementary "only the named
    token is deleted" half).
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    for token in ('fcm-token-v1', 'fcm-token-v2'):
        assert client.post(
            '/api/v1/push/device-tokens',
            json={'token': token, 'platform': 'android'},
        ).status_code == 200

    assert sorted(_tokens_for(session_factory, 'user-a')) == [
        'fcm-token-v1',
        'fcm-token-v2',
    ]

    unregister = client.post(
        '/api/v1/push/device-tokens',
        json={
            'token': 'fcm-token-v1',
            'platform': 'android',
            'unregister': True,
        },
    )
    assert unregister.status_code == 200
    assert unregister.json() == {'ok': True}

    assert _tokens_for(session_factory, 'user-a') == ['fcm-token-v2']


def test_unregister_then_register_creates_a_fresh_row(tmp_path, monkeypatch):
    """After unregister, re-registering the same token inserts a new row.

    Sanity: the unregister path is a real delete, not a soft-delete /
    tombstone. A subsequent register of the same `(user_id, token)` pair
    therefore hits the insert branch (new primary key) — not the upsert
    branch — which is the only way the user can re-enroll the device
    cleanly after sign-out / sign-in.
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-recycle', 'platform': 'android'},
    ).status_code == 200

    first_rows = _rows_for(session_factory, 'user-a')
    assert len(first_rows) == 1
    original_id = first_rows[0].id

    assert client.post(
        '/api/v1/push/device-tokens',
        json={
            'token': 'fcm-token-recycle',
            'platform': 'android',
            'unregister': True,
        },
    ).status_code == 200
    assert _rows_for(session_factory, 'user-a') == []

    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-recycle', 'platform': 'ios'},
    ).status_code == 200

    after_recycle = _rows_for(session_factory, 'user-a')
    assert len(after_recycle) == 1
    assert after_recycle[0].fcm_token == 'fcm-token-recycle'
    assert after_recycle[0].platform == 'ios'
    assert after_recycle[0].id != original_id, (
        'unregister must be a hard delete — the re-registered token '
        'should land on a brand-new primary key, not the original row'
    )
