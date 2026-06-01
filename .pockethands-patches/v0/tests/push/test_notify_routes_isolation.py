"""Isolation + happy-path tests for `openhands.server.push.notify_routes`.

PRD: `.ralph/prd.md` §3.3 (the isolation tests the implementing agent MUST
add) + §0.7/§8 ("happy-path pair->claim->send with a mocked FCM client; assert
``PushDispatcher.send_for_event`` called with the bound user_id"). §0.4: per-user
isolation is non-negotiable — every send resolves to the ``user_id`` bound to the
API key, NEVER a body-supplied id.

This is the §3.3 audit gate for the gocode-notify endpoints. It drives the
router through FastAPI's ``TestClient`` with:
- a fake ``get_user_auth`` whose identity is swapped between requests (for the
  JWT-authed ``/pair/start`` + ``/notify/keys`` endpoints),
- a real SQLite-backed session factory (so pairing codes + minted keys + device
  tokens round-trip across the multiple sessions the router opens per request),
- a real :class:`PushDispatcher` wrapped in a recording spy that captures the
  ``user_id`` each ``/notify/send`` resolves to, backed by a mock FCM client.

No Firebase, no real JWT minting. Mirrors the precedent in
``test_routes_isolation.py`` (device-token isolation) and the mock-FCM pattern
in ``test_dispatcher_loop_kinds.py``.

The five §3.3 invariants pinned here:
1. A key bound to user A can never cause a send to user B's tokens (a forged
   attempt still resolves to A → only A's device tokens are targeted).
2. A revoked key → 401 on ``/notify/send``.
3. An expired OR already-claimed pairing code → 400 on ``/pair/claim``.
4. ``/notify/send`` with an ``extra`` field → 422 (schema ``extra="forbid"``).
5. The body cannot smuggle a ``user_id`` (also a 422 — the field is forbidden).

Plus the happy path: ``/pair/start`` → ``/pair/claim`` → ``/notify/send``,
asserting the dispatcher saw the bound user_id and the mock FCM client recorded
the fan-out.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import select  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import PushDispatcher  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    DeviceToken,
    PairingCode,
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


class _RecordingFCMClient:
    """Minimal async FCM stand-in mirroring `test_dispatcher_loop_kinds.py`."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


class _RecordingDispatcher:
    """Spy that records every `send_for_event` call then delegates to the real
    dispatcher — so a test can assert the bound `user_id` (PRD §0.7) while the
    real fan-out still hits the mock FCM client (proving §3.3 isolation)."""

    def __init__(self, inner: PushDispatcher) -> None:
        self._inner = inner
        self.calls: list[dict[str, Any]] = []

    @property
    def fcm_enabled(self) -> bool:
        return self._inner.fcm_enabled

    async def send_for_event(
        self,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
    ) -> int:
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
            }
        )
        return await self._inner.send_for_event(
            user_id=user_id,
            conversation_id=conversation_id,
            kind=kind,
            title=title,
            body=body,
        )


