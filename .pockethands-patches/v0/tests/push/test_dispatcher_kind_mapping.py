"""Kind-mapping test for `openhands.server.push.dispatcher` (T-FCM-S15).

PRD: `.ralph/prd.md` §1 (payload contract — `data.kind` is one of
`finished` / `error` / `awaiting_input`; the Flutter decoder accepts
aliases like `done` / `stopped` / `errored` / `failed` / `needs_input` /
`awaitinginput` defensively, but "SERVER MUST USE THE CANONICAL FORMS —
aliases are a defensive measure, not a contract").

Acceptance gate per tracker T-FCM-S15 verbatim: parametrized test that
each of `finished` / `error` / `awaiting_input` produces a payload whose
`data.kind` is the canonical form (no aliases on the wire).

This file stays narrowly scoped to the *kind canonicalisation* invariant.
The topic-leg payload contract lives in `test_dispatcher_topic_send.py`
(T-FCM-S11), direct-fan-out arithmetic in `test_dispatcher_direct_send.py`
(T-FCM-S12), retry policy in `test_dispatcher_retry.py` (T-FCM-S13), and
the unconfigured no-op in `test_dispatcher_unconfigured.py` (T-FCM-S14).

To isolate the kind on the wire, the dispatcher is built with
`session_factory=None` so `_list_tokens_for_user` returns `[]` and no
direct sends happen — the only call into the mocked FCM client is the
topic one, which simplifies the per-kind assertions.

The file also pins the OTHER half of the canonicalisation contract: the
dispatcher MUST reject alias kinds at the public API boundary (raising
`ValueError`) so an upstream caller that forgot to normalise can't slip
a `done` / `errored` / `awaiting_user_input` etc. past the guard. The
canonical-only enforcement lives in `send_for_event` via the
`CANONICAL_KINDS` frozenset; the hooks layer (T-FCM-S8) is responsible
for normalising aliases *before* they reach the dispatcher.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    CANONICAL_KINDS,
    PushDispatcher,
)


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Minimal async stand-in for `fcm_client.FCMClient`.

    Records every `send()` call as a one-level-deep snapshot of the outbound
    message so tests can assert on the payload shape without exposing
    themselves to later in-place mutation by the dispatcher. Mirrors the
    stand-in in `test_dispatcher_topic_send.py` / `test_dispatcher_direct_send.py`
    so kind-canonicalisation assertions share the same recording shape as
    the other dispatcher tests.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_config() -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` is True.

    `fcm_enabled` is `service_account is not None`, so we hand it a
    trivially-valid mapping. No file IO, no real service-account JSON.
    Matches the helper used in `test_dispatcher_topic_send.py` (T-FCM-S11)
    and `test_dispatcher_direct_send.py` (T-FCM-S12).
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


# Aliases the Flutter decoder accepts defensively (PRD §1). The SERVER MUST
# NOT emit any of these — they are listed here so the rejection test stays
# in lockstep with the client's decoder contract. If the client decoder ever
# grows a new alias, add it here and the rejection test catches any server
# code that forgot to normalise.
ALIAS_KINDS: tuple[str, ...] = (
    'done',
    'stopped',
    'errored',
    'failed',
    'needs_input',
    'awaitinginput',
    'awaiting_user_input',
)


# --------------------------------------------------------------------------
# Canonical-kind acceptance gate (the verbatim T-FCM-S15 ask)
# --------------------------------------------------------------------------


@pytest.mark.parametrize('kind', sorted(CANONICAL_KINDS))
def test_canonical_kind_appears_verbatim_in_data_block(kind: str):
    """Each canonical kind appears unchanged in `data.kind` on the wire.

    This is the verbatim tracker assertion: `finished` / `error` /
    `awaiting_input` must reach FCM as exactly those strings — no
    abbreviation, no aliasing, no enum-value mangling. The Flutter decoder
    keys off `data.kind` for routing, and aliases on the wire would force
    the client into its defensive normalisation path on every message
    (PRD §1: "aliases are a defensive measure, not a contract").

    Parametrised across `sorted(CANONICAL_KINDS)` so adding a new canonical
    kind automatically grows the gate without editing this test.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind=kind,
        )
    )

    assert len(fcm.calls) == 1, (
        f'kind={kind!r} should produce exactly one topic-targeted send '
        f'with session_factory=None; got {len(fcm.calls)}'
    )
    (message,) = fcm.calls
    data = message['data']
    assert data['kind'] == kind, (
        f'wire `data.kind` must equal canonical {kind!r}; got {data["kind"]!r}'
    )


