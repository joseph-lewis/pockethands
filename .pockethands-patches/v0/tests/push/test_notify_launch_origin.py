"""Origin labelling — T4 of the Remote Autopilot Launch PRD.

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.3 and acceptance
tracker T4 ("origin labelling: stamp `origin: "ide-launch"` + sanitized `ide`
label into loop state/owner metadata (additive; existing readers unaffected);
thread origin into the `send_ralph_event` push payload. Tests: metadata persisted
+ readable, push carries origin, malicious `ide` sanitized (≤32 chars, no banner
injection)").

This module pins the T4 contract end to end:

A. **metadata persisted + readable** — an IDE launch stamps `origin="ide-launch"`
   + the sanitized `ide` label into the supervisor-owned `owner.json` at spawn,
   and `_read_project_origin` reads them back. A launch with no `ide` stamps the
   origin alone (the "(from X)" suffix is omitted downstream).
B. **additive / existing readers unaffected** — `_register_project_owner` with no
   origin keeps the exact legacy `{'owner_user_id': ...}` marker shape, so
   `_read_project_owner` (the AUTHZ check) is byte-for-byte unchanged; a
   JWT-launched loop reads back `(None, None)` for origin.
C. **push carries origin** — `send_ralph_event(origin=…, ide=…)` rides the
   `origin`/`ide` on the FCM `data` payload (so the banner can read "Autopilot
   (from <IDE>)"); with no origin the payload is byte-identical to the pre-T4
   shape (back-compat). The `/api/v1/ralph/notify` endpoint threads the origin it
   reads from the owner marker into that push.
D. **malicious `ide` sanitized** — a CR/LF/control-char `ide` is defused at the
   launch request boundary, so what lands in `owner.json` (and therefore the
   push) is single-line, control-char-free, and ≤32 chars: no banner injection.

Mirrors `test_notify_launch_spawn.py` (real mint + a fake supervisor for the
launch path) and `test_ralph_events.py` (a real dispatcher + a recording FCM
stand-in for the push path). No real bash/docker/FCM/network.
"""
from __future__ import annotations

import asyncio
import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import PushDispatcher  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    DeviceToken,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)
from openhands.server.push.ralph_events import (  # noqa: E402
    RALPH_COMPLETED,
    send_ralph_event,
)
from openhands.server.routes import ralph as ralph_routes  # noqa: E402
from openhands.server.routes import ralph_synthesis  # noqa: E402


# ==========================================================================
# Shared fakes / helpers
# ==========================================================================


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _FakeSupervisor:
    """No-bash stand-in: captures `start_loop`, exposes `projects_root` so the
    REAL `_register_project_owner` can write the supervisor-owned marker."""

    def __init__(self, projects_root: Path) -> None:
        self.projects_root = projects_root
        self.calls: list[dict[str, Any]] = []

    def start_loop(self, project_id: str, **kwargs: Any) -> dict[str, Any]:
        self.calls.append({'project_id': project_id, **kwargs})
        return {'loop_id': f'loop-{project_id}', 'status': 'running'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-origin.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=None,
            )
        )


