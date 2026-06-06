"""Cross-user isolation matrix for inbound webhooks (Notify Inbound-Webhook PRD).

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §0.4 (hard isolation
invariant: "A webhook secret minted for user A can NEVER cause a push to user
B's devices"), §3.1/§3.2 (the management + inbound surfaces), §7 test #2, §8.3
(acceptance criterion: "Per-user isolation holds (test #2 green)").

This module is the dedicated gate for acceptance criterion §8.3 / §7 test #2.
The management module (`test_inbound_webhooks_management.py`) and the fire
module (`test_inbound_webhooks_fire.py`) each touch one slice of isolation and
explicitly defer the consolidated matrix here. Test #2 has two halves and this
module proves BOTH end to end:

  (a) Push-side — a webhook minted by user A dispatches ONLY to user A. The
      inbound trigger is SECRET-authed (no JWT), so the bound `user_id` comes
      from the webhook ROW, never from the request body and never from whatever
      JWT identity happens to be active. Firing A's webhook while the live JWT
      caller is user B STILL pushes to user A — B can never receive A's push.

  (b) Management-side — user B can neither list, revoke, nor rotate user A's
      webhook; every cross-user access is a clean 404 (never 403/leak), and A's
      webhook (id + secret) survives B's attempts intact.

Pinned invariants:
1. The dispatch `user_id` is the webhook ROW's owner, independent of the active
   JWT identity at fire time (PRD §0.4 invariant 1 / §3.2).
2. With two users each holding a webhook, each secret pushes ONLY to its own
   owner; A's secret on B's URL (or vice-versa) → 401, no dispatch (PRD §0.4).
3. B cannot see A's webhook in `GET /webhooks`; cannot `DELETE` it (404);
   cannot `rotate` it (404) — and none of those touch A's row (PRD §0.4/§3.1).

Mirrors `test_inbound_webhooks_management.py` / `_fire.py` (swappable fake
`get_user_auth`, real SQLite session factory, recording dispatcher). No
Firebase, no real JWT minting.
"""
from __future__ import annotations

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
    InboundWebhook,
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


class _RecordingDispatcher:
    """Spy capturing every `send_for_event`; returns a fixed device count so the
    route's 202 `devices` field is assertable and so we can read back the exact
    `user_id` each fire was bound to."""

    def __init__(self, devices: int = 2) -> None:
        self.calls: list[dict[str, Any]] = []
        self._devices = devices

    @property
    def fcm_enabled(self) -> bool:
        return True

    async def send_for_event(
        self,
        *,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
        data_extra: Optional[dict[str, str]] = None,
    ) -> int:
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
                'data_extra': dict(data_extra or {}),
            }
        )
        return self._devices


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'webhooks-isolation.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(monkeypatch, session_factory, dispatcher, current_user: dict) -> TestClient:
    """Mount `notify_router` with a swappable fake JWT identity + recording
    dispatcher. Mutate `current_user['id']` between requests to swap the active
    JWT caller; the inbound `/hook/{id}` route ignores JWT entirely (secret
    auth), so a fire works whoever — or no one — is the current JWT identity."""
    notify_routes._reset_rate_limit_state()

    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    app.dependency_overrides[push_routes.get_dispatcher] = lambda: dispatcher
    return TestClient(app)


def _create(client: TestClient, label: str, source_label: Optional[str] = None) -> dict:
    body: dict = {'label': label}
    if source_label is not None:
        body['source_label'] = source_label
    resp = client.post('/api/v1/notify/webhooks', json=body)
    assert resp.status_code == 200, resp.text
    return resp.json()