@pytest.mark.parametrize('kind', sorted(CANONICAL_KINDS))
def test_canonical_kind_is_string_typed_in_fcm_data_block(kind: str):
    """`data.kind` is a string on the wire (FCM rejects non-string `data`).

    The FCM HTTP v1 API requires every value inside the `data` block to be
    a string — sending an int / Enum / bytes there returns a 400 from FCM
    and the message is dropped. Pinning the type here protects against a
    future refactor that introduces an `enum.StrEnum` for `kind` but forgets
    to coerce on the way out: a `StrEnum` member compares equal to its
    value string in `==`, but its repr / json-serialised form differs.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind=kind,
        )
    )

    (message,) = fcm.calls
    data = message['data']
    assert type(data['kind']) is str, (
        f'wire `data.kind` must be str, not a subclass / enum; '
        f'got {type(data["kind"]).__name__}'
    )


def test_canonical_kinds_set_is_exactly_the_three_documented_values():
    """`CANONICAL_KINDS` matches the PRD §1 enumeration exactly.

    The PRD pins three and only three canonical kinds. A future PR that
    quietly adds a fourth (or renames one) would silently expand the
    "should-notify" surface — the client decoder, hooks layer, and this
    test file all depend on this being the authoritative list. Pin it.
    """
    assert CANONICAL_KINDS == frozenset({'finished', 'error', 'awaiting_input'})


# --------------------------------------------------------------------------
# Alias-rejection gate (the OTHER half of "no aliases on the wire")
# --------------------------------------------------------------------------


@pytest.mark.parametrize('alias', ALIAS_KINDS)
def test_alias_kind_is_rejected_at_dispatcher_boundary(alias: str):
    """Aliases must be rejected at `send_for_event`'s boundary, not silently sent.

    The dispatcher is the LAST line of defence before the FCM wire — if
    something upstream (a misbehaving hook, a new caller, a unit test
    forgetting to normalise) passes an alias kind, the dispatcher must
    raise rather than relay it. This pairs with the canonical-emit gate
    above: together they say "the wire only carries canonical strings,
    and we'd rather crash than break the contract silently".

    A `ValueError` from `send_for_event` is the documented behaviour (see
    `dispatcher.py` `send_for_event` line ~230 where `kind not in
    CANONICAL_KINDS` raises with `f"kind must be one of ..."`).
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    with pytest.raises(ValueError, match='kind must be one of'):
        asyncio.run(
            dispatcher.send_for_event(
                user_id='user-a',
                conversation_id='550e8400-e29b-41d4-a716-446655440000',
                kind=alias,
            )
        )

    assert fcm.calls == [], (
        f'alias kind={alias!r} must NOT reach the FCM client; '
        f'got {len(fcm.calls)} call(s)'
    )


def test_alias_kinds_and_canonical_kinds_are_disjoint():
    """Sanity check: ALIAS_KINDS does not accidentally contain a canonical.

    If a canonical kind ever slipped into ALIAS_KINDS, the alias-rejection
    test above would assert that the dispatcher rejects a canonical kind
    — a false positive that masks a real regression in either direction.
    Keep the two sets disjoint by construction.
    """
    assert set(ALIAS_KINDS).isdisjoint(CANONICAL_KINDS), (
        f'ALIAS_KINDS and CANONICAL_KINDS overlap on '
        f'{set(ALIAS_KINDS) & CANONICAL_KINDS}'
    )
