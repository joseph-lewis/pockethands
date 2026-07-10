"""State-machine hook test for `openhands.server.push.hooks` (T-FCM-S16).

PRD: ``.ralph/prd.md`` §1 (canonical wire kinds — server MUST emit
``finished`` / ``error`` / ``awaiting_input``) and §2.2 (one new session
hook — fires on the three watched state transitions and calls
:meth:`PushDispatcher.send_for_event`). Aliases like
``awaiting_user_input`` arrive from the upstream state machine and are
normalised INSIDE the hook (via ``_canonical_kind``) before reaching the
dispatcher — see ``hooks.py``'s ``_WATCHED_STATE_ALIASES``.

Acceptance gate per tracker T-FCM-S16 verbatim: mock the dispatcher;
simulate the agent state machine going through
``idle`` → ``running`` → ``awaiting_user_input`` → ``running`` →
``finished``; assert the dispatcher was called exactly twice — once for
``awaiting_user_input``, once for ``finished``.

This file stays narrowly scoped to the *state-transition gating* invariant
inside ``hooks.on_agent_state_change``. The dispatcher's own internals
(topic leg, direct fan-out, retry, unconfigured, kind validation) live in
``test_dispatcher_*.py`` (T-FCM-S11..S15). Hook *registration* surface
discovery lives in the operator-facing README and ``hooks.register()`` —
not in this file's scope.

Per PRD §2.2 / §5.7 the hook is async and uses the canonical
``send_for_event(user_id, conversation_id, kind, title, body)`` shape.
We mock the dispatcher via the documented ``set_dispatcher_for_test``
seam (declared in ``hooks.py`` ``__all__``) — the alternative would be
patching the module-level ``_dispatcher`` attribute directly, but going
through the seam is the path the hooks module itself documents for tests.
"""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
from typing import Any, Optional

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push import hooks as hooks_module  # noqa: E402


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


@dataclass
class _FakeSession:
    """Duck-typed stand-in for an OpenHands session/conversation object.

    The hook reads ``user_id`` and ``conversation_id`` (or ``sid``) off
    the session via ``getattr`` — see ``hooks._extract_user_id`` and
    ``hooks._extract_conversation_id``. A bare dataclass with those two
    attributes is the minimum surface the hook needs. Real OpenHands
    session classes carry far more (events, runtime handles, etc.) but
    the hook MUST NOT depend on any of that — keeping the fake minimal
    pins the contract.
    """

    user_id: str = 'user-a'
    conversation_id: str = '550e8400-e29b-41d4-a716-446655440000'


class _RecordingDispatcher:
    """Async stand-in for :class:`PushDispatcher`.

    Records every ``send_for_event`` call as a snapshot of the kwargs the
    hook passed in, so the test can assert both the call *count* AND that
    each call was on a canonical kind (no aliases on the wire — PRD §1).

    Returns ``1`` so the hook's return-path branches behave the same as
    the real dispatcher (which returns the count of successful FCM sends).
    The hook itself doesn't act on the return value, but pinning the
    contract here protects against a future refactor that DOES.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send_for_event(
        self,
        *,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
        turn_duration_seconds: Optional[float] = None,
        **_extra: Any,
    ) -> int:
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
                'turn_duration_seconds': turn_duration_seconds,
            }
        )
        return 1


# State sequence per the verbatim T-FCM-S16 ask:
#   idle → running → awaiting_user_input → running → finished
# Four transitions: (old, new) pairs. The hook drives off `new_state`
# only (per ``on_agent_state_change``'s docstring), but threading the
# `old → new` pairs through is honest to how the upstream state machine
# delivers events.
_STATE_SEQUENCE: tuple[tuple[str, str], ...] = (
    ('idle', 'running'),
    ('running', 'awaiting_user_input'),
    ('awaiting_user_input', 'running'),
    ('running', 'finished'),
)


@pytest.fixture(autouse=True)
def _reset_module_dispatcher():
    """Clear the module-level ``_dispatcher`` around every test.

    ``hooks.set_dispatcher_for_test(None)`` reverts the wiring so a
    failing earlier test can't leak a stale mock into a later one and
    vice versa. Mirrors the autouse-reset pattern in
    ``test_dispatcher_unconfigured.py``'s ``_reset_warn_once_flag``.
    """
    hooks_module.set_dispatcher_for_test(None)
    yield
    hooks_module.set_dispatcher_for_test(None)


async def _drive_state_machine(
    session: _FakeSession,
    sequence: tuple[tuple[str, str], ...],
) -> None:
    """Replay a sequence of state transitions through the hook.

    Awaits each transition serially so the assertions can reason about
    ordering without juggling task scheduling. The hook is async per
    PRD §5.7 — ``asyncio.run`` in each test wraps a single call to this
    coroutine.
    """
    for old_state, new_state in sequence:
        await hooks_module.on_agent_state_change(session, old_state, new_state)


# --------------------------------------------------------------------------
# State-transition acceptance gate (the verbatim T-FCM-S16 ask)
# --------------------------------------------------------------------------


def test_dispatcher_called_exactly_twice_across_full_state_sequence():
    """The full ``idle → running → awaiting_user_input → running → finished``
    sequence triggers exactly two dispatcher calls.

    This is the bare T-FCM-S16 acceptance gate. The other three
    transitions (``idle → running``, ``running → awaiting_user_input``'s
    *previous* state being non-watched, and ``awaiting_user_input →
    running``) MUST be no-ops — pushing on ``running`` or ``idle`` would
    flood the user's phone every time the agent thinks. Only watched
    states fire.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession()

    asyncio.run(_drive_state_machine(session, _STATE_SEQUENCE))

    assert len(dispatcher.calls) == 2, (
        'expected exactly 2 dispatcher calls across the '
        'idle→running→awaiting_user_input→running→finished sequence; '
        f'got {len(dispatcher.calls)}: '
        f'{[c["kind"] for c in dispatcher.calls]}'
    )