def _make_launch_client(monkeypatch, session_factory, user_id: str) -> TestClient:
    notify_routes._reset_rate_limit_state()

    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _launch(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


def _allow_mint(monkeypatch, sanitized_login: str) -> None:
    """Make the REAL mint + `ralph:start` gate pass for an allow-listed bound id
    (`github:42229769` sanitises to `github-42229769`)."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', sanitized_login)


def _drive_launch(tmp_path, monkeypatch, *, ide: Optional[str], user='github:42229769'):
    """Drive the REAL launch (mint → ralph `_spawn_loop` → `_register_project_owner`)
    against a fake supervisor. Returns (response, fake_supervisor)."""
    _allow_mint(monkeypatch, 'github-42229769')

    async def _fake_synth(user_id, message, *, conversation_id=None,
                          selected_repository=None):  # noqa: ARG001
        return '# Origin loop\n\n- [ ] T1 — build it\n'

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _fake_synth)
    fake_sup = _FakeSupervisor(tmp_path / 'projects')
    monkeypatch.setattr(ralph_routes, '_supervisor', fake_sup)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, user, 'gck_launchaaaa')
    client = _make_launch_client(monkeypatch, session_factory, user)

    body: dict[str, Any] = {'message': 'build me a thing'}
    if ide is not None:
        body['ide'] = ide
    resp = _launch(client, 'gck_launchaaaa', **body)
    return resp, fake_sup


# ==========================================================================
# A. metadata persisted + readable (PRD §3.3)
# ==========================================================================


def test_launch_stamps_origin_and_ide_into_owner_marker(tmp_path, monkeypatch):
    """An IDE launch stamps `origin="ide-launch"` + the `ide` label into the
    supervisor-owned `owner.json`, and `_read_project_origin` reads them back."""
    resp, fake_sup = _drive_launch(tmp_path, monkeypatch, ide='cursor')

    assert resp.status_code == 202, resp.text
    project_id = resp.json()['project_id']

    marker = fake_sup.projects_root / project_id / 'owner.json'
    assert marker.is_file()
    data = json.loads(marker.read_text())
    # Owner binding is still the KEY's bound user (no body id), now WITH origin.
    assert data['owner_user_id'] == 'github:42229769'
    assert data['origin'] == 'ide-launch'
    assert data['ide'] == 'cursor'

    # Readable via the dedicated reader the /notify endpoint uses.
    origin, ide = ralph_routes._read_project_origin(fake_sup, project_id)
    assert origin == 'ide-launch'
    assert ide == 'cursor'


def test_launch_without_ide_stamps_origin_only(tmp_path, monkeypatch):
    """A launch with no `ide` stamps the origin alone — no `ide` key — so the
    downstream banner omits the "(from X)" suffix (§3.3 "blank → omit")."""
    resp, fake_sup = _drive_launch(tmp_path, monkeypatch, ide=None)

    assert resp.status_code == 202, resp.text
    project_id = resp.json()['project_id']
    data = json.loads((fake_sup.projects_root / project_id / 'owner.json').read_text())
    assert data['origin'] == 'ide-launch'
    assert 'ide' not in data  # additive: a blank ide adds no key

    origin, ide = ralph_routes._read_project_origin(fake_sup, project_id)
    assert origin == 'ide-launch'
    assert ide is None


# ==========================================================================
# B. additive — existing readers unaffected (PRD §3.3 "do NOT break readers")
# ==========================================================================


def test_register_owner_without_origin_keeps_legacy_marker_shape(tmp_path):
    """A JWT-launched loop (no origin/ide) writes the EXACT legacy marker shape,
    so the AUTHZ reader `_read_project_owner` is byte-for-byte unaffected and
    `_read_project_origin` reads back `(None, None)`."""
    fake_sup = _FakeSupervisor(tmp_path / 'projects')
    ralph_routes._register_project_owner(fake_sup, 'conv-jwt', 'github:99')

    marker = fake_sup.projects_root / 'conv-jwt' / 'owner.json'
    assert json.loads(marker.read_text()) == {'owner_user_id': 'github:99'}
    assert ralph_routes._read_project_owner(fake_sup, 'conv-jwt') == 'github:99'
    assert ralph_routes._read_project_origin(fake_sup, 'conv-jwt') == (None, None)


def test_read_project_origin_missing_or_malformed_marker_is_none(tmp_path):
    """No marker (or a marker with no origin) → `(None, None)` — a JWT loop's
    push degrades to the origin-less payload (back-compat)."""
    fake_sup = _FakeSupervisor(tmp_path / 'projects')
    # No marker at all.
    assert ralph_routes._read_project_origin(fake_sup, 'nope') == (None, None)
    # Marker present but no origin/ide (legacy owner-only).
    ralph_routes._register_project_owner(fake_sup, 'legacy', 'github:1')
    assert ralph_routes._read_project_origin(fake_sup, 'legacy') == (None, None)


# ==========================================================================
# C. push carries origin (PRD §3.3 — thread origin into send_ralph_event)
# ==========================================================================


class _RecordingFCMClient:
    """Minimal async stand-in recording each `send()` payload snapshot."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_dispatcher(session_factory, fcm) -> PushDispatcher:
    async def _noop_sleep(_seconds: float) -> None:
        return None

    config = PushConfig(
        db_path=Path('/tmp/test-push-origin.db'),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )
    return PushDispatcher(
        config=config,
        fcm_client=fcm,
        session_factory=session_factory,
        sleep=_noop_sleep,
    )


def _seed_tokens(session_factory, user_id: str, tokens: list[tuple[str, str]]) -> None:
    with session_factory() as session:
        for fcm_token, platform in tokens:
            session.add(
                DeviceToken(user_id=user_id, fcm_token=fcm_token, platform=platform)
            )
        session.commit()


def test_send_ralph_event_carries_origin_and_ide_in_payload(tmp_path):
    """An IDE-launched loop's push carries `origin`/`ide` on the FCM `data` block
    (so the client banner can read "Autopilot (from <IDE>)") and surfaces them on
    the result/log dict."""
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, 'alice', [('tok-alice', 'android')])
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_COMPLETED,
            user_id='alice',
            project_id='conv-ide',
            origin='ide-launch',
            ide='cursor',
        )
    )

    assert result.origin == 'ide-launch'
    assert result.ide == 'cursor'
    assert result.as_log_dict()['origin'] == 'ide-launch'
    assert result.as_log_dict()['ide'] == 'cursor'

    assert fcm.calls  # both legs fired
    for message in fcm.calls:
        assert message['data']['origin'] == 'ide-launch'
        assert message['data']['ide'] == 'cursor'
        # The pre-T4 GoCode/Autopilot tags still ride alongside.
        assert message['data']['source'] == 'gocode'
        assert message['data']['autopilot'] == 'true'