def _fire(client: TestClient, webhook_id: str, secret: str, **body) -> Any:
    return client.post(
        f'/api/v1/notify/hook/{webhook_id}',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


# --------------------------------------------------------------------------
# Invariant 1 — the dispatch is bound to the webhook ROW's owner, never the
# active JWT identity at fire time (PRD §0.4 invariant 1 / §3.2)
# --------------------------------------------------------------------------


def test_fire_pushes_to_row_owner_even_when_jwt_is_another_user(tmp_path, monkeypatch):
    """A's webhook fires to user A even while the live JWT caller is user B.

    The inbound trigger is secret-authed, so the dispatch `user_id` is taken
    from the webhook row (user-a) regardless of which JWT identity is active —
    B can never receive A's push (PRD §0.4)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    current = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current)

    a_hook = _create(client, 'A-Lovable')

    # Swap the active JWT identity to user-b, then fire A's webhook with A's
    # secret. The push MUST still land on user-a's devices.
    current['id'] = 'user-b'
    resp = _fire(client, a_hook['webhook_id'], a_hook['secret'])
    assert resp.status_code == 202, resp.text

    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['user_id'] == 'user-a'  # row owner, not the JWT


def test_fire_pushes_to_row_owner_with_no_jwt_identity(tmp_path, monkeypatch):
    """A's webhook fires to user A even when there is NO JWT identity at all.

    Builders POST to `/hook/{id}` with only the secret (no app session), so the
    fire must succeed and bind to the row owner with `get_user_id()` → None."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    current = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current)

    a_hook = _create(client, 'A-Lovable')

    # No app session behind the builder's POST: drop the JWT identity entirely.
    current['id'] = None
    resp = _fire(client, a_hook['webhook_id'], a_hook['secret'])
    assert resp.status_code == 202, resp.text
    assert dispatcher.calls[0]['user_id'] == 'user-a'


# --------------------------------------------------------------------------
# Invariant 2 — two users, two webhooks: each secret pushes ONLY to its owner;
# a cross-user secret never authenticates and never dispatches (PRD §0.4)
# --------------------------------------------------------------------------


def test_each_secret_pushes_only_to_its_own_owner(tmp_path, monkeypatch):
    """A's secret → user-a only; B's secret → user-b only; cross-fires → 401."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    current = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current)

    a_hook = _create(client, 'A-Lovable')
    current['id'] = 'user-b'
    b_hook = _create(client, 'B-Base44')

    # Each webhook fired with its OWN secret pushes to its OWN owner.
    assert _fire(client, a_hook['webhook_id'], a_hook['secret']).status_code == 202
    assert _fire(client, b_hook['webhook_id'], b_hook['secret']).status_code == 202
    by_hook = {c['conversation_id']: c['user_id'] for c in dispatcher.calls}
    owners = {c['user_id'] for c in dispatcher.calls}
    assert owners == {'user-a', 'user-b'}
    assert len(by_hook) == 2  # two distinct fires, two distinct owners

    # A's secret on B's URL → 401 (hash mismatch); B's secret on A's URL → 401.
    # Neither cross-fire reaches the dispatcher — B never gets A's push and
    # vice-versa (PRD §0.4).
    assert _fire(client, b_hook['webhook_id'], a_hook['secret']).status_code == 401
    assert _fire(client, a_hook['webhook_id'], b_hook['secret']).status_code == 401
    assert len(dispatcher.calls) == 2  # the two cross-fires never dispatched


# --------------------------------------------------------------------------
# Invariant 3 — management isolation: B cannot list / revoke / rotate A's
# webhook, and none of B's attempts mutate A's row (PRD §0.4 / §3.1)
# --------------------------------------------------------------------------


def test_user_b_cannot_list_revoke_or_rotate_user_a_webhook(tmp_path, monkeypatch):
    """Every cross-user management access is a clean 404; A's row is untouched.

    After B fails to revoke + rotate A's webhook, A's ORIGINAL secret must STILL
    fire (proving B's rotate did not change A's hash and B's revoke did not set
    A's `revoked_at`)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    current = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current)

    a_hook = _create(client, 'A-Lovable')
    a_secret = a_hook['secret']
    a_id = a_hook['webhook_id']

    # Switch to user-b.
    current['id'] = 'user-b'

    # B's list never contains A's webhook.
    b_list = client.get('/api/v1/notify/webhooks').json()
    assert all(r['webhook_id'] != a_id for r in b_list)

    # B cannot revoke A's webhook → 404 (same as non-existent, no leak).
    assert client.delete(f'/api/v1/notify/webhooks/{a_id}').status_code == 404

    # B cannot rotate A's webhook → 404.
    assert client.post(f'/api/v1/notify/webhooks/{a_id}/rotate').status_code == 404

    # A's row survived B's attempts intact: still active, secret unchanged.
    with session_factory() as session:
        row = session.get(InboundWebhook, a_id)
        assert row is not None
        assert row.user_id == 'user-a'
        assert row.revoked_at is None  # B's revoke did NOT land

    # A's ORIGINAL secret still fires and still pushes to user-a.
    current['id'] = 'user-a'
    resp = _fire(client, a_id, a_secret)
    assert resp.status_code == 202, resp.text
    assert dispatcher.calls[-1]['user_id'] == 'user-a'


def test_user_b_webhook_invisible_to_user_a(tmp_path, monkeypatch):
    """The isolation is symmetric: A cannot see / revoke / rotate B's webhook."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    current = {'id': 'user-b'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current)

    b_hook = _create(client, 'B-Base44')
    b_id = b_hook['webhook_id']

    current['id'] = 'user-a'
    a_list = client.get('/api/v1/notify/webhooks').json()
    assert all(r['webhook_id'] != b_id for r in a_list)
    assert client.delete(f'/api/v1/notify/webhooks/{b_id}').status_code == 404
    assert client.post(f'/api/v1/notify/webhooks/{b_id}/rotate').status_code == 404

    # B's webhook is still active + listed for B.
    current['id'] = 'user-b'
    b_list = client.get('/api/v1/notify/webhooks').json()
    assert any(r['webhook_id'] == b_id for r in b_list)