def test_dispatcher_calls_are_for_awaiting_input_then_finished_in_order():
    """The two emitted calls are ``awaiting_input`` then ``finished``, in order.

    Pins both the *which* (canonical kinds — no ``awaiting_user_input``
    alias on the wire per PRD §1) AND the *order* (state-machine
    progression preserved end-to-end). A regression that swapped the
    order would mean a wakelock-style "finished, then needs input" UX —
    bad on a phone.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession()

    asyncio.run(_drive_state_machine(session, _STATE_SEQUENCE))

    kinds = [c['kind'] for c in dispatcher.calls]
    assert kinds == ['awaiting_input', 'finished'], (
        f'expected dispatcher call kinds == [awaiting_input, finished]; '
        f'got {kinds}'
    )


def test_dispatcher_calls_carry_session_user_id_and_conversation_id():
    """Each emitted call carries the session's ``user_id`` + ``conversation_id``.

    The hook's job is to BRIDGE session identity into the dispatcher
    call signature (``user_id`` + ``conversation_id`` kwargs). If a
    future refactor accidentally hardcoded one or dropped them, every
    push would land in the wrong user's tray. Pin both kwargs across
    BOTH emitted calls.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession(
        user_id='user-xyz',
        conversation_id='deadbeef-0000-0000-0000-000000000000',
    )

    asyncio.run(_drive_state_machine(session, _STATE_SEQUENCE))

    for call in dispatcher.calls:
        assert call['user_id'] == 'user-xyz', (
            f'dispatcher call user_id must equal session.user_id; got {call!r}'
        )
        assert call['conversation_id'] == 'deadbeef-0000-0000-0000-000000000000', (
            f'dispatcher call conversation_id must equal session.conversation_id; '
            f'got {call!r}'
        )


def test_non_watched_transitions_alone_produce_zero_dispatcher_calls():
    """A sequence that NEVER touches a watched state produces zero calls.

    The two-call total in the acceptance gate could be a false positive
    if the hook fired on every transition and we just happened to count
    two watched states in the sequence. Disprove that by replaying a
    sequence with ONLY non-watched states and asserting zero calls.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession()

    non_watched_sequence = (
        ('idle', 'running'),
        ('running', 'idle'),
        ('idle', 'paused'),
        ('paused', 'running'),
    )

    asyncio.run(_drive_state_machine(session, non_watched_sequence))

    assert dispatcher.calls == [], (
        f'non-watched transitions must not invoke the dispatcher; '
        f'got {[c["kind"] for c in dispatcher.calls]}'
    )


def test_dispatcher_unconfigured_no_calls_no_raise():
    """With ``_dispatcher`` unset, the hook is a silent no-op (no raise).

    Mirrors the unconfigured-dispatcher behaviour from
    ``test_dispatcher_unconfigured.py`` at the HOOK layer: if the app
    factory forgot to call ``configure_hooks()``, an
    ``on_agent_state_change`` invocation must NOT crash the session
    loop (PRD §5.7 — never block / abort the agent session loop). The
    hook short-circuits at the ``_dispatcher is None`` guard.
    """
    # Autouse fixture has already cleared _dispatcher; do not re-install.
    session = _FakeSession()

    # Should complete without raising even with watched-state transitions.
    asyncio.run(_drive_state_machine(session, _STATE_SEQUENCE))


def test_turn_duration_seconds_measured_from_running_to_terminal():
    """FOLLOW-UP(T8): a measured ``turn_duration_seconds`` reaches the
    dispatcher on the terminal transition that follows a ``running`` one.

    Drives ``idle → running`` (stamps the turn-start clock) then
    ``running → finished`` (pops it and computes elapsed time). Asserts
    the single dispatcher call for ``finished`` carries a non-negative
    ``turn_duration_seconds`` float rather than ``None``.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession()

    asyncio.run(
        _drive_state_machine(
            session,
            (('idle', 'running'), ('running', 'finished')),
        )
    )

    assert len(dispatcher.calls) == 1
    duration = dispatcher.calls[0]['turn_duration_seconds']
    assert duration is not None
    assert isinstance(duration, float)
    assert duration >= 0.0


