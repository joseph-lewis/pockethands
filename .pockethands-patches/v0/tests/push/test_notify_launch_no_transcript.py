"""No conversation transcript is read or uploaded anywhere in the launch path —
the §7 #7 trust-boundary contract (Remote Autopilot Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §2 OUT-of-scope
("NOT reading or uploading the IDE conversation transcript ... This launch reads
only the explicit task string + optional repo/branch the user hands it"), §6
("It reads NO conversation content — only the explicit task string ... It does
not walk `~/.cursor` / `~/.claude` stores. It touches only `~/.gocode/credentials`"),
and §7 security checklist #7 ("No conversation transcript read or uploaded
anywhere in this path").

This is the structural reason `launch` ships in the BASE `@trygocode/notify`
package rather than the separate transcript-reading `@trygocode/sync` companion:
the launch endpoint consumes ONLY an explicit, user-handed task (`message`) or a
pre-written checkbox PRD (`prd_markdown`) plus optional repo/branch/runner/ide
labels — it never ingests, reads, or forwards conversation content.

The contract is already structurally enforced (the `extra="forbid"` schema has no
transcript field, and the handler never reads a transcript store). This module
PINS that boundary so a future edit cannot silently smuggle transcript ingestion
into the launch path without a RED test:

A. **Schema admits no transcript-shaped field** — any conversation/transcript/chat
   key on the body is a 422 before the handler runs (the launch seam never sees
   it). `extra="forbid"` is the enforcement; these tests pin it as a SECURITY
   invariant for the specific transcript-shaped names a leaker would try.
B. **The body's field set is exactly the explicit-task allow-list** — introspecting
   `LaunchRequest.model_fields` proves the ONLY accepted inputs are the task /
   PRD / repo-context / labels, and that no field name is conversation-shaped.
C. **The launch-path source reads no transcript store** — the source of the
   `notify_launch` route + the `_launch_loop` seam + the `LaunchRequest` model
   references none of the transcript/conversation-store read primitives (no
   `~/.cursor` / `~/.claude` walk, no `ide_chats` / `event_store` / `get_events`
   / `read_transcript` / `chat_history` ingestion).
D. **A valid launch carries only the explicit task** — the body the seam receives
   exposes the task string and labels, and the model has no attribute that could
   hold conversation content.

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a real
SQLite session factory, a recording seam in place of the (not-yet-built) loop
spawn. No Firebase, no real JWT.
"""
from __future__ import annotations

import inspect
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
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers (mirror test_notify_launch_skeleton.py)
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _RecordingLaunch:
    """Stand-in for the (not-yet-built) loop spawn. Captures the keyword args
    `_launch_loop` is called with so a test can assert the body carried ONLY the
    explicit task — never a transcript."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, *, user_id: str, body, session_factory) -> dict[str, Any]:
        self.calls.append({'user_id': user_id, 'body': body})
        return {'loop_id': 'loop-xyz', 'project_id': 'conv-xyz'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-no-transcript.db'))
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


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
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


def _launch(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


# The explicit-task inputs the launch endpoint is ALLOWED to consume (PRD §3.2 /
# §6: the task string + PRD + optional repo/branch/runner/model/ide labels). The
# launch path must accept NOTHING that could carry conversation content.
_ALLOWED_FIELDS = {
    'message',
    'prd_markdown',
    'prd_filename',
    'selected_repository',
    'branch_suffix',
    'runner_kind',
    'model_override',
    'ide',
}

# Field names a transcript-exfiltration shape would try to add to the body.
_TRANSCRIPT_SHAPED_FIELDS = [
    'transcript',
    'conversation',
    'conversation_history',
    'conversation_id',
    'chat',
    'chat_history',
    'chat_log',
    'messages',
    'history',
    'context',
    'events',
    'ide_chat',
    'ide_context',
    'session_transcript',
]

# Substrings that, if present in the launch-path SOURCE, would indicate the code
# reads/uploads conversation content. `conversation` alone is NOT here — it
# appears legitimately in docstrings ("the user's per-user OpenHands
# conversation/sandbox") and the future server-generated conversation id (T3);
# these are transcript-READING primitives specifically.
_FORBIDDEN_SOURCE_TOKENS = [
    'transcript',
    'chat_history',
    'chat_log',
    'read_transcript',
    'conversation_store',
    'event_store',
    'get_events',
    'load_conversation',
    'message_store',
    'ide_chats',
    '.cursor',
    '.claude',
]


# ==========================================================================
# A. Schema admits no transcript-shaped field (§7 #7 / §2 / §6)
# ==========================================================================


@pytest.mark.parametrize('field', _TRANSCRIPT_SHAPED_FIELDS)
def test_transcript_shaped_field_rejected_422(tmp_path, monkeypatch, field):
    """A body carrying any transcript/conversation/chat-shaped key is a 422 before
    the handler runs — the launch seam never sees it. `extra="forbid"` makes the
    "read no conversation content" promise structural: a leaker cannot even
    PRESENT a transcript field, let alone have it forwarded (PRD §7 #7)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', **{field: 'leaked conversation content'},
    )

    assert resp.status_code == 422
    assert seam.calls == []  # transcript field never reached the spawn


