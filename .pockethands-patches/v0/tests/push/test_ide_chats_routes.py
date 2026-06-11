"""Isolation + happy-path tests for ``openhands.server.push.ide_chats_routes``.

PRD: ``docs/FUTURE_PRD_IDE_CHAT_LINK.md`` (2026-06-04 architecture decision).
Pins the security invariants of the IDE-chat-sync server surface:

1. Upload is api-key authed → the transcript is stored under the key's BOUND
   user_id; the body cannot smuggle a user_id (``extra="forbid"`` → 422).
2. The per-user gate (``ideChatSync.enabled``) defaults OFF; upload is REFUSED
   (403) until the user opts in (fail-closed, defence-in-depth).
3. Upserting the SAME external_chat_id UPDATES in place (no duplicate rows).
4. Cross-user read/delete is invisible (404) — a user can never see another
   user's synced chat.
5. The gate is dual-authed (gck key OR JWT) and round-trips.

Mirrors the harness in ``test_notify_routes_isolation.py`` (fake get_user_auth,
real SQLite session factory, monkeypatched on ``notify_routes`` since the auth
deps live there and ``ide_chats_routes`` imports them).
"""
from __future__ import annotations

import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import ide_chats_routes  # noqa: E402
from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    ExternalTranscript,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'ide-chats.db'))
    init_db(engine)
    return make_session_factory(engine)


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    # The auth deps resolve get_user_auth from the notify_routes module.
    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(ide_chats_routes.ide_chats_router)
    app.dependency_overrides[push_routes.get_session_factory] = lambda: session_factory
    return TestClient(app)


def _mint_key(session_factory, user_id: str) -> str:
    plaintext = f'gck_{uuid.uuid4().hex}{uuid.uuid4().hex}'[:47]
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=str(uuid.uuid4()),
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='test',
                created_at=datetime.now(timezone.utc),
            )
        )
    return plaintext


def _enable_sync(client: TestClient, user_id: str) -> None:
    # JWT path (current_user already set to user_id by caller).
    resp = client.put('/api/v1/ide-chats/settings', json={'enabled': True})
    assert resp.status_code == 200, resp.text
    assert resp.json()['enabled'] is True


def _upload_body(external_id: str, content: str = 'hello') -> dict:
    return {
        'external_chat_id': external_id,
        'source': 'cursor',
        'ide_session_id': 'sess-1',
        'workspace_path': '/work/repo',
        'project': 'owner/repo',
        'title': 'My chat',
        'status': 'finished',
        'messages': [{'role': 'user', 'content': content}],
    }