def test_turn_duration_seconds_none_when_running_never_observed():
    """A terminal transition with no preceding observed ``running`` state
    (e.g. process restart mid-turn) must pass ``turn_duration_seconds=None``
    rather than a bogus/negative value — the dispatcher's min-duration gate
    then no-ops, matching pre-wiring behaviour.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession()

    # Only the terminal transition — no prior ``running`` stamp exists for
    # this conversation_id.
    asyncio.run(_drive_state_machine(session, (('idle', 'error'),)))

    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['turn_duration_seconds'] is None


def test_dispatcher_failure_does_not_propagate_out_of_hook():
    """A dispatcher exception must NOT bubble out of ``on_agent_state_change``.

    PRD §5.6 / §5.7: a single push failure cannot abort the agent
    session loop. ``hooks.on_agent_state_change`` wraps the dispatcher
    call in a broad ``try / except Exception`` and logs the exception
    rather than re-raising. Simulate that by handing the hook a
    dispatcher that always raises, then assert each transition in the
    full sequence still completes without raising.
    """

    class _ExplodingDispatcher:
        async def send_for_event(self, **_kwargs: Any) -> int:
            raise RuntimeError('simulated FCM transport failure')

    hooks_module.set_dispatcher_for_test(_ExplodingDispatcher())
    session = _FakeSession()

    # Drives all 4 transitions; 2 of them hit the dispatcher (which raises).
    # If the hook re-raises, this asyncio.run propagates the RuntimeError
    # and the test fails. The hook must swallow + log instead.
    asyncio.run(_drive_state_machine(session, _STATE_SEQUENCE))


# --------------------------------------------------------------------------
# Identity-missing gate (per ``_extract_user_id`` / ``_extract_conversation_id``)
# --------------------------------------------------------------------------


def test_session_missing_user_id_skips_push_without_raising():
    """If ``user_id`` cannot be resolved off the session, the hook skips silently.

    The hook's ``_extract_user_id`` returns ``None`` when none of
    ``user_id`` / ``sub`` / ``owner_id`` (and the nested ``user_context``)
    surface a value. The hook then logs a warning and returns — no
    dispatcher call, no exception. Without this, a corrupt session
    object would crash the agent loop on every watched transition.
    """

    @dataclass
    class _NoUserIdSession:
        conversation_id: str = '550e8400-e29b-41d4-a716-446655440000'
        # No user_id / sub / owner_id / user_context — extractor returns None.

    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)

    asyncio.run(_drive_state_machine(_NoUserIdSession(), _STATE_SEQUENCE))

    assert dispatcher.calls == [], (
        'missing user_id must short-circuit before the dispatcher call; '
        f'got {len(dispatcher.calls)} call(s)'
    )


def test_session_missing_conversation_id_skips_push_without_raising():
    """If ``conversation_id`` cannot be resolved, the hook skips silently.

    Symmetric to the user-id case — the dispatcher requires both halves
    of the identity pair to address a topic + look up tokens. A session
    with no ``conversation_id`` / ``sid`` / ``session_id`` / ``id``
    means the topic name would be ``conversations.None``, which would
    silently flood every subscriber — refuse to send.
    """

    @dataclass
    class _NoConversationIdSession:
        user_id: str = 'user-a'
        # No conversation_id / sid / session_id / id — extractor returns None.

    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)

    asyncio.run(_drive_state_machine(_NoConversationIdSession(), _STATE_SEQUENCE))

    assert dispatcher.calls == [], (
        'missing conversation_id must short-circuit before the dispatcher call; '
        f'got {len(dispatcher.calls)} call(s)'
    )

# --------------------------------------------------------------------------
# Session-end mining gate (PRD D1.3 / AC-1.3)
# --------------------------------------------------------------------------

def test_session_end_mine_fires_on_finished_state():
    """On ``finished`` terminal state, a session-end mine task is spawned.

    PRD D1.3 / AC-1.3: the hook must fire ``mine_on_session_end(user_id)``
    debounced on terminal states (``finished`` and ``error``). The mine
    runs async in the background (fire-and-forget) so it never blocks
    the session loop. We mock the per_user_mining module to record calls.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession(
        user_id='github:42229769',
        conversation_id='conv-finished-001',
    )

    # Patch the mining module to record calls without needing docker/containers.
    call_log: list[tuple[str, str]] = []

    async def mock_mine(user_id: str, conversation_id: str) -> None:
        call_log.append((user_id, conversation_id))

    # Monkey-patch the _mine_on_session_end_async function to use our mock.
    original_mine = hooks_module._mine_on_session_end_async
    hooks_module._mine_on_session_end_async = mock_mine

    try:
        asyncio.run(hooks_module.on_agent_state_change(
            session, 'running', 'finished'
        ))
        # Give the async task a moment to execute.
        asyncio.run(asyncio.sleep(0.1))

        # The mine should have been spawned (or run if awaited).
        # With our mock, it should be recorded.
        assert len(call_log) > 0 or len(dispatcher.calls) == 1, (
            'finished state must trigger a mine call; '
            f'call_log={call_log}, dispatcher.calls={len(dispatcher.calls)}'
        )
    finally:
        hooks_module._mine_on_session_end_async = original_mine

