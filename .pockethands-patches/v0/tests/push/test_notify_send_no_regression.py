"""Regression gate: the Inbound-Webhook PRD did NOT touch the CLI `/notify/send`
path or the dispatcher labels the `gocode-notify` CLI relies on.

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §1 ("how notify works
today — do not regress this"), §4 ("Known sources keep their exact existing
labels (no regression)"), §7 test #9 ("known sources unchanged — no
regression"), §8 acceptance #5 ("No regression to the existing CLI
`/notify/send` path or `gocode-notify`").

The ONLY production code the webhook PRD added to a shared file is the
`dispatcher._source_label` fallback (an unknown free-text `source` is now
sanitized + title-cased instead of dropped) plus brand-new webhook routes in
`notify_routes`. Neither should change the CLI behavior. This module pins that
from both angles:

A. **Dispatcher labels (the regression vector).** Every KNOWN source — the IDE
   funnel sources the CLI sends and the `gocode`/`webhook` funnel labels — still
   maps to its EXACT historical label, and the in-app `manual`/`app`/`cli`
   origins still render label-less (None). The new title-cased fallback fires
   ONLY for genuinely-unknown sources, so it cannot regress a CLI send.

B. **The `/notify/send` route end-to-end.** A valid `gck_` key still dispatches
   exactly one push bound to the KEY's user (never the body), the source is
   forwarded verbatim to the FCM `data` payload, `extra="forbid"` still blocks a
   smuggled `user_id` (422), the 30s dedupe still coalesces a double-fire, and a
   missing key is still 401 — the contract `gocode-notify` depends on.

(The `gocode-notify` CLI itself is TypeScript and is tested under
`tools/gocode-notify/test/`; its server contract is `/notify/send` + the
dispatcher source labels, which is exactly what this module guards.)

Mirrors `test_notify_routes_isolation.py` / `test_inbound_webhooks_fire.py`:
swappable fake `get_user_auth`, a real SQLite session factory, and a recording
dispatcher spy. No Firebase, no real JWT, no production code touched.
"""
from __future__ import annotations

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
from openhands.server.push.dispatcher import (  # noqa: E402
    _SOURCE_LABEL,
    _UNLABELLED_SOURCES,
    _source_label,
)
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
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
    """Spy capturing every `send_for_event` (incl. `data_extra`) — so a test can
    assert the bound `user_id` and forwarded `source` without a real fan-out.
    Returns a fixed device count so the route's `sent` field is assertable."""

    def __init__(self, devices: int = 3) -> None:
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
    engine = make_engine(str(tmp_path / 'notify-send-no-regression.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              revoked: bool = False) -> None:
    """Insert an AgentApiKey (a `gck_` CLI key) bound to `user_id`."""
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=now if revoked else None,
            )
        )


def _make_client(monkeypatch, session_factory, dispatcher,
                 current_user: dict) -> TestClient:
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


def _send(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/send',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


# ==========================================================================
# A. Dispatcher source labels — KNOWN sources unchanged (PRD §4 / §7 test #9)
# ==========================================================================


@pytest.mark.parametrize('source,expected', sorted(_SOURCE_LABEL.items()))
def test_known_source_labels_unchanged(source: str, expected: str):
    """Every enumerated source still renders its EXACT historical label — the
    webhook fallback never rewrote a known label (PRD §4 'no regression')."""
    assert _source_label(source) == expected


def test_cli_funnel_labels_pinned_explicitly():
    """The specific labels the CLI / `gocode-notify` funnel emits are pinned by
    literal so a future map edit can't silently drift them (PRD §7 test #9)."""
    assert _source_label('gocode') == 'GoCode'
    assert _source_label('cursor') == 'Cursor'
    assert _source_label('claude_code') == 'Claude'
    assert _source_label('claude') == 'Claude'
    assert _source_label('opencode') == 'OpenCode'
    assert _source_label('ralph') == 'Ralph'
    assert _source_label('homer') == 'Homer'


@pytest.mark.parametrize('source', sorted(_UNLABELLED_SOURCES))
def test_inapp_origins_still_render_labelless(source: str):
    """`manual`/`app`/`cli` in-app origins still return None — the webhook
    fallback did NOT start prefixing them with a title-cased token."""
    assert _source_label(source) is None


def test_falsy_source_still_none():
    """An empty/None source is still label-less (unchanged short-circuit)."""
    assert _source_label(None) is None
    assert _source_label('') is None


def test_fallback_only_affects_unknown_sources():
    """The NEW title-cased fallback fires ONLY for genuinely-unknown free-text
    sources (the Lovable/Base44 webhook path) — known CLI sources are untouched,
    so the addition is provably isolated from the CLI path (PRD §4 / §D2)."""
    # Unknown free-text → new sanitized + title-cased behavior.
    assert _source_label('lovable') == 'Lovable'
    assert _source_label('base44 prod') == 'Base44 Prod'
    # ...while a known CLI source in the same call path stays exact.
    assert _source_label('cursor') == 'Cursor'
    assert _source_label('gocode') == 'GoCode'


# ==========================================================================
# B. The `/notify/send` route end-to-end — CLI contract unchanged (PRD §1)
# ==========================================================================


def test_send_dispatches_once_bound_to_key_user(tmp_path, monkeypatch):
    """A valid `gck_` key → 200 + exactly one dispatch bound to the KEY's user
    (never the body), with the source forwarded to the FCM `data` payload."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher(devices=3)
    # JWT identity is a DIFFERENT user — proves the key binding wins (CLI path).
    client = _make_client(monkeypatch, session_factory, dispatcher,
                          {'id': 'github:someone-else'})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='cursor', project='acme/widgets',
        title='Agent finished', body='done',
    )

    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload['ok'] is True
    assert payload['sent'] == 3
    assert len(dispatcher.calls) == 1
    call = dispatcher.calls[0]
    assert call['user_id'] == 'github:cli-user'
    assert call['kind'] == 'finished'
    assert call['data_extra']['source'] == 'cursor'
    assert call['data_extra']['project'] == 'acme/widgets'


@pytest.mark.parametrize(
    'source', ['cursor', 'claude_code', 'opencode', 'ralph', 'homer', 'manual']
)
def test_send_forwards_each_cli_source_verbatim(tmp_path, monkeypatch, source):
    """Every valid `NotifySource` the CLI funnel may send is forwarded verbatim
    in `data.source` — the route schema + forwarding are unchanged (PRD §1)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source=source, dedupe_key=f'regress-{source}',
    )

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['data_extra']['source'] == source