def _make_config() -> PushConfig:
    """A `PushConfig` whose `fcm_enabled` is True (no real service account)."""
    return PushConfig(
        db_path=Path('/tmp/test-notify-routes.db'),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


def _make_session_factory(tmp_path: Path):
    """SQLite-backed session factory rooted in `tmp_path` (real file, not
    `:memory:`, so the schema is visible across the multiple sessions the
    router opens per request via `asyncio.to_thread`)."""
    engine = make_engine(str(tmp_path / 'notify-isolation.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    session_factory,
    dispatcher,
    current_user: dict,
) -> TestClient:
    """Mount `notify_router` on a fresh app with mocked deps + swappable JWT id.

    `current_user` is a one-key dict (e.g. `{"id": "user-a"}`) the test mutates
    between requests to swap the active JWT caller; the fake `get_user_auth`
    reads it at request time, so flipping the value changes identity for the
    next call without rebuilding the client. The rate-limit + dedupe caches are
    per-process, so they are reset here for test isolation.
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
    app.dependency_overrides[push_routes.get_dispatcher] = lambda: dispatcher
    return TestClient(app)


def _make_dispatcher(session_factory, fcm: _RecordingFCMClient) -> _RecordingDispatcher:
    inner = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=session_factory,
    )
    return _RecordingDispatcher(inner)


def _seed_device_token(session_factory, user_id: str, token: str, platform: str) -> None:
    with session_factory() as session, session.begin():
        session.add(
            DeviceToken(user_id=user_id, fcm_token=token, platform=platform)
        )


def _claim_code(client: TestClient, code: str, label: str = 'MacBook') -> str:
    """Drive `/pair/claim` and return the minted plaintext API key."""
    resp = client.post(
        '/api/v1/notify/pair/claim', json={'code': code, 'label': label}
    )
    assert resp.status_code == 200, resp.text
    return resp.json()['api_key']


# --------------------------------------------------------------------------
# Happy path — pair/start -> claim -> send (PRD §0.7 / §8)
# --------------------------------------------------------------------------


def test_happy_path_pair_claim_send_resolves_to_bound_user(tmp_path, monkeypatch):
    """Full flow: A's JWT mints a code, the CLI claims it, then the minted key
    sends — and the dispatcher is invoked with the BOUND user_id (PRD §0.7).

    Asserts the response contract end to end and that the mock FCM client
    actually fanned out (topic leg + A's one device token = 2 sends).
    """
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    current_user = {'id': 'github:111'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current_user)

    # A has one registered device.
    _seed_device_token(session_factory, 'github:111', 'token-A', 'android')

    # 1) JWT-authed pair/start → a 6-digit code bound to A.
    start = client.post('/api/v1/notify/pair/start')
    assert start.status_code == 200, start.text
    code = start.json()['code']
    assert code.isdigit() and len(code) == 6
    assert start.json()['cli_hint'] == f'gocode-notify login --code {code}'

    # 2) No-JWT pair/claim → mints a gck_ key bound to A, returned once.
    claim = client.post(
        '/api/v1/notify/pair/claim', json={'code': code, 'label': 'MBP'}
    )
    assert claim.status_code == 200, claim.text
    api_key = claim.json()['api_key']
    assert api_key.startswith('gck_')
    assert claim.json()['user_id'] == 'github:111'
    assert claim.json()['label'] == 'MBP'

    # 3) API-key-authed send → dispatcher fans out to A's devices.
    send = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {api_key}'},
        json={'kind': 'finished', 'source': 'manual'},
    )
    assert send.status_code == 200, send.text
    payload = send.json()
    assert payload['ok'] is True
    assert payload['fcm_enabled'] is True
    # topic leg (1) + A's single device token (1) = 2 successful sends.
    assert payload['sent'] == 2

    # The dispatcher saw exactly the BOUND user_id — never a body-supplied one.
    assert len(dispatcher.calls) == 1
    call = dispatcher.calls[0]
    assert call['user_id'] == 'github:111'
    assert call['kind'] == 'finished'
    # Default per-kind title applied when the caller omits `title`.
    assert call['title'] == 'Agent finished'

    # Mock FCM recorded the fan-out; A's token was the only direct target.
    assert len(fcm.calls) == 2
    direct_targets = [c['token'] for c in fcm.calls if 'token' in c]
    assert direct_targets == ['token-A']


# --------------------------------------------------------------------------
# §3.3 invariant 1 — a key bound to A never sends to B's tokens
# --------------------------------------------------------------------------


def test_key_bound_to_a_never_pushes_to_b_tokens(tmp_path, monkeypatch):
    """A's key resolves to A; the dispatcher fans out to A's tokens ONLY — B's
    device is never targeted, even though both live in the same store (§3.3).

    The body has no way to name a recipient, so there is no "forge" field to
    set; the test instead proves the binding is honoured by registering a
    device for BOTH users and asserting B's token is absent from the FCM fan-out.
    """
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    current_user = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current_user)

    _seed_device_token(session_factory, 'user-a', 'token-A', 'android')
    _seed_device_token(session_factory, 'user-b', 'token-B', 'ios')

    # A pairs and gets a key bound to user-a.
    current_user['id'] = 'user-a'
    start = client.post('/api/v1/notify/pair/start')
    assert start.status_code == 200
    key_a = _claim_code(client, start.json()['code'])

    # A sends. The dispatcher must resolve to user-a only.
    send = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {key_a}'},
        json={'kind': 'finished'},
    )
    assert send.status_code == 200, send.text
    # topic + A's one token = 2; B's token never fans out.
    assert send.json()['sent'] == 2

    assert dispatcher.calls[0]['user_id'] == 'user-a'
    direct_targets = [c['token'] for c in fcm.calls if 'token' in c]
    assert direct_targets == ['token-A']
    assert 'token-B' not in direct_targets


# --------------------------------------------------------------------------
# §3.3 invariant 2 — a revoked key → 401 on /notify/send
# --------------------------------------------------------------------------


def test_revoked_key_is_401_on_send(tmp_path, monkeypatch):
    """A key whose `revoked_at` is set must reject with 401 and never dispatch."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    current_user = {'id': 'user-a'}
    client = _make_client(monkeypatch, session_factory, dispatcher, current_user)

    start = client.post('/api/v1/notify/pair/start')
    assert start.status_code == 200
    key_a = _claim_code(client, start.json()['code'])

    # Sanity: the key works before revocation.
    assert client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {key_a}'},
        json={'kind': 'finished', 'dedupe_key': 'pre-revoke'},
    ).status_code == 200

    # Revoke it directly in the store (mirrors the DELETE /keys path).
    with session_factory() as session, session.begin():
        row = session.scalars(
            select(AgentApiKey).where(
                AgentApiKey.key_hash == hash_api_key(key_a)
            )
        ).first()
        assert row is not None
        row.revoked_at = datetime.now(timezone.utc)

    before = len(dispatcher.calls)
    resp = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {key_a}'},
        json={'kind': 'finished', 'dedupe_key': 'post-revoke'},
    )
    assert resp.status_code == 401
    # No dispatch happened for the revoked key.
    assert len(dispatcher.calls) == before


def test_unknown_and_missing_key_are_401_on_send(tmp_path, monkeypatch):
    """An unknown bearer key AND a missing Authorization header both → 401."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    unknown = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': 'Bearer gck_does_not_exist'},
        json={'kind': 'finished'},
    )
    assert unknown.status_code == 401

    missing = client.post(
        '/api/v1/notify/send', json={'kind': 'finished'}
    )
    assert missing.status_code == 401
    assert dispatcher.calls == []


# --------------------------------------------------------------------------
# §3.3 invariant 3 — expired OR already-claimed code → 400 on /pair/claim
# --------------------------------------------------------------------------


def test_already_claimed_code_is_400(tmp_path, monkeypatch):
    """Claiming the same code twice → the second attempt gets a generic 400."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    start = client.post('/api/v1/notify/pair/start')
    assert start.status_code == 200
    code = start.json()['code']

    first = client.post('/api/v1/notify/pair/claim', json={'code': code})
    assert first.status_code == 200

    second = client.post('/api/v1/notify/pair/claim', json={'code': code})
    assert second.status_code == 400


def test_expired_code_is_400(tmp_path, monkeypatch):
    """A code past its TTL → 400 on claim (single-use + TTL both enforced)."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    # Insert an already-expired, unclaimed code directly.
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            PairingCode(
                code='424242',
                user_id='user-a',
                created_at=now - timedelta(minutes=30),
                expires_at=now - timedelta(minutes=1),
            )
        )

    resp = client.post('/api/v1/notify/pair/claim', json={'code': '424242'})
    assert resp.status_code == 400

    # Unknown code → same generic 400 (no leak of which condition failed).
    assert client.post(
        '/api/v1/notify/pair/claim', json={'code': '999999'}
    ).status_code == 400


# --------------------------------------------------------------------------
# §3.3 invariant 4 — extra field on /notify/send → 422
# §3.3 invariant 5 — body cannot smuggle a user_id (also 422)
# --------------------------------------------------------------------------


def test_send_with_extra_field_is_422(tmp_path, monkeypatch):
    """An unexpected body field → 422 (schema `extra="forbid"`); no dispatch."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    start = client.post('/api/v1/notify/pair/start')
    key_a = _claim_code(client, start.json()['code'])

    resp = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {key_a}'},
        json={'kind': 'finished', 'surprise': 'boom'},
    )
    assert resp.status_code == 422
    assert dispatcher.calls == []


def test_send_body_cannot_smuggle_user_id(tmp_path, monkeypatch):
    """A `user_id` body field is rejected (422), never honoured (PRD §0.4)."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    start = client.post('/api/v1/notify/pair/start')
    key_a = _claim_code(client, start.json()['code'])

    resp = client.post(
        '/api/v1/notify/send',
        headers={'Authorization': f'Bearer {key_a}'},
        json={'kind': 'finished', 'user_id': 'victim'},
    )
    assert resp.status_code == 422
    # The request never reached the handler — nothing dispatched to anyone.
    assert dispatcher.calls == []


def test_claim_with_extra_field_is_422(tmp_path, monkeypatch):
    """`/pair/claim` is also `extra="forbid"` — a stray field → 422."""
    session_factory = _make_session_factory(tmp_path)
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)
    client = _make_client(
        monkeypatch, session_factory, dispatcher, {'id': 'user-a'}
    )

    start = client.post('/api/v1/notify/pair/start')
    code = start.json()['code']

    resp = client.post(
        '/api/v1/notify/pair/claim',
        json={'code': code, 'label': 'MBP', 'user_id': 'victim'},
    )
    assert resp.status_code == 422
