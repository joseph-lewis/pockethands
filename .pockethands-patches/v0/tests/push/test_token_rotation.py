"""Token-rotation tests for `openhands.server.push.routes` (T-FCM-S17).

PRD: `.ralph/prd.md` §1 (the direct-fan-out leg sends one push per token)
and §2.3 (per-user isolation — tokens are scoped to the JWT `sub`).

This file pins the invariant the tracker spells out for T-FCM-S17:

> Register token_v1 for user A, then register token_v2 for the same user.
> Assert: user A's lookup returns both tokens (FCM rotates the token
> periodically — multiple devices per user is supported). Old `token_v1`
> is NOT deleted just because a new one was registered.

That is, registering a *new* token (different `fcm_token` string) for a
user that already has a row MUST insert a second row, not overwrite the
first. The dispatcher's direct-send leg
(`PushDispatcher._list_tokens_for_user`) then fans the push out to every
token the user owns — which is the cold-start path PRD §1 calls out.

T-FCM-S9 already pins idempotent re-registration of the *same* token
(no duplicate row). This file is the complementary "different token,
same user" path. T-FCM-S18 covers explicit unregister (cleanup on
sign-out). Per-user isolation is in T-FCM-S10. We stay narrowly scoped
to rotation/coexistence here.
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
    engine = make_engine(str(tmp_path / 'push-rotation.db'))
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
    """Mirror the dispatcher's `_list_tokens_for_user` query exactly.

    `PushDispatcher._list_tokens_for_user` runs
    `select(DeviceToken.fcm_token).where(DeviceToken.user_id == user_id)`
    against the same engine — using the same shape here lets the test
    assert what the production fan-out leg would actually see.
    """
    with session_factory() as session:
        stmt = select(DeviceToken.fcm_token).where(
            DeviceToken.user_id == user_id
        )
        return list(session.scalars(stmt).all())


# --------------------------------------------------------------------------
# Rotation: two different tokens for the same user coexist
# --------------------------------------------------------------------------


def test_registering_second_token_keeps_first(tmp_path, monkeypatch):
    """Register token_v1 then token_v2 for user A → both rows persist.

    This is the core T-FCM-S17 contract. The first registration inserts
    one row; the second registration inserts a SECOND row (different
    `fcm_token` string ⇒ no upsert match) and MUST NOT delete or
    overwrite the first. Both endpoints return 200 OK.
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    first = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-v1', 'platform': 'android'},
    )
    assert first.status_code == 200
    assert first.json() == {'ok': True}

    after_first = _rows_for(session_factory, 'user-a')
    assert len(after_first) == 1
    v1_id = after_first[0].id
    v1_created_at = after_first[0].created_at

    second = client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-v2', 'platform': 'android'},
    )
    assert second.status_code == 200
    assert second.json() == {'ok': True}

    after_second = _rows_for(session_factory, 'user-a')
    assert len(after_second) == 2, (
        'second registration overwrote the first — token rotation must '
        'keep multiple devices per user (PRD §1 direct-fan-out)'
    )

    # The original `token_v1` row is intact: same id, same created_at.
    v1_row = next(
        (r for r in after_second if r.fcm_token == 'fcm-token-v1'),
        None,
    )
    assert v1_row is not None, 'token_v1 row was deleted'
    assert v1_row.id == v1_id
    assert v1_row.created_at == v1_created_at
    assert v1_row.user_id == 'user-a'

    # And the new `token_v2` row is its own distinct id.
    v2_row = next(
        (r for r in after_second if r.fcm_token == 'fcm-token-v2'),
        None,
    )
    assert v2_row is not None, 'token_v2 row was not inserted'
    assert v2_row.id != v1_id
    assert v2_row.user_id == 'user-a'


def test_user_lookup_returns_both_tokens(tmp_path, monkeypatch):
    """The dispatcher's direct-fan-out lookup MUST see every token.

    `PushDispatcher._list_tokens_for_user` runs
    `select(DeviceToken.fcm_token).where(DeviceToken.user_id == user_id)`.
    After registering two tokens for the same user, that query MUST
    return BOTH, otherwise the direct-fan-out leg only sends to one
    device and the other phone silently misses every push.
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-v1', 'platform': 'android'},
    ).status_code == 200
    assert client.post(
        '/api/v1/push/device-tokens',
        json={'token': 'fcm-token-v2', 'platform': 'ios'},
    ).status_code == 200

    tokens = _tokens_for(session_factory, 'user-a')
    assert sorted(tokens) == ['fcm-token-v1', 'fcm-token-v2']


def test_three_tokens_all_coexist(tmp_path, monkeypatch):
    """Three rotations still keep every prior token row.

    Real devices may rotate their FCM token multiple times before the
    client gets a chance to unregister stale ones; the server MUST keep
    every registered token until an explicit unregister (T-FCM-S18).
    """
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, user_id='user-a')

    for token in ('fcm-token-v1', 'fcm-token-v2', 'fcm-token-v3'):
        resp = client.post(
            '/api/v1/push/device-tokens',
            json={'token': token, 'platform': 'android'},
        )
        assert resp.status_code == 200

    tokens = _tokens_for(session_factory, 'user-a')
    assert sorted(tokens) == [
        'fcm-token-v1',
        'fcm-token-v2',
        'fcm-token-v3',
    ]


def test_rotation_does_not_leak_across_users(tmp_path, monkeypatch):
    """Rotating user A's tokens must not insert anything under user B.

    Token rotation is a per-user concern; the second-register code path
    runs the same `WHERE user_id = :sub` filter as every other query
    (PRD §2.3), so user B's partition stays empty no matter how many
    devices user A registers.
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
    assert _tokens_for(session_factory, 'user-b') == []