# ==========================================================================
# B. The body's field set is exactly the explicit-task allow-list (§6)
# ==========================================================================


def test_launch_request_fields_are_exactly_the_explicit_task_allowlist():
    """`LaunchRequest` accepts EXACTLY the explicit-task inputs — no transcript /
    conversation / chat field exists on the model at all. Pinning the exact field
    set means a future edit that adds a conversation-content field is caught here
    (PRD §6: "reads NO conversation content — only the explicit task string")."""
    assert set(notify_routes.LaunchRequest.model_fields) == _ALLOWED_FIELDS


def test_no_launch_request_field_is_conversation_shaped():
    """Defence-in-depth on top of the exact-set pin: no accepted field name is
    transcript/conversation/chat/history-shaped. (`message` is the explicit task
    string the user hands the loop, not a chat MESSAGE store — it is the single
    free-text task input, asserted present and singular.)"""
    fields = set(notify_routes.LaunchRequest.model_fields)
    conversation_shaped = {
        name
        for name in fields
        for token in ('transcript', 'conversation', 'chat', 'history')
        if token in name.lower()
    }
    assert conversation_shaped == set(), (
        f'launch body has conversation-shaped field(s): {conversation_shaped}'
    )
    # The ONLY free-text task input is `message` (the explicit task the user
    # hands the loop) — exactly one, so there is no second narrative/chat sink.
    assert 'message' in fields


# ==========================================================================
# C. The launch-path source reads no transcript store (§7 #7 / §6)
# ==========================================================================


def test_launch_path_source_reads_no_transcript_store():
    """The launch route + the `_launch_loop` seam + the `LaunchRequest` model
    reference NONE of the transcript/conversation-store read primitives. This
    catches a future edit that wires conversation ingestion into the launch path
    (e.g. reading `~/.cursor` / an `ide_chats` store) — exactly what §6 forbids
    in the base package."""
    src = '\n'.join(
        inspect.getsource(obj)
        for obj in (
            notify_routes.notify_launch,
            notify_routes._launch_loop,
            notify_routes.LaunchRequest,
        )
    ).lower()

    offenders = [tok for tok in _FORBIDDEN_SOURCE_TOKENS if tok in src]
    assert offenders == [], (
        f'launch path source references transcript-read primitive(s): {offenders}'
    )


def test_mint_helper_reads_no_transcript_store():
    """The OH-JWT mint bridge (`loop_oh_jwt`), the only other module on the launch
    path, also touches no transcript store — it reads ONLY the signing secret
    from the environment and emits a token."""
    from openhands.server.push import loop_oh_jwt

    src = inspect.getsource(loop_oh_jwt).lower()
    offenders = [tok for tok in _FORBIDDEN_SOURCE_TOKENS if tok in src]
    assert offenders == [], (
        f'mint helper references transcript-read primitive(s): {offenders}'
    )


# ==========================================================================
# D. A valid launch carries only the explicit task (§6)
# ==========================================================================


def test_valid_launch_body_carries_only_explicit_task(tmp_path, monkeypatch):
    """A valid authed launch reaches the seam carrying the explicit task + labels
    and NOTHING else — the model has no attribute that could hold conversation
    content, so there is nothing transcript-shaped to forward downstream."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='refactor the auth module', selected_repository='acme/widgets',
        ide='cursor',
    )

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    body = seam.calls[0]['body']
    # The body model exposes exactly the explicit-task fields — no transcript sink.
    assert set(type(body).model_fields) == _ALLOWED_FIELDS
    assert body.message == 'refactor the auth module'
    assert body.selected_repository == 'acme/widgets'
    assert body.ide == 'cursor'
    # The dumped payload contains only the explicit-task keys — never a transcript.
    assert set(body.model_dump().keys()) == _ALLOWED_FIELDS
