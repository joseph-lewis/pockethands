"""Management-CRUD tests for inbound webhooks (Notify Inbound-Webhook PRD).

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §3.1 (the four JWT-authed
management endpoints), §2 (the `InboundWebhook` model — N webhooks per user,
hashed secret), §8.1 (acceptance: "create MULTIPLE webhooks (≥2), each with its
own URL + secret + label, and revoke any one without affecting the others").

This module is the gate for acceptance criterion §8.1. It drives ONLY the
management surface (create / list / revoke / rotate) — the inbound trigger
(`POST /hook/{id}`) and its dispatcher fan-out are a separate task, so no
`PushDispatcher` is exercised here.

Pinned invariants:
1. Multiplicity — create 3 webhooks for one user → all 3 listed, each with a
   DISTINCT `webhook_id` + URL + secret (PRD §2/§8.1).
2. Independent revoke — revoking one webhook leaves the others active + listed
   (PRD §8.1: "revoke any one without affecting the others").
3. Secret hygiene — the plaintext `secret` is returned exactly once on create
   AND rotate, never appears in `GET /webhooks`, and only its SHA-256 hash is
   persisted (PRD §0.4 invariant 2 / §2).
4. Cap — the 26th active webhook → 409 (PRD §D4).
5. Isolation — user B can neither list, revoke, nor rotate user A's webhook;
   cross-user access is a clean 404 (PRD §0.4 — never leaks existence).
6. `extra="forbid"` — a smuggled `user_id` (or any unknown field) on create
   → 422.

Mirrors `test_notify_routes_isolation.py` (swappable fake `get_user_auth`,
real SQLite session factory). No Firebase, no real JWT minting.
"""
from __future__ import annotations

from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import select  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    InboundWebhook,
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


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'webhooks.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    """Mount `notify_router` with a swappable fake JWT identity.

    `current_user` is a one-key dict the test mutates between requests to swap
    the active JWT caller. No dispatcher override is needed — the management
    endpoints never dispatch.
    """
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


def _create(client: TestClient, label: str, source_label: Optional[str] = None):
    body: dict = {'label': label}
    if source_label is not None:
        body['source_label'] = source_label
    resp = client.post('/api/v1/notify/webhooks', json=body)
    return resp


# --------------------------------------------------------------------------
# Invariant 1 + 2 — multiplicity & independent revoke (PRD §8.1)
# --------------------------------------------------------------------------


def test_create_multiple_webhooks_each_distinct(tmp_path, monkeypatch):
    """Three webhooks for one user → all listed, each a distinct id/url/secret."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    created = []
    for label in ('Lovable', 'Base44', 'Bolt'):
        resp = _create(client, label)
        assert resp.status_code == 200, resp.text
        created.append(resp.json())

    ids = {c['webhook_id'] for c in created}
    urls = {c['url'] for c in created}
    secrets = {c['secret'] for c in created}
    assert len(ids) == 3
    assert len(urls) == 3
    assert len(secrets) == 3
    for c in created:
        assert c['webhook_id'] in c['url']
        assert c['url'].endswith(f"/api/v1/notify/hook/{c['webhook_id']}")
        assert c['secret'].startswith('whsec_')

    listed = client.get('/api/v1/notify/webhooks')
    assert listed.status_code == 200, listed.text
    rows = listed.json()
    assert len(rows) == 3
    assert {r['label'] for r in rows} == {'Lovable', 'Base44', 'Bolt'}
    # The list NEVER carries a secret (PRD §0.4 invariant 2).
    assert all('secret' not in r for r in rows)


def test_revoke_one_webhook_leaves_others(tmp_path, monkeypatch):
    """Revoking one webhook leaves the others active + listed (PRD §8.1)."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    a = _create(client, 'Lovable').json()
    b = _create(client, 'Base44').json()
    c = _create(client, 'Bolt').json()

    revoke = client.delete(f"/api/v1/notify/webhooks/{b['webhook_id']}")
    assert revoke.status_code == 200, revoke.text
    assert revoke.json() == {'ok': True}

    rows = client.get('/api/v1/notify/webhooks').json()
    remaining = {r['webhook_id'] for r in rows}
    assert remaining == {a['webhook_id'], c['webhook_id']}
    assert b['webhook_id'] not in remaining

    # Re-revoking the same (now-revoked) webhook → 404 (idempotent miss).
    again = client.delete(f"/api/v1/notify/webhooks/{b['webhook_id']}")
    assert again.status_code == 404


# --------------------------------------------------------------------------
# Invariant 3 — secret hygiene (PRD §0.4 / §2)
# --------------------------------------------------------------------------


def test_secret_returned_once_and_only_hash_stored(tmp_path, monkeypatch):
    """Plaintext secret appears on create only; the DB holds only its hash."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    created = _create(client, 'Lovable').json()
    secret = created['secret']
    webhook_id = created['webhook_id']

    # The stored row has the hash, never the plaintext.
    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        assert row is not None
        assert row.secret_hash == hash_api_key(secret)
        assert secret not in row.secret_hash

    # The list surface never exposes the secret.
    rows = client.get('/api/v1/notify/webhooks').json()
    assert all('secret' not in r for r in rows)


