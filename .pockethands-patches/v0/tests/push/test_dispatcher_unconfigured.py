"""Unconfigured-dispatcher test for `openhands.server.push.dispatcher` (T-FCM-S14).

PRD: `.ralph/prd.md` §2.4 — "Ralph MUST NOT fail the loop if the env var
is unset or the file is missing — instead, the dispatcher should log a
single warning per service start ('FCM not configured — pushes disabled')
and degrade to no-op."

Acceptance gate per tracker T-FCM-S14 verbatim: unset
`FIREBASE_SERVICE_ACCOUNT_JSON_PATH`, call `send_for_event`, assert
returns 0, logs a warning ONCE per process, does NOT raise.

This file stays narrowly scoped to the *unconfigured* code path. The
topic-leg payload contract lives in `test_dispatcher_topic_send.py`
(T-FCM-S11), the direct-leg fan-out arithmetic in
`test_dispatcher_direct_send.py` (T-FCM-S12), the retry policy in
`test_dispatcher_retry.py` (T-FCM-S13).

The "unset env var" condition is realised by passing
`service_account=None` into `PushConfig`, which is exactly what
`get_push_config()` produces when `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`
is missing from the environment (see `config.py::_resolve_service_account_path`
returning `None` for an unset env var). Importing `dispatcher` does not
look at `os.environ` at module load time, so a monkeypatch on the env
var would be a no-op — going through the config object is the honest
path.

The "warn-once-per-process" assertion uses the documented test seam
`_reset_unconfigured_warning` to clear the module-level flag at the
START of every test (so suite-order independence is preserved) and pins
both:

  - exactly one `WARNING`-level record across N calls in the same process,
  - the canonical message text from PRD §2.4 / dispatcher.py.
"""
from __future__ import annotations

import asyncio
import logging
from pathlib import Path

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push import dispatcher as dispatcher_module  # noqa: E402
from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import PushDispatcher  # noqa: E402


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _ExplodingFCMClient:
    """Stand-in FCM client that fails the test if anyone calls `send()`.

    The whole point of the "unconfigured" path is that no FCM send ever
    leaves the process. We pass this client in (instead of `None`) on the
    config-side-unconfigured cases to prove the dispatcher SHORT-CIRCUITS
    on `config.fcm_enabled` rather than relying on `fcm_client is None`
    to do the no-op work. If the dispatcher ever calls `send()`, this
    raises immediately and the test fails.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, object]] = []

    async def send(self, message: dict[str, object]) -> dict[str, object]:
        self.calls.append(dict(message))
        raise AssertionError(
            'FCMClient.send() must not be called when FCM is unconfigured '
            '(PRD §2.4 — degrade to no-op)'
        )


def _make_unconfigured_config() -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` is False.

    Matches what `get_push_config()` returns when
    `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` is unset — `service_account=None`
    and therefore `fcm_enabled` is False. `db_path` is required by the
    dataclass but never read on the unconfigured path.
    """
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched in this test
        service_account_path=None,
        service_account=None,
    )


@pytest.fixture(autouse=True)
def _reset_warn_once_flag():
    """Clear the module-level `_unconfigured_warned` flag around each test.

    The flag deliberately persists for the lifetime of the process so the
    warning prints once per service start (PRD §2.4). The dispatcher module
    exposes `_reset_unconfigured_warning` specifically for this test
    (see dispatcher.py docstring: 'Test seam for T-FCM-S14'). Reset BEFORE
    and AFTER so a failing earlier test can't leak into a later one and
    vice versa.
    """
    dispatcher_module._reset_unconfigured_warning()
    yield
    dispatcher_module._reset_unconfigured_warning()


# --------------------------------------------------------------------------
# Unconfigured acceptance gate
# --------------------------------------------------------------------------


def test_send_for_event_returns_zero_when_unconfigured():
    """A single `send_for_event` call returns 0 and does not raise.

    This is the bare T-FCM-S14 acceptance gate: the dispatcher must
    degrade silently when there is no Firebase service-account JSON
    configured. Zero successful sends is the documented contract — NOT
    an exception, NOT `None`, NOT a partial count.
    """
    dispatcher = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=_ExplodingFCMClient(),
        session_factory=None,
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

    assert sends == 0


def test_send_for_event_when_unconfigured_does_not_call_fcm_client():
    """No FCM transport calls happen when the dispatcher is unconfigured.

    The `_ExplodingFCMClient` raises on `send()`; if it ever gets invoked
    the dispatcher has leaked the "FCM disabled" contract. The
    `fcm_enabled` short-circuit in `send_for_event` must fire BEFORE any
    transport machinery runs — that's why we pass a non-None client here
    rather than relying on `fcm_client=None` to make the assertion vacuous.
    """
    exploding = _ExplodingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=exploding,
        session_factory=None,
    )

    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
        )
    )

    assert exploding.calls == [], (
        'unconfigured dispatcher must NOT invoke fcm_client.send(); '
        f'got {len(exploding.calls)} call(s)'
    )


