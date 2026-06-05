"""git_conflict deep-link FCM push tests (Pull-Before-Push PRD §3/§4).

Covers the wiring this task adds: shaping the ``git_conflict`` notification +
deep-link payload from a sandbox-push :class:`ConflictInfo` and dispatching it
through the shared :class:`PushDispatcher`.

What is asserted (the "payload shape the app expects"):

* The wire ``data`` block carries the routing keys the existing Flutter decoder
  reads (``conversation_id`` + ``kind``) PLUS the §4 deep-link extras
  (``repo_key`` / ``branch`` / ``remote`` / ``conflicting_files``).
* ``kind`` is exactly ``git_conflict`` (an accepted dispatcher kind, no alias).
* ``conflicting_files`` is a JSON array STRING that round-trips back to the
  original file list — the same representation the REST API + the
  ``ConversationConflict.conflicting_files_json`` column use.
* The whole ``data`` block is string-only (FCM HTTP v1 constraint).
* A structured extra can NEVER overwrite a reserved routing key.
* The push fans out to BOTH the topic and direct-device legs with the payload.
* The sync ``enqueue_conflict_push`` seam dispatches, and swallows faults so a
  push failure can never abort the agent turn (PRD §4).
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any, Coroutine

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    ACCEPTED_KINDS,
    CONFLICT_KINDS,
    TOPIC_PREFIX,
    PushDispatcher,
    build_payload,
)
from openhands.server.push.conflict_push import (  # noqa: E402
    CONFLICT_DATA_KEY_BRANCH,
    CONFLICT_DATA_KEY_FILES,
    CONFLICT_DATA_KEY_REMOTE,
    CONFLICT_DATA_KEY_REPO,
    GIT_CONFLICT_KIND,
    build_conflict_copy,
    build_conflict_push_data,
    dispatch_conflict_push,
    make_conflict_push_enqueuer,
)
from openhands.server.push.sandbox_push import ConflictInfo  # noqa: E402


# --------------------------------------------------------------------------
# Helpers / fakes (shape-matched to the other dispatcher tests)
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Async stand-in for ``fcm_client.FCMClient`` snapshotting every send."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


class _RaisingFCMClient:
    """FCM client whose send always raises — exercises the swallow path."""

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        raise RuntimeError('boom')


def _make_config() -> PushConfig:
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


_CONVERSATION_ID = '550e8400-e29b-41d4-a716-446655440000'
_USER_ID = 'user-a'
_FILES = ('lib/main.dart', 'server/app.py')


def _conflict(
    *,
    conversation_id: str | None = _CONVERSATION_ID,
    repo_key: str | None = 'gh:acme/widgets',
    branch: str | None = 'main',
    remote: str | None = 'origin',
    files: tuple[str, ...] = _FILES,
) -> ConflictInfo:
    return ConflictInfo(
        conversation_id=conversation_id,
        user_id=_USER_ID,
        repo_key=repo_key,
        branch=branch,
        remote=remote,
        conflicting_files=files,
    )


def _run_now(coro: Coroutine[Any, Any, Any]) -> None:
    """Injected runner for the enqueuer — run the coroutine to completion."""
    asyncio.run(coro)


# --------------------------------------------------------------------------
# build_conflict_push_data — the deep-link extras
# --------------------------------------------------------------------------


def test_build_conflict_push_data_carries_every_section_4_field():
    data = build_conflict_push_data(_conflict())
    assert data[CONFLICT_DATA_KEY_REPO] == 'gh:acme/widgets'
    assert data[CONFLICT_DATA_KEY_BRANCH] == 'main'
    assert data[CONFLICT_DATA_KEY_REMOTE] == 'origin'
    # conflicting_files is a JSON array STRING that round-trips to the list.
    assert isinstance(data[CONFLICT_DATA_KEY_FILES], str)
    assert json.loads(data[CONFLICT_DATA_KEY_FILES]) == list(_FILES)


def test_build_conflict_push_data_is_string_only():
    data = build_conflict_push_data(_conflict())
    for key, value in data.items():
        assert isinstance(key, str)
        assert type(value) is str, f'data[{key!r}] is {type(value).__name__}, not str'


def test_build_conflict_push_data_always_has_files_key_even_when_empty():
    data = build_conflict_push_data(_conflict(files=()))
    # The client can always read the key; an empty conflict serialises to "[]".
    assert data[CONFLICT_DATA_KEY_FILES] == '[]'
    assert json.loads(data[CONFLICT_DATA_KEY_FILES]) == []


def test_build_conflict_push_data_omits_unknown_optional_fields():
    data = build_conflict_push_data(
        _conflict(repo_key=None, branch=None, remote=None)
    )
    assert CONFLICT_DATA_KEY_REPO not in data
    assert CONFLICT_DATA_KEY_BRANCH not in data
    assert CONFLICT_DATA_KEY_REMOTE not in data
    # files is still present (always-on contract).
    assert CONFLICT_DATA_KEY_FILES in data


# --------------------------------------------------------------------------
# build_conflict_copy — notification title/body
# --------------------------------------------------------------------------


def test_build_conflict_copy_titles_and_templated_body():
    title, body = build_conflict_copy(_conflict())
    assert title == 'Push needs a merge'
    assert 'gh:acme/widgets' in body
    assert 'main' in body
    assert 'resolve' in body.lower()


def test_build_conflict_copy_falls_back_when_repo_branch_unknown():
    title, body = build_conflict_copy(_conflict(repo_key=None, branch=None))
    assert title == 'Push needs a merge'
    assert body  # non-empty even with unknown repo/branch


# --------------------------------------------------------------------------
# kind contract
# --------------------------------------------------------------------------


def test_git_conflict_kind_is_an_accepted_dispatcher_kind():
    assert GIT_CONFLICT_KIND == 'git_conflict'
    assert GIT_CONFLICT_KIND in CONFLICT_KINDS
    assert GIT_CONFLICT_KIND in ACCEPTED_KINDS


# --------------------------------------------------------------------------
# build_payload — reserved keys can't be clobbered by an extra
# --------------------------------------------------------------------------


def test_data_extra_cannot_override_reserved_routing_keys():
    message = build_payload(
        conversation_id=_CONVERSATION_ID,
        kind=GIT_CONFLICT_KIND,
        title='T',
        body='B',
        target={'topic': 'conversations.x'},
        data_extra={
            'conversation_id': 'HACKED',
            'kind': 'HACKED',
            'title': 'HACKED',
            'body': 'HACKED',
            CONFLICT_DATA_KEY_FILES: '[]',
        },
    )
    data = message['data']
    assert data['conversation_id'] == _CONVERSATION_ID
    assert data['kind'] == GIT_CONFLICT_KIND
    assert data['title'] == 'T'
    assert data['body'] == 'B'
    # The non-reserved extra still made it through.
    assert data[CONFLICT_DATA_KEY_FILES] == '[]'


def test_build_payload_without_data_extra_is_unchanged():
    message = build_payload(
        conversation_id=_CONVERSATION_ID,
        kind='finished',
        title=None,
        body=None,
        target={'topic': 'conversations.x'},
    )
    assert message['data'] == {
        'conversation_id': _CONVERSATION_ID,
        'kind': 'finished',
    }
    assert 'notification' not in message


# --------------------------------------------------------------------------
# dispatch_conflict_push — end-to-end payload via the dispatcher
# --------------------------------------------------------------------------


def _dispatch_topic_only(conflict: ConflictInfo) -> dict[str, Any]:
    """Drive ``dispatch_conflict_push`` with the direct leg disabled, return
    the single topic message that hit the (mocked) FCM client."""
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )
    sent = asyncio.run(dispatch_conflict_push(dispatcher, conflict))
    assert sent == 1
    assert len(fcm.calls) == 1
    return fcm.calls[0]


def test_dispatch_emits_full_deep_link_payload():
    message = _dispatch_topic_only(_conflict())
    assert message['topic'] == f'{TOPIC_PREFIX}{_CONVERSATION_ID}'
    data = message['data']
    assert data['conversation_id'] == _CONVERSATION_ID
    assert data['kind'] == GIT_CONFLICT_KIND
    assert data[CONFLICT_DATA_KEY_REPO] == 'gh:acme/widgets'
    assert data[CONFLICT_DATA_KEY_BRANCH] == 'main'
    assert data[CONFLICT_DATA_KEY_REMOTE] == 'origin'
    assert json.loads(data[CONFLICT_DATA_KEY_FILES]) == list(_FILES)
    # Tray notification block present (title/body set). The OS-rendered title
    # is decorated server-side with the per-kind status emoji (`git_conflict`
    # → 🔀); no source label (git_conflict carries no IDE `data.source`).
    assert message['notification']['title'] == '🔀 Push needs a merge'


def test_dispatch_payload_data_block_is_string_only():
    message = _dispatch_topic_only(_conflict())
    for key, value in message['data'].items():
        assert isinstance(key, str)
        assert type(value) is str, f'data[{key!r}] is {type(value).__name__}, not str'


def test_dispatch_noop_without_conversation_id():
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )
    sent = asyncio.run(
        dispatch_conflict_push(dispatcher, _conflict(conversation_id=None))
    )
    assert sent == 0
    assert fcm.calls == []


def test_dispatch_fans_out_to_topic_and_direct_legs():
    """With device tokens present the payload reaches both legs identically."""
    fcm = _RecordingFCMClient()

    class _Factory:
        def __call__(self) -> Any:  # pragma: no cover - exercised via dispatcher
            raise AssertionError('session_factory should be patched, not called')

    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=_Factory(),
    )

    async def _fake_tokens(_user_id: str) -> list[str]:
        return ['tok-direct-1']

    # Patch the token lookup so we don't need a real DB.
    dispatcher._list_tokens_for_user = _fake_tokens  # type: ignore[assignment]

    sent = asyncio.run(dispatch_conflict_push(dispatcher, _conflict()))
    assert sent == 2  # topic + one direct
    # one topic message + one token message
    assert {('topic',), ('token',)} == {
        tuple(k for k in ('topic', 'token') if k in c) for c in fcm.calls
    }
    for call in fcm.calls:
        assert call['data']['kind'] == GIT_CONFLICT_KIND
        assert json.loads(call['data'][CONFLICT_DATA_KEY_FILES]) == list(_FILES)


# --------------------------------------------------------------------------
# make_conflict_push_enqueuer — the sync seam
# --------------------------------------------------------------------------


def test_enqueuer_dispatches_via_injected_runner():
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )
    enqueue = make_conflict_push_enqueuer(dispatcher, runner=_run_now)
    enqueue(_conflict())
    assert len(fcm.calls) == 1
    assert fcm.calls[0]['data']['kind'] == GIT_CONFLICT_KIND


def test_enqueuer_swallows_dispatch_faults():
    """A push fault must never propagate into the (sync) turn path."""
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=_RaisingFCMClient(),
        session_factory=None,
    )
    enqueue = make_conflict_push_enqueuer(dispatcher, runner=_run_now)
    # The dispatcher itself swallows FCM faults, so this returns cleanly; the
    # outer try is the belt-and-braces guard. Either way: no exception escapes.
    enqueue(_conflict())


def test_enqueuer_swallows_runner_faults():
    """If the runner itself raises, the seam still must not propagate it."""
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    def _boom(coro: Coroutine[Any, Any, Any]) -> None:
        coro.close()  # avoid un-awaited warning, then fail
        raise RuntimeError('runner exploded')

    enqueue = make_conflict_push_enqueuer(dispatcher, runner=_boom)
    enqueue(_conflict())  # must not raise
    assert fcm.calls == []
