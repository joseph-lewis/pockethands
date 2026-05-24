"""Retry-with-backoff test for `openhands.server.push.dispatcher` (T-FCM-S13).

PRD: `.ralph/prd.md` §5.6 (partial failures must NOT abort the broadcast)
and the T-FCM-S6 acceptance criterion in the tracker — "Retry-with-backoff
on FCM 5xx (3 attempts, exponential 1s/2s/4s)".

Acceptance gate per tracker T-FCM-S13 verbatim: mock FCM to return 503
twice then 200, assert the dispatcher retried, succeeded on attempt 3,
total 3 calls.

This file stays narrowly scoped to the *retry policy*. The topic-leg
fan-out contract lives in `test_dispatcher_topic_send.py` (T-FCM-S11),
the direct-leg fan-out arithmetic lives in `test_dispatcher_direct_send.py`
(T-FCM-S12), the unconfigured no-op lives in `test_dispatcher_unconfigured.py`
(T-FCM-S14). To isolate the retry behaviour to a single logical send the
dispatcher is built with `session_factory=None` so `_list_tokens_for_user`
returns `[]` and only the topic leg fires — giving us exactly one
`_send_with_retry` invocation to inspect.

The dispatcher's `sleep=` constructor seam is overridden with a recorder
so the test doesn't actually wait 1+2 seconds wall-clock and so we can
also pin the backoff schedule (the *between-attempts* delays) without
re-deriving it.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    DEFAULT_BACKOFF_SCHEDULE_S,
    DEFAULT_MAX_ATTEMPTS,
    PushDispatcher,
)
from openhands.server.push.fcm_client import FCMSendError  # noqa: E402


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _ScriptedFCMClient:
    """Async stand-in for `fcm_client.FCMClient` driven by a scripted result list.

    On each `send()` call, pops the next entry from `script`:
      - `int` ≥ 400 → raise `FCMSendError(status_code=that_int, body="…")`
      - any other value → treat as a successful response body (returned as-is).

    Mirrors the recording-stand-ins in `test_dispatcher_topic_send.py` /
    `test_dispatcher_direct_send.py` so payload-shape and call-count
    assertions stay consistent across the three dispatcher tests.
    """

    def __init__(self, script: list[Any]) -> None:
        self.script: list[Any] = list(script)
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        if not self.script:
            raise AssertionError(
                f'_ScriptedFCMClient.send called more times than scripted '
                f'(call #{len(self.calls)}); script is exhausted'
            )
        outcome = self.script.pop(0)
        if isinstance(outcome, int) and outcome >= 400:
            raise FCMSendError(outcome, f'scripted-{outcome}')
        return outcome if isinstance(outcome, dict) else {
            'name': f'projects/test/messages/{len(self.calls)}'
        }


def _make_config() -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` is True.

    The dispatcher's `fcm_enabled` gate is `config.fcm_enabled AND
    fcm_client is not None`. `PushConfig.fcm_enabled` returns True iff
    `service_account is not None`, so we hand it a trivially-valid mapping.
    No file IO, no real service-account JSON.
    """
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched in this test
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


class _SleepRecorder:
    """No-op async sleep that records the delays it was asked to honour.

    The dispatcher takes `sleep=` as a constructor seam (`async def
    f(seconds) -> None`); production wires `asyncio.sleep`, tests wire
    this. Records (in order) every delay value so the test can pin the
    *schedule* on top of just the *call count*.
    """

    def __init__(self) -> None:
        self.delays: list[float] = []

    async def __call__(self, seconds: float) -> None:
        self.delays.append(seconds)


# --------------------------------------------------------------------------
# Retry acceptance gate
# --------------------------------------------------------------------------