def test_send_for_event_warns_exactly_once_across_many_calls(caplog):
    """The 'FCM not configured' WARNING fires once per process, not per call.

    PRD §2.4 explicitly says "log a single warning per service start". An
    OpenHands server with FCM unset would otherwise spam its log every
    time the agent state machine transitions through one of the watched
    states (finished/error/awaiting_input). Several calls in a row must
    produce exactly ONE warning record at level WARNING from the
    dispatcher's logger.
    """
    dispatcher = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=None,
        session_factory=None,
    )

    with caplog.at_level(logging.WARNING, logger=dispatcher_module.__name__):
        for _ in range(5):
            sends = asyncio.run(
                dispatcher.send_for_event(
                    user_id='user-a',
                    conversation_id='550e8400-e29b-41d4-a716-446655440000',
                    kind='finished',
                )
            )
            assert sends == 0  # every call still returns 0

    warning_records = [
        rec
        for rec in caplog.records
        if rec.name == dispatcher_module.__name__ and rec.levelno == logging.WARNING
    ]
    assert len(warning_records) == 1, (
        f'expected exactly 1 WARNING across 5 unconfigured sends '
        f'(PRD §2.4 "warn once per process"); got {len(warning_records)}: '
        f'{[r.getMessage() for r in warning_records]}'
    )
    assert 'FCM not configured' in warning_records[0].getMessage()


def test_warn_once_flag_persists_across_independent_dispatcher_instances(caplog):
    """Two separate dispatcher instances still warn only ONCE per process.

    The "once per process" semantics live at the module level on purpose:
    re-instantiating `PushDispatcher` (e.g. on a worker restart inside the
    same Python process) must NOT reset the warning. Two instances, both
    unconfigured, both invoked, produce one combined warning.

    This is a behavioural pin on the module-level flag — if a refactor ever
    moved `_unconfigured_warned` onto the instance, an OpenHands process
    with multiple dispatchers would spam its log on every event.
    """
    d1 = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=None,
        session_factory=None,
    )
    d2 = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=None,
        session_factory=None,
    )

    with caplog.at_level(logging.WARNING, logger=dispatcher_module.__name__):
        asyncio.run(
            d1.send_for_event(
                user_id='user-a',
                conversation_id='550e8400-e29b-41d4-a716-446655440000',
                kind='finished',
            )
        )
        asyncio.run(
            d2.send_for_event(
                user_id='user-b',
                conversation_id='550e8400-e29b-41d4-a716-446655440001',
                kind='error',
            )
        )

    warning_records = [
        rec
        for rec in caplog.records
        if rec.name == dispatcher_module.__name__ and rec.levelno == logging.WARNING
    ]
    assert len(warning_records) == 1, (
        f'expected exactly 1 WARNING across two dispatcher instances; '
        f'got {len(warning_records)}'
    )


def test_unconfigured_send_for_event_does_not_raise_on_canonical_kinds():
    """Every canonical kind takes the no-op path cleanly (no exception).

    Per dispatcher.py, the kind-validation guard runs BEFORE the
    `fcm_enabled` short-circuit. So an unconfigured dispatcher with one of
    the canonical kinds must still complete without raising — proving the
    no-op path isn't accidentally guarded by some other invariant the
    validation guard happens to mask.
    """
    dispatcher = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=None,
        session_factory=None,
    )

    for kind in ('finished', 'error', 'awaiting_input'):
        sends = asyncio.run(
            dispatcher.send_for_event(
                user_id='user-a',
                conversation_id='550e8400-e29b-41d4-a716-446655440000',
                kind=kind,
            )
        )
        assert sends == 0, f'kind={kind!r} should yield 0 sends when unconfigured'


def test_fcm_enabled_property_is_false_when_service_account_missing():
    """`PushDispatcher.fcm_enabled` reads False on the unconfigured path.

    The public property is the contract every caller (hooks.py, routes.py)
    uses to skip pre-flight work like building a payload or fetching tokens
    when FCM is off. Pinning it here protects against an accidental gate
    inversion in a future refactor.
    """
    dispatcher = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=None,
        session_factory=None,
    )
    assert dispatcher.fcm_enabled is False

    # Also: even WITH a non-None fcm_client, an unconfigured config must
    # keep `fcm_enabled` False — the property AND-gates the two.
    dispatcher_with_client = PushDispatcher(
        config=_make_unconfigured_config(),
        fcm_client=_ExplodingFCMClient(),
        session_factory=None,
    )
    assert dispatcher_with_client.fcm_enabled is False