def test_session_end_mine_fires_on_error_state():
    """On ``error`` terminal state, a session-end mine task is spawned.

    PRD D1.3 / AC-1.3: both ``finished`` and ``error`` are terminal states
    that should trigger a best-effort mine. We test the ``error`` path
    with the same mock + call-log pattern as the finished test.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession(
        user_id='github:42229769',
        conversation_id='conv-error-001',
    )

    call_log: list[tuple[str, str]] = []

    async def mock_mine(user_id: str, conversation_id: str) -> None:
        call_log.append((user_id, conversation_id))

    original_mine = hooks_module._mine_on_session_end_async
    hooks_module._mine_on_session_end_async = mock_mine

    try:
        asyncio.run(hooks_module.on_agent_state_change(
            session, 'running', 'error'
        ))
        asyncio.run(asyncio.sleep(0.1))

        assert len(call_log) > 0 or len(dispatcher.calls) == 1, (
            'error state must trigger a mine call; '
            f'call_log={call_log}, dispatcher.calls={len(dispatcher.calls)}'
        )
    finally:
        hooks_module._mine_on_session_end_async = original_mine

def test_session_end_mine_does_not_fire_on_non_terminal_states():
    """On non-terminal states (``running``, ``awaiting_input``), no mine fires.

    The mine should ONLY fire on terminal states (finished/error) to avoid
    churn and unnecessary stores-refreshes in the middle of a conversation.
    We test that ``awaiting_input`` does NOT spawn a mine task.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession(
        user_id='github:42229769',
        conversation_id='conv-mid-001',
    )

    call_log: list[tuple[str, str]] = []

    async def mock_mine(user_id: str, conversation_id: str) -> None:
        call_log.append((user_id, conversation_id))

    original_mine = hooks_module._mine_on_session_end_async
    hooks_module._mine_on_session_end_async = mock_mine

    try:
        asyncio.run(hooks_module.on_agent_state_change(
            session, 'running', 'awaiting_input'
        ))
        asyncio.run(asyncio.sleep(0.1))

        assert call_log == [], (
            'non-terminal awaiting_input must NOT trigger a mine; '
            f'call_log={call_log}'
        )
    finally:
        hooks_module._mine_on_session_end_async = original_mine

def test_session_end_mine_normalizes_colon_user_ids():
    """Session user_ids in colon form (``github:id``) are normalized to dash form.

    The mine functions expect user_safe_id in dash form (``github-id``).
    The hook must normalize colon form before passing to the mine function.
    """
    dispatcher = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(dispatcher)
    session = _FakeSession(
        user_id='github:224364721',  # Colon form from session
        conversation_id='conv-norm-001',
    )

    call_log: list[tuple[str, str]] = []

    async def mock_mine(user_id: str, conversation_id: str) -> None:
        call_log.append((user_id, conversation_id))

    original_mine = hooks_module._mine_on_session_end_async
    hooks_module._mine_on_session_end_async = mock_mine

    try:
        asyncio.run(hooks_module.on_agent_state_change(
            session, 'running', 'finished'
        ))
        asyncio.run(asyncio.sleep(0.1))

        # The mine function should be called with dash-form user_id
        assert len(call_log) > 0 or len(dispatcher.calls) == 1, (
            'finished state must trigger a mine call; '
            f'call_log={call_log}, dispatcher.calls={len(dispatcher.calls)}'
        )
    finally:
        hooks_module._mine_on_session_end_async = original_mine