def test_send_ralph_event_without_origin_is_back_compat(tmp_path):
    """A JWT/app-launched loop (no origin) keeps the EXACT pre-T4 payload: no
    `origin`/`ide` keys on the FCM `data` block, and `None` on the result."""
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, 'alice', [('tok-alice', 'android')])
    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_COMPLETED,
            user_id='alice',
            project_id='conv-app',
        )
    )

    assert result.origin is None
    assert result.ide is None
    assert fcm.calls
    for message in fcm.calls:
        assert 'origin' not in message['data']
        assert 'ide' not in message['data']
        # Unchanged baseline tags.
        assert message['data']['source'] == 'gocode'


# ==========================================================================
# D. endpoint threads origin from the owner marker into the push
# ==========================================================================


class _RecordingDispatcher:
    """Fake dispatcher recording the `data_extra` each send carries (so the test
    can assert the endpoint threaded origin/ide through)."""

    def __init__(self) -> None:
        self.fcm_enabled = True
        self.calls: list[dict[str, Any]] = []

    async def send_for_event(self, *, user_id, conversation_id, kind,
                             title=None, body=None, data_extra=None) -> int:
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'data_extra': dict(data_extra or {}),
            }
        )
        return 1


def _make_notify_client(monkeypatch, projects_root: Path, *, user_id: str,
                        dispatcher: object) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = (
        lambda: _FakeSupervisor(projects_root)
    )
    app.dependency_overrides[ralph_routes.get_push_dispatcher] = lambda: dispatcher
    return TestClient(app)


def _make_workspace_and_owner(projects_root: Path, project_id: str, owner: str,
                              *, origin=None, ide=None) -> None:
    """Create the project workspace (so /notify's existence check passes) + stamp
    the supervisor-owned owner marker, optionally with origin/ide."""
    (projects_root / project_id / 'workspace' / '.ralph').mkdir(
        parents=True, exist_ok=True
    )
    payload: dict[str, str] = {'owner_user_id': owner}
    if origin:
        payload['origin'] = origin
    if ide:
        payload['ide'] = ide
    marker = projects_root / project_id / 'owner.json'
    marker.write_text(json.dumps(payload) + '\n', encoding='utf-8')