def test_send_rejects_smuggled_user_id(tmp_path, monkeypatch):
    """A body smuggling `user_id` is still rejected by `extra="forbid"` (422)
    BEFORE the handler runs — the §0.4 isolation contract is intact."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='cursor', user_id='victim',
    )

    assert resp.status_code == 422
    assert dispatcher.calls == []


def test_send_dedupe_still_coalesces_double_fire(tmp_path, monkeypatch):
    """Two identical sends sharing a `dedupe_key` within the 30s window still
    coalesce to ONE dispatch (second → sent=0) — the CLI dedupe is unchanged."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher(devices=2)
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    first = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='cursor', dedupe_key='same-run',
    )
    second = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='cursor', dedupe_key='same-run',
    )

    assert first.status_code == 200 and second.status_code == 200
    assert first.json()['sent'] == 2
    assert second.json()['sent'] == 0
    assert len(dispatcher.calls) == 1


def test_send_missing_key_is_401(tmp_path, monkeypatch):
    """No `gck_` key (and no JWT) → 401 — the CLI auth gate is unchanged."""
    session_factory = _make_session_factory(tmp_path)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = client.post('/api/v1/notify/send', json={'kind': 'finished'})

    assert resp.status_code == 401
    assert dispatcher.calls == []


def test_send_revoked_key_is_401(tmp_path, monkeypatch):
    """A revoked `gck_` key → 401, no dispatch — unchanged CLI revocation."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_revokedaaa', revoked=True)
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(client, 'gck_revokedaaa', kind='finished', source='cursor')

    assert resp.status_code == 401
    assert dispatcher.calls == []


# ==========================================================================
# C. `project` + `autopilot` forwarded into the FCM `data` payload UNCHANGED
#    (Notification Differentiation PRD — T-N6 "VERIFY the server forwards
#    project+autopilot into FCM data unchanged"). The route stamps these into
#    `data_extra` at `notify_routes.notify_send` (~L997-1013); the dispatcher
#    carries non-reserved `data` keys verbatim. These pins are the server-side
#    half of the client render T-N1/T-N2 added: project drives the body/title
#    line, autopilot drives the "Autopilot" badge. We assert the EXACT wire
#    values so a future route edit can't silently drop or rename either.
# ==========================================================================


def test_send_forwards_project_verbatim(tmp_path, monkeypatch):
    """A `project` on the body is forwarded UNCHANGED into `data.project`
    (the client deep-links + renders the project from it)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='cursor', project='acme/Widgets-Repo',
    )

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['data_extra']['project'] == 'acme/Widgets-Repo'


def test_send_omits_project_key_when_absent(tmp_path, monkeypatch):
    """No `project` on the body → NO `data.project` key (graceful absence — the
    client must not receive an empty-string project to render)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(client, 'gck_clikeyaaaa', kind='finished', source='cursor')

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    assert 'project' not in dispatcher.calls[0]['data_extra']


def test_send_explicit_autopilot_flag_forwarded_as_string_true(tmp_path, monkeypatch):
    """`autopilot: true` on the body → `data.autopilot == "true"` (string, since
    FCM data is string-only) so the client renders the Autopilot badge even on a
    `finished` kind."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind='finished', source='ralph', autopilot=True,
    )

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['data_extra']['autopilot'] == 'true'


@pytest.mark.parametrize('kind', ['loop_completed', 'loop_halted'])
def test_send_loop_kind_infers_autopilot_badge(tmp_path, monkeypatch, kind):
    """A loop kind (`loop_completed`/`loop_halted`) is emitted ONLY by autonomous
    runners, so the route infers `data.autopilot == "true"` WITHOUT the caller
    having to set the flag — the dynamic Autopilot distinction the client renders."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(
        client, 'gck_clikeyaaaa',
        kind=kind, source='ralph', project='acme/widgets',
        dedupe_key=f'autopilot-{kind}',
    )

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    call = dispatcher.calls[0]
    assert call['data_extra']['autopilot'] == 'true'
    # project still rides along on the loop ping (the client renders it in the body).
    assert call['data_extra']['project'] == 'acme/widgets'


def test_send_omits_autopilot_key_for_plain_chat_finish(tmp_path, monkeypatch):
    """A hand-driven chat finish (`finished` kind, no flag) → NO `data.autopilot`
    key, so a normal chat is NEVER mislabelled "Autopilot" (accuracy-first:
    absence, not `"false"`)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:cli-user', 'gck_clikeyaaaa')
    dispatcher = _RecordingDispatcher()
    client = _make_client(monkeypatch, session_factory, dispatcher, {'id': None})

    resp = _send(client, 'gck_clikeyaaaa', kind='finished', source='cursor')

    assert resp.status_code == 200, resp.text
    assert len(dispatcher.calls) == 1
    assert 'autopilot' not in dispatcher.calls[0]['data_extra']