def test_gate_defaults_off_and_upload_refused_until_enabled(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    headers = {'authorization': f'Bearer {key}'}

    # Gate defaults OFF.
    g = client.get('/api/v1/ide-chats/settings', headers=headers)
    assert g.status_code == 200
    assert g.json()['enabled'] is False

    # Upload refused (403) while disabled — fail-closed.
    eid = 'a' * 32
    up = client.post('/api/v1/ide-chats/upload', json=_upload_body(eid), headers=headers)
    assert up.status_code == 403, up.text


def test_happy_path_enable_upload_list_read(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    headers = {'authorization': f'Bearer {key}'}

    _enable_sync(client, 'github:111')

    eid = 'b' * 32
    up = client.post('/api/v1/ide-chats/upload', json=_upload_body(eid, 'first turn'), headers=headers)
    assert up.status_code == 200, up.text
    assert up.json()['external_chat_id'] == eid

    # List (JWT) shows exactly one chat.
    lst = client.get('/api/v1/ide-chats')
    assert lst.status_code == 200
    items = lst.json()
    assert len(items) == 1
    assert items[0]['external_chat_id'] == eid
    assert items[0]['message_count'] == 1

    # Read detail.
    det = client.get(f'/api/v1/ide-chats/{eid}')
    assert det.status_code == 200
    assert det.json()['messages'][0]['content'] == 'first turn'


def test_upsert_same_id_updates_in_place_no_duplicates(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    headers = {'authorization': f'Bearer {key}'}
    _enable_sync(client, 'github:111')

    eid = 'c' * 32
    client.post('/api/v1/ide-chats/upload', json=_upload_body(eid, 'turn one'), headers=headers)
    body2 = _upload_body(eid, 'turn one')
    body2['messages'] = [
        {'role': 'user', 'content': 'turn one'},
        {'role': 'assistant', 'content': 'reply'},
    ]
    client.post('/api/v1/ide-chats/upload', json=body2, headers=headers)

    # Exactly ONE row in the DB for this id.
    with sf() as session:
        rows = session.query(ExternalTranscript).filter_by(user_id='github:111').all()
        assert len(rows) == 1
    det = client.get(f'/api/v1/ide-chats/{eid}')
    assert len(det.json()['messages']) == 2  # updated in place


def test_cross_user_read_is_invisible(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:AAA'}
    client = _make_client(monkeypatch, sf, current)
    keyA = _mint_key(sf, 'github:AAA')
    _enable_sync(client, 'github:AAA')
    eid = 'd' * 32
    client.post('/api/v1/ide-chats/upload', json=_upload_body(eid), headers={'authorization': f'Bearer {keyA}'})

    # Switch JWT identity to user B — A's chat must be invisible.
    current['id'] = 'github:BBB'
    lst = client.get('/api/v1/ide-chats')
    assert lst.json() == []
    det = client.get(f'/api/v1/ide-chats/{eid}')
    assert det.status_code == 404
    dele = client.delete(f'/api/v1/ide-chats/{eid}')
    assert dele.status_code == 404


def test_upload_rejects_smuggled_user_id(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    _enable_sync(client, 'github:111')
    body = _upload_body('e' * 32)
    body['user_id'] = 'github:victim'  # smuggle attempt
    up = client.post('/api/v1/ide-chats/upload', json=body, headers={'authorization': f'Bearer {key}'})
    assert up.status_code == 422  # extra="forbid"


def test_delete_my_synced_chat(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    _enable_sync(client, 'github:111')
    eid = 'f' * 32
    client.post('/api/v1/ide-chats/upload', json=_upload_body(eid), headers={'authorization': f'Bearer {key}'})
    dele = client.delete(f'/api/v1/ide-chats/{eid}')
    assert dele.status_code == 200
    assert client.get(f'/api/v1/ide-chats/{eid}').status_code == 404


def _upload_body_repo(
    external_id: str,
    repo_key: str,
    repo_label: str,
    branch: Optional[str] = 'main',
    content: str = 'hello',
) -> dict:
    body = _upload_body(external_id, content)
    body['repo_key'] = repo_key
    body['repo_label'] = repo_label
    body['git_provider'] = 'github'
    body['branch'] = branch
    body['synced'] = True
    return body


def test_list_filters_by_repo_key(tmp_path, monkeypatch):
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:111'}
    client = _make_client(monkeypatch, sf, current)
    key = _mint_key(sf, 'github:111')
    headers = {'authorization': f'Bearer {key}'}
    _enable_sync(client, 'github:111')

    # Two chats in repo AAAA, one in repo BBBB.
    client.post('/api/v1/ide-chats/upload', json=_upload_body_repo('a' * 32, 'aaaa', 'owner/repo-a'), headers=headers)
    client.post('/api/v1/ide-chats/upload', json=_upload_body_repo('b' * 32, 'aaaa', 'owner/repo-a'), headers=headers)
    client.post('/api/v1/ide-chats/upload', json=_upload_body_repo('c' * 32, 'bbbb', 'owner/repo-b'), headers=headers)

    # No filter -> all three.
    all_items = client.get('/api/v1/ide-chats').json()
    assert len(all_items) == 3

    # repo_key filter -> only the two in AAAA.
    filtered = client.get('/api/v1/ide-chats?repo_key=aaaa').json()
    assert len(filtered) == 2
    assert {it['external_chat_id'] for it in filtered} == {'a' * 32, 'b' * 32}
    for it in filtered:
        assert it['repo_key'] == 'aaaa'
        assert it['repo_label'] == 'owner/repo-a'
        assert it['branch'] == 'main'

    # repo_label filter -> only repo-b.
    by_label = client.get('/api/v1/ide-chats?repo_label=owner/repo-b').json()
    assert len(by_label) == 1
    assert by_label[0]['external_chat_id'] == 'c' * 32


def test_list_repo_filter_stays_user_scoped(tmp_path, monkeypatch):
    """Isolation: user B filtering by user A's repo_key sees NOTHING."""
    sf = _make_session_factory(tmp_path)
    current = {'id': 'github:AAA'}
    client = _make_client(monkeypatch, sf, current)
    keyA = _mint_key(sf, 'github:AAA')
    _enable_sync(client, 'github:AAA')
    client.post(
        '/api/v1/ide-chats/upload',
        json=_upload_body_repo('a' * 32, 'shared-key', 'owner/repo-a'),
        headers={'authorization': f'Bearer {keyA}'},
    )

    # User B uploads a chat under the SAME repo_key.
    current['id'] = 'github:BBB'
    keyB = _mint_key(sf, 'github:BBB')
    _enable_sync(client, 'github:BBB')
    client.post(
        '/api/v1/ide-chats/upload',
        json=_upload_body_repo('b' * 32, 'shared-key', 'owner/repo-a'),
        headers={'authorization': f'Bearer {keyB}'},
    )

    # B filtering by shared-key sees ONLY its own chat, never A's.
    b_items = client.get('/api/v1/ide-chats?repo_key=shared-key').json()
    assert len(b_items) == 1
    assert b_items[0]['external_chat_id'] == 'b' * 32

    # A filtering by shared-key sees ONLY its own chat.
    current['id'] = 'github:AAA'
    a_items = client.get('/api/v1/ide-chats?repo_key=shared-key').json()
    assert len(a_items) == 1
    assert a_items[0]['external_chat_id'] == 'a' * 32