def test_notify_threads_origin_from_marker_into_push(tmp_path, monkeypatch):
    """`/api/v1/ralph/notify` reads the loop's `origin`/`ide` from its owner
    marker and threads them into the push so the banner reads "(from <IDE>)"."""
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'alice')
    root = tmp_path / 'projects'
    _make_workspace_and_owner(root, 'conv-ide', 'alice',
                              origin='ide-launch', ide='cursor')
    disp = _RecordingDispatcher()
    client = _make_notify_client(monkeypatch, root, user_id='alice', dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'conv-ide'},
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['origin'] == 'ide-launch'
    assert payload['ide'] == 'cursor'

    assert len(disp.calls) == 1
    extra = disp.calls[0]['data_extra']
    assert extra['origin'] == 'ide-launch'
    assert extra['ide'] == 'cursor'


def test_notify_without_origin_marker_is_back_compat(tmp_path, monkeypatch):
    """A JWT/app-launched loop (owner marker has no origin) keeps the origin-less
    push payload — no `origin`/`ide` in `data_extra` (back-compat)."""
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'alice')
    root = tmp_path / 'projects'
    _make_workspace_and_owner(root, 'conv-app', 'alice')  # no origin/ide
    disp = _RecordingDispatcher()
    client = _make_notify_client(monkeypatch, root, user_id='alice', dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_halted', 'project_id': 'conv-app'},
    )
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['origin'] is None
    assert payload['ide'] is None

    assert len(disp.calls) == 1
    extra = disp.calls[0]['data_extra']
    assert 'origin' not in extra
    assert 'ide' not in extra


# ==========================================================================
# E. malicious `ide` sanitized (PRD §3.3 / §7 #8 — no banner injection)
# ==========================================================================


def test_malicious_ide_sanitized_into_owner_marker(tmp_path, monkeypatch):
    """A CR/LF/control-char `ide` (≤32 chars, so it clears the field length gate)
    is defused at the request boundary, so what lands in `owner.json` — and thus
    the push banner — is single-line, control-char-free, and ≤32 chars."""
    # 25 chars incl. the CR/LF/TAB/NUL injection attempt — under the 32-char gate
    # so it reaches the sanitizer rather than being rejected for length.
    malicious = 'cur\r\nsor\t\x00<b>X'
    resp, fake_sup = _drive_launch(tmp_path, monkeypatch, ide=malicious)

    assert resp.status_code == 202, resp.text
    project_id = resp.json()['project_id']
    data = json.loads((fake_sup.projects_root / project_id / 'owner.json').read_text())
    ide = data['ide']

    # No line breaks (cannot forge a second banner line) and no control chars.
    assert '\r' not in ide
    assert '\n' not in ide
    assert '\t' not in ide
    assert '\x00' not in ide
    assert all(ch == ' ' or ch.isprintable() for ch in ide)
    # Whitespace runs collapsed; still ≤32 chars.
    assert ide == 'cur sor <b>X'
    assert len(ide) <= 32


def test_oversized_ide_rejected_before_spawn(tmp_path, monkeypatch):
    """An `ide` longer than the 32-char field bound is a 422 at request validation
    — it never reaches the mint/spawn (the length gate runs before sanitizing)."""
    _allow_mint(monkeypatch, 'github-42229769')
    fake_sup = _FakeSupervisor(tmp_path / 'projects')
    monkeypatch.setattr(ralph_routes, '_supervisor', fake_sup)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_launch_client(monkeypatch, session_factory, 'github:42229769')

    resp = _launch(client, 'gck_launchaaaa', message='go', ide='x' * 33)
    assert resp.status_code == 422
    assert fake_sup.calls == []  # never spawned