def test_rotate_returns_new_secret_and_changes_hash(tmp_path, monkeypatch):
    """Rotate hands back a fresh secret once; the stored hash changes; id stable."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    created = _create(client, 'Lovable').json()
    webhook_id = created['webhook_id']
    old_secret = created['secret']

    rotate = client.post(f"/api/v1/notify/webhooks/{webhook_id}/rotate")
    assert rotate.status_code == 200, rotate.text
    new = rotate.json()
    assert new['webhook_id'] == webhook_id  # URL/id unchanged
    assert new['url'] == created['url']
    assert new['secret'] != old_secret
    assert new['secret'].startswith('whsec_')

    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        assert row.secret_hash == hash_api_key(new['secret'])
        assert row.secret_hash != hash_api_key(old_secret)


# --------------------------------------------------------------------------
# Invariant 4 — active-webhook cap (PRD §D4)
# --------------------------------------------------------------------------


def test_cap_enforced_at_25_active(tmp_path, monkeypatch):
    """The 26th active webhook → 409; revoking frees a slot for one more."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    first_id = None
    for i in range(notify_routes.MAX_ACTIVE_WEBHOOKS_PER_USER):
        resp = _create(client, f'hook-{i}')
        assert resp.status_code == 200, resp.text
        if first_id is None:
            first_id = resp.json()['webhook_id']

    over = _create(client, 'one-too-many')
    assert over.status_code == 409, over.text

    # Revoking one frees a slot → next create succeeds.
    assert client.delete(
        f'/api/v1/notify/webhooks/{first_id}'
    ).status_code == 200
    assert _create(client, 'after-revoke').status_code == 200


# --------------------------------------------------------------------------
# Invariant 5 — cross-user isolation (PRD §0.4)
# --------------------------------------------------------------------------


def test_cross_user_cannot_see_revoke_or_rotate(tmp_path, monkeypatch):
    """B cannot list, revoke, or rotate A's webhook — all clean 404 / absence."""
    session_factory = _make_session_factory(tmp_path)
    current = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, current)

    a_hook = _create(client, 'A-Lovable').json()

    # Switch identity to user-b.
    current['id'] = 'user-b'

    # B's list does not contain A's webhook.
    b_list = client.get('/api/v1/notify/webhooks').json()
    assert all(r['webhook_id'] != a_hook['webhook_id'] for r in b_list)

    # B cannot revoke A's webhook → 404.
    assert client.delete(
        f"/api/v1/notify/webhooks/{a_hook['webhook_id']}"
    ).status_code == 404

    # B cannot rotate A's webhook → 404.
    assert client.post(
        f"/api/v1/notify/webhooks/{a_hook['webhook_id']}/rotate"
    ).status_code == 404

    # A's webhook is untouched (still active + secret hash intact for A).
    current['id'] = 'user-a'
    a_list = client.get('/api/v1/notify/webhooks').json()
    assert any(r['webhook_id'] == a_hook['webhook_id'] for r in a_list)


# --------------------------------------------------------------------------
# Invariant 6 — extra="forbid" on create (PRD §0.4 invariant 3)
# --------------------------------------------------------------------------


def test_create_rejects_smuggled_user_id(tmp_path, monkeypatch):
    """A `user_id` (or any unknown field) in the create body → 422."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    smuggle = client.post(
        '/api/v1/notify/webhooks',
        json={'label': 'Lovable', 'user_id': 'victim'},
    )
    assert smuggle.status_code == 422

    surprise = client.post(
        '/api/v1/notify/webhooks',
        json={'label': 'Lovable', 'surprise': 'boom'},
    )
    assert surprise.status_code == 422

    # An empty label is also rejected (min_length=1).
    assert client.post(
        '/api/v1/notify/webhooks', json={'label': ''}
    ).status_code == 422


def test_source_label_defaults_to_label_when_omitted(tmp_path, monkeypatch):
    """Omitting source_label defaults it to the (sanitized) label (PRD §5)."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    created = _create(client, 'Lovable').json()
    assert created['source_label'] == 'Lovable'

    explicit = _create(client, 'Base44', source_label='base44-prod').json()
    assert explicit['source_label'] == 'base44-prod'
