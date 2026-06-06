"""Secret-hygiene gate for inbound webhooks (Notify Inbound-Webhook PRD).

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §0.4 invariant 2
("Secrets are stored hashed only … the plaintext is shown to the user exactly
once at creation and never again"), §2 (the `InboundWebhook` model persists
ONLY `SHA-256(secret)`), §3.1 (`secret` returned ONCE on create/rotate; never
on list), §7 test #4 ("plaintext returned exactly once on create + rotate;
never present in `GET /notify/webhooks`; only the hash is in the DB"), §8.4
(acceptance criterion: "Plaintext secret is shown once and never stored").

This module is the dedicated gate for acceptance criterion §8.4 / §7 test #4.
The management module (`test_inbound_webhooks_management.py`) touches the basic
"hash, not plaintext, is stored" slice; this module proves the FULL hygiene
contract end to end and goes deeper than that single assertion:

  (a) Create — the plaintext `secret` is in the create response EXACTLY once,
      is well-formed (`whsec_` + high-entropy body), and the persisted row
      carries ONLY its SHA-256 hash. The plaintext appears in NO column of the
      stored row (a full row-scan, not just `secret_hash`).
  (b) List — `GET /webhooks` never carries the plaintext, never a `secret`/
      `secret_hash` key, in any row — even after create AND rotate.
  (c) Rotate — a fresh plaintext is returned ONCE; the OLD plaintext is gone
      from the response and from the DB (its hash is overwritten, not kept);
      the row still stores only a hash. Functionally: the NEW secret fires and
      the OLD secret no longer authenticates (401) — proving "shown once" has
      teeth, not just response-shape cosmetics.
  (d) Whole-surface sweep — across create → list → (rotate) → list, the
      plaintext secret string surfaces in EXACTLY one response body each time
      it is minted, and never leaks into the DB file's stored values.

Mirrors `test_inbound_webhooks_management.py` / `_isolation.py` (swappable fake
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
from sqlalchemy import inspect as sa_inspect  # noqa: E402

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
    """Spy capturing every `send_for_event`; returns a fixed device count so the
    fire route's 202 is assertable. Only used to prove the ROTATED secret fires
    and the OLD secret does not (the hygiene contract has functional teeth)."""

    def __init__(self, devices: int = 1) -> None:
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
        self.calls.append({'user_id': user_id, 'kind': kind})
        return self._devices


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'webhooks-hygiene.db'))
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


def _create(client: TestClient, label: str) -> dict:
    resp = client.post('/api/v1/notify/webhooks', json={'label': label})
    assert resp.status_code == 200, resp.text
    return resp.json()


def _fire(client: TestClient, webhook_id: str, secret: str) -> Any:
    return client.post(
        f'/api/v1/notify/hook/{webhook_id}',
        json={},
        headers={'Authorization': f'Bearer {secret}'},
    )


def _row_values(session_factory, webhook_id: str) -> list[str]:
    """Every persisted column value of the row, stringified — used to prove the
    plaintext secret appears in NONE of them (a full-row leak scan, not just
    `secret_hash`)."""
    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        assert row is not None
        cols = sa_inspect(InboundWebhook).columns.keys()
        return [str(getattr(row, c)) for c in cols]


# --------------------------------------------------------------------------
# (a) Create — secret returned ONCE, well-formed; DB stores ONLY the hash
# --------------------------------------------------------------------------


def test_create_returns_plaintext_once_and_db_holds_only_hash(tmp_path, monkeypatch):
    """Create hands back the plaintext exactly once; the row stores only a hash.

    The plaintext must NOT appear in ANY column of the persisted row — not just
    that `secret_hash` happens to match (PRD §0.4 invariant 2 / §2 / §7 #4)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    created = _create(client, 'Lovable')
    secret = created['secret']
    webhook_id = created['webhook_id']

    # Well-formed, high-entropy one-time secret (PRD §3.1 — whsec_ + 43 base62).
    assert secret.startswith(notify_routes._WEBHOOK_SECRET_PREFIX)
    body = secret[len(notify_routes._WEBHOOK_SECRET_PREFIX):]
    assert len(body) == notify_routes._API_KEY_BODY_LEN
    assert body.isalnum()

    # The DB stores ONLY the SHA-256 hash; the plaintext is in no column.
    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        assert row.secret_hash == hash_api_key(secret)
    assert all(secret not in value for value in _row_values(session_factory, webhook_id))
    # A SHA-256 hex digest is 64 chars and is NOT the plaintext.
    assert len(hash_api_key(secret)) == 64
    assert hash_api_key(secret) != secret


def test_two_creates_yield_distinct_secrets(tmp_path, monkeypatch):
    """Each mint is independent — two creates never collide on the plaintext."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    first = _create(client, 'Lovable')['secret']
    second = _create(client, 'Base44')['secret']
    assert first != second


# --------------------------------------------------------------------------
# (b) List — the plaintext is NEVER on the list surface (PRD §3.1 / §7 #4)
# --------------------------------------------------------------------------


def test_list_never_carries_secret_or_plaintext(tmp_path, monkeypatch):
    """`GET /webhooks` exposes neither a `secret`/`secret_hash` key nor the
    plaintext value of any webhook — before AND after a rotate."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    a = _create(client, 'Lovable')
    b = _create(client, 'Base44')
    secrets_seen = {a['secret'], b['secret']}

    rows = client.get('/api/v1/notify/webhooks').json()
    assert len(rows) == 2
    for r in rows:
        assert 'secret' not in r
        assert 'secret_hash' not in r
        # No serialized field equals (or embeds) a known plaintext secret.
        for value in r.values():
            assert all(s not in str(value) for s in secrets_seen)

    # After rotating one webhook, the list STILL never carries a secret.
    rotated = client.post(
        f"/api/v1/notify/webhooks/{a['webhook_id']}/rotate"
    ).json()
    secrets_seen.add(rotated['secret'])
    rows2 = client.get('/api/v1/notify/webhooks').json()
    for r in rows2:
        assert 'secret' not in r and 'secret_hash' not in r
        for value in r.values():
            assert all(s not in str(value) for s in secrets_seen)


# --------------------------------------------------------------------------
# (c) Rotate — new plaintext ONCE; old plaintext gone from response + DB;
#     functionally the new secret fires and the old one is dead (401)
# --------------------------------------------------------------------------


def test_rotate_returns_new_secret_once_and_drops_old_hash(tmp_path, monkeypatch):
    """Rotate mints a fresh plaintext once; the OLD hash is overwritten, not
    kept, and the row still stores only a hash (PRD §3.1 / §7 #4)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    created = _create(client, 'Lovable')
    webhook_id = created['webhook_id']
    old_secret = created['secret']

    rotated = client.post(f'/api/v1/notify/webhooks/{webhook_id}/rotate')
    assert rotated.status_code == 200, rotated.text
    new = rotated.json()
    new_secret = new['secret']

    # Fresh plaintext, same id/url; the OLD plaintext is not echoed back.
    assert new_secret != old_secret
    assert new_secret.startswith(notify_routes._WEBHOOK_SECRET_PREFIX)
    assert new['webhook_id'] == webhook_id
    assert old_secret not in new.values()

    # The DB now hashes the NEW secret and no longer the OLD one; only a hash
    # is stored, and neither plaintext appears in any column.
    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        assert row.secret_hash == hash_api_key(new_secret)
        assert row.secret_hash != hash_api_key(old_secret)
    values = _row_values(session_factory, webhook_id)
    assert all(old_secret not in v for v in values)
    assert all(new_secret not in v for v in values)


def test_rotate_invalidates_old_secret_and_arms_new(tmp_path, monkeypatch):
    """The "shown once" contract has teeth: after rotate the NEW secret fires
    (202) and the OLD secret no longer authenticates (401)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    created = _create(client, 'Lovable')
    webhook_id = created['webhook_id']
    old_secret = created['secret']

    new_secret = client.post(
        f'/api/v1/notify/webhooks/{webhook_id}/rotate'
    ).json()['secret']

    # New secret authenticates and dispatches; old secret is dead.
    assert _fire(client, webhook_id, new_secret).status_code == 202
    assert _fire(client, webhook_id, old_secret).status_code == 401
    # Exactly one fire reached the dispatcher (the new-secret one).
    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['user_id'] == 'user-a'


# --------------------------------------------------------------------------
# (d) Whole-surface sweep — the plaintext surfaces in EXACTLY the one response
#     that mints it, and never anywhere else across the management surface
# --------------------------------------------------------------------------


def test_plaintext_surfaces_only_in_its_minting_response(tmp_path, monkeypatch):
    """Across create → list → rotate → list, each plaintext appears in exactly
    one response body (the create/rotate that minted it) and never re-surfaces
    on the list surface (PRD §0.4 invariant 2 / §7 #4)."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': 'user-a'})

    created = _create(client, 'Lovable')
    create_secret = created['secret']

    # The freshly-minted secret is NOT on the list surface.
    list_after_create = client.get('/api/v1/notify/webhooks').text
    assert create_secret not in list_after_create

    rotated = client.post(
        f"/api/v1/notify/webhooks/{created['webhook_id']}/rotate"
    ).json()
    rotate_secret = rotated['secret']

    # Neither the original nor the rotated secret leaks onto the list surface.
    list_after_rotate = client.get('/api/v1/notify/webhooks').text
    assert create_secret not in list_after_rotate
    assert rotate_secret not in list_after_rotate
