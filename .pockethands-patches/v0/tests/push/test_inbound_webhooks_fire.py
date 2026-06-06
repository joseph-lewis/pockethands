"""Inbound-trigger tests for the webhook fire endpoint (Notify Inbound-Webhook PRD).

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §3.2 (the secret-authed
`POST /hook/{webhook_id}` trigger), §4 (dispatcher reuse + source label), §8.2
(acceptance: "pasting a webhook URL+secret into a `curl` POST delivers a phone
push within the existing notify latency").

This module is the gate for acceptance criterion §8.2 — it proves the inbound
trigger turns a `curl`-style POST (TestClient stands in for `curl`) into a
single `PushDispatcher.send_for_event` fan-out bound to the webhook's user. The
JWT management surface is covered by `test_inbound_webhooks_management.py`; the
dedicated cross-user isolation matrix is a separate task (§8.3 / test #2).

Pinned invariants:
1. Delivery — a valid secret fires exactly ONE `send_for_event`, bound to the
   ROW's `user_id`, returning 202 `{status:"sent", devices:N}` (PRD §3.2/§4).
2. Auth transports — `Authorization: Bearer`, `X-PocketHands-Secret`, and
   `X-PocketHands-Signature: sha256=<hex>` all authenticate (PRD §3.2).
3. Auth failures — wrong secret / missing secret / revoked → 401; unknown id
   → 404; one webhook's secret never authenticates another (PRD §3.2/§0.4).
4. Identity from the row — `user_id` + `source` come from the webhook, NEVER
   the body; a smuggled `user_id`/`source`/unknown field → 422 (PRD §0.4).
5. Defaults — omitted `title`/`body` fall back to per-kind copy; an unknown
   `kind` degrades to `finished` copy (PRD §3.2).
6. Rate limit — the 61st fire in a window → 429 (PRD §3.2).
7. Bookkeeping — a successful fire bumps `fire_count` + `last_fired_at`.

Mirrors `test_notify_routes_isolation.py` (swappable fake `get_user_auth`, real
SQLite session factory, recording dispatcher). No Firebase, no real JWT.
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


class _RecordingDispatcher:
    """Spy capturing every `send_for_event` (incl. `data_extra`); returns a
    fixed device count so the route's 202 `devices` field is assertable."""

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
    engine = make_engine(str(tmp_path / 'webhooks-fire.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(monkeypatch, session_factory, dispatcher, current_user: dict) -> TestClient:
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
# Invariant 1 — delivery: a valid POST fires one send_for_event (PRD §3.2/§8.2)
# --------------------------------------------------------------------------


def test_fire_delivers_one_push_bound_to_row_user(tmp_path, monkeypatch):
    """A valid secret → 202 + exactly one dispatch bound to the row's user."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher(devices=2)
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    resp = _fire(
        client, hook['webhook_id'], hook['secret'],
        kind='finished', title='Lovable build done', body='Deployed.',
        project='my-app',
    )
    assert resp.status_code == 202, resp.text
    assert resp.json() == {'status': 'sent', 'devices': 2}

    assert len(dispatcher.calls) == 1
    call = dispatcher.calls[0]
    assert call['user_id'] == 'user-a'  # bound to the ROW, never the body
    assert call['kind'] == 'finished'
    assert call['title'] == 'Lovable build done'
    assert call['body'] == 'Deployed.'
    # source comes from the row's source_label (defaulted to the label), not body.
    assert call['data_extra']['source'] == 'Lovable'
    assert call['data_extra']['project'] == 'my-app'


def test_fire_forwards_deep_link_url(tmp_path, monkeypatch):
    """An optional `url` rides into the FCM data payload as a deep-link (§3.2)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    resp = _fire(
        client, hook['webhook_id'], hook['secret'],
        url='https://lovable.dev/projects/abc',
    )
    assert resp.status_code == 202, resp.text
    assert dispatcher.calls[0]['data_extra']['url'] == 'https://lovable.dev/projects/abc'


# --------------------------------------------------------------------------
# Invariant 2 — every accepted auth transport authenticates (PRD §3.2)
# --------------------------------------------------------------------------


def test_fire_accepts_all_three_auth_transports(tmp_path, monkeypatch):
    """Bearer, X-PocketHands-Secret, and X-PocketHands-Signature all → 202."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']
    sig = f'sha256={hash_api_key(secret)}'

    for headers in (
        {'Authorization': f'Bearer {secret}'},
        {'X-PocketHands-Secret': secret},
        {'X-PocketHands-Signature': sig},
    ):
        resp = client.post(f'/api/v1/notify/hook/{wid}', json={}, headers=headers)
        assert resp.status_code == 202, (headers, resp.text)

    assert len(dispatcher.calls) == 3


# --------------------------------------------------------------------------
# Invariant 3 — auth failures (PRD §3.2/§0.4)
# --------------------------------------------------------------------------


def test_fire_auth_failures(tmp_path, monkeypatch):
    """Wrong/missing secret + revoked → 401; unknown id → 404; no dispatch."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']

    # Wrong secret → 401.
    assert client.post(
        f'/api/v1/notify/hook/{wid}', json={},
        headers={'Authorization': 'Bearer whsec_wrong'},
    ).status_code == 401

    # Missing secret entirely → 401.
    assert client.post(f'/api/v1/notify/hook/{wid}', json={}).status_code == 401

    # Unknown webhook id → 404 (never leaks via 401).
    assert client.post(
        '/api/v1/notify/hook/deadbeef' + '0' * 24, json={},
        headers={'Authorization': f'Bearer {secret}'},
    ).status_code == 404

    # No failed attempt reached the dispatcher.
    assert dispatcher.calls == []

    # Revoke → even the correct secret now 401s.
    assert client.delete(f'/api/v1/notify/webhooks/{wid}').status_code == 200
    assert _fire(client, wid, secret).status_code == 401
    assert dispatcher.calls == []


def test_one_webhook_secret_never_authenticates_another(tmp_path, monkeypatch):
    """Two webhooks fire independently; A's secret can't fire B (PRD §3.2)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    a = _create(client, 'Lovable', source_label='Lovable')
    b = _create(client, 'Base44', source_label='Base44')

    # Each fires with its OWN secret → 202, each carrying its own source.
    assert _fire(client, a['webhook_id'], a['secret']).status_code == 202
    assert _fire(client, b['webhook_id'], b['secret']).status_code == 202
    assert {c['data_extra']['source'] for c in dispatcher.calls} == {'Lovable', 'Base44'}

    # A's secret on B's URL → 401 (hash mismatch); B's secret on A's URL → 401.
    assert _fire(client, b['webhook_id'], a['secret']).status_code == 401
    assert _fire(client, a['webhook_id'], b['secret']).status_code == 401
    assert len(dispatcher.calls) == 2  # the two cross-fires never dispatched


# --------------------------------------------------------------------------
# Invariant 4 — extra="forbid" blocks smuggled identity (PRD §0.4)
# --------------------------------------------------------------------------


def test_fire_body_rejects_smuggled_identity(tmp_path, monkeypatch):
    """A smuggled `user_id` / `source` / unknown field in the fire body → 422."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']
    hdr = {'Authorization': f'Bearer {secret}'}

    for bad in ({'user_id': 'victim'}, {'source': 'cursor'}, {'surprise': 'boom'}):
        resp = client.post(f'/api/v1/notify/hook/{wid}', json=bad, headers=hdr)
        assert resp.status_code == 422, (bad, resp.text)
    assert dispatcher.calls == []


# --------------------------------------------------------------------------
# Invariant 5 — per-kind defaults + unknown-kind degradation (PRD §3.2)
# --------------------------------------------------------------------------


def test_fire_defaults_and_unknown_kind(tmp_path, monkeypatch):
    """Omitted title/body → per-kind copy; unknown kind → finished copy."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']

    # Bare body → finished defaults.
    assert _fire(client, wid, secret).status_code == 202
    first = dispatcher.calls[0]
    assert first['kind'] == 'finished'
    assert first['title'] == notify_routes._DEFAULT_TITLES['finished']
    assert first['body'] == notify_routes._DEFAULT_BODIES['finished']

    # error kind → its own copy.
    assert _fire(client, wid, secret, kind='error').status_code == 202
    assert dispatcher.calls[1]['title'] == notify_routes._DEFAULT_TITLES['error']

    # Unknown kind → finished copy + finished kind (stays in ACCEPTED_KINDS).
    assert _fire(client, wid, secret, kind='build_complete').status_code == 202
    third = dispatcher.calls[2]
    assert third['kind'] == 'finished'
    assert third['title'] == notify_routes._DEFAULT_TITLES['finished']


# --------------------------------------------------------------------------
# Invariant 6 — inbound rate limit (PRD §3.2)
# --------------------------------------------------------------------------


def test_fire_rate_limited_per_webhook(tmp_path, monkeypatch):
    """The (MAX+1)-th authenticated fire within the window → 429."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']

    for _ in range(notify_routes.WEBHOOK_FIRE_RATE_MAX):
        assert _fire(client, wid, secret).status_code == 202
    # One over the cap → 429, and it never dispatched.
    over = _fire(client, wid, secret)
    assert over.status_code == 429, over.text
    assert len(dispatcher.calls) == notify_routes.WEBHOOK_FIRE_RATE_MAX


# --------------------------------------------------------------------------
# Invariant 7 — fire bookkeeping (last_fired_at + fire_count)
# --------------------------------------------------------------------------


def test_fire_bumps_count_and_last_fired(tmp_path, monkeypatch):
    """Each successful fire increments fire_count + stamps last_fired_at."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    hook = _create(client, 'Lovable')
    wid, secret = hook['webhook_id'], hook['secret']

    assert _fire(client, wid, secret).status_code == 202
    assert _fire(client, wid, secret).status_code == 202

    with session_factory() as session:
        row = session.get(InboundWebhook, wid)
        assert row.fire_count == 2
        assert row.last_fired_at is not None

    listed = client.get('/api/v1/notify/webhooks').json()
    me = next(r for r in listed if r['webhook_id'] == wid)
    assert me['fire_count'] == 2
    assert me['last_fired_at'] is not None