def test_503_503_then_200_succeeds_on_attempt_3_with_3_total_calls():
    """503 → 503 → 200 must succeed on attempt 3 with exactly 3 FCM calls.

    This is the T-FCM-S13 tracker assertion verbatim. The dispatcher's
    `_send_with_retry` loop must:
      - call `fcm_client.send` 3 times total,
      - swallow the first two `FCMSendError(503)` (5xx ⇒ retryable),
      - return True (success) when the third call returns,
      - and surface that success as a count of 1 from `send_for_event`
        (1 topic send succeeded, no direct sends because session_factory=None).
    """
    fcm = _ScriptedFCMClient([503, 503, {'name': 'projects/test/messages/ok'}])
    sleep = _SleepRecorder()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        sleep=sleep,
    )

    sends = asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
            title='Agent finished',
            body='5 files changed',
        )
    )

    assert len(fcm.calls) == 3, (
        f'expected exactly 3 FCM calls (2 retries + 1 success); '
        f'got {len(fcm.calls)}'
    )
    assert sends == 1, (
        f'expected 1 successful send (topic leg succeeded on attempt 3); '
        f'got {sends}'
    )
    # Script is fully consumed → no extra calls beyond the scripted 3.
    assert fcm.script == []


def test_retry_honours_exponential_backoff_schedule_between_attempts():
    """Between-attempt sleeps follow the documented exponential schedule.

    The dispatcher's `DEFAULT_BACKOFF_SCHEDULE_S` is `(1.0, 2.0, 4.0)` and
    `DEFAULT_MAX_ATTEMPTS` is 3. With max_attempts=3, only the first two
    schedule entries actually fire — between attempts 1→2 and 2→3 — and
    the third entry is documented as the doubling pattern for callers who
    bump `max_attempts` to 4. The 503/503/200 path therefore must sleep
    exactly twice: 1.0s then 2.0s.

    Pinning this on top of the call count protects against a future
    refactor that quietly drops the backoff (e.g. zeros the schedule)
    while still passing the bare retry-count gate.
    """
    fcm = _ScriptedFCMClient([503, 503, {'name': 'ok'}])
    sleep = _SleepRecorder()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        sleep=sleep,
    )

    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
        )
    )

    # 3 attempts ⇒ 2 between-attempt sleeps. First two entries of the
    # default schedule, in order.
    assert sleep.delays == [
        DEFAULT_BACKOFF_SCHEDULE_S[0],
        DEFAULT_BACKOFF_SCHEDULE_S[1],
    ]
    # Sanity-pin the default itself so a future refactor that flattens
    # the schedule (e.g. (0, 0, 0)) breaks here too, not silently.
    assert DEFAULT_MAX_ATTEMPTS == 3
    assert DEFAULT_BACKOFF_SCHEDULE_S == (1.0, 2.0, 4.0)


def test_non_retryable_4xx_fails_immediately_without_retry_or_sleep():
    """A 4xx response is permanent — no retry, no sleep, no false success.

    Per PRD §5.6 and dispatcher.py's `_RETRYABLE_STATUS_FLOOR=500`, a 4xx
    is a permanent failure for the target (typically a stale or malformed
    token) and must not consume retry budget. Asserts: exactly 1 FCM call,
    zero sleeps recorded, and `send_for_event` returns 0 (the topic leg
    failed and there are no direct legs).
    """
    fcm = _ScriptedFCMClient([400])
    sleep = _SleepRecorder()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        sleep=sleep,
    )

    sends = asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
        )
    )

    assert len(fcm.calls) == 1
    assert sleep.delays == []
    assert sends == 0


def test_max_attempts_exhausted_all_5xx_gives_up_after_three_calls():
    """Three consecutive 5xx errors exhausts the retry budget cleanly.

    Mirrors the success path's call-count assertion in reverse: when every
    attempt fails with a retryable status the dispatcher must do exactly
    `DEFAULT_MAX_ATTEMPTS` calls (3), sleep `max_attempts - 1` times
    (2), then give up — returning 0 successful sends WITHOUT raising.
    §5.6 explicitly requires that a poisoned target does not abort the
    surrounding broadcast.
    """
    fcm = _ScriptedFCMClient([503, 503, 503])
    sleep = _SleepRecorder()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        sleep=sleep,
    )

    sends = asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
        )
    )

    assert len(fcm.calls) == DEFAULT_MAX_ATTEMPTS == 3
    # Between-attempt sleeps: max_attempts - 1 = 2, in schedule order.
    assert sleep.delays == [
        DEFAULT_BACKOFF_SCHEDULE_S[0],
        DEFAULT_BACKOFF_SCHEDULE_S[1],
    ]
    assert sends == 0
