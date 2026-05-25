"""OAuth2 token-minting tests for `openhands.server.push.fcm_client` (T-FCM-S19).

PRD: `.ralph/prd.md` §2.4 (FCM credentials — service-account JSON, OAuth2
via google-auth, no firebase-admin) and §5.3 (do not pull in
`firebase-admin`). The fcm_client must mint an OAuth2 bearer token from
the service-account JSON on first send, REUSE the cached token across
subsequent sends within its TTL, and REFRESH the token once it expires.
This is the contract `FCMClient._get_access_token` / `_token_is_fresh`
implement, with a documented refresh skew of
`_TOKEN_REFRESH_SKEW_SECONDS = 60` so refreshes fire just before
expiry rather than after.

Acceptance gate per tracker T-FCM-S19 verbatim:
> mock google-auth's `Credentials.refresh()`. Assert the FCM client
> mints a token on first send, reuses it across sends within the TTL,
> refreshes after expiry.

Strategy
--------
* Pass a hand-rolled `_StubCredentials` to `FCMClient(credentials=...)`
  so no real `Credentials.from_service_account_info` ever runs — the
  stub's `refresh(request)` plays the role of the mocked google-auth
  call. Per-refresh it scripts a new bearer token and an expiry equal
  to `now + ttl_seconds`, mirroring the (naive UTC) `expiry` attribute
  shape google-auth itself exposes.
* Monkeypatch `fcm_client._lazy_google_credentials` so the `Request()`
  factory `_get_access_token` instantiates is also a stub — keeps the
  test runnable in environments without `google-auth` installed (per
  the fcm_client module-level docstring, deps are intentionally lazy
  so the module imports cleanly in stripped CI environments).
* Use `httpx.MockTransport` to intercept the FCM POST and capture the
  outbound `Authorization` header — that is the load-bearing observable:
  it proves which cached token was actually serialized onto the wire
  per send, which is what dedupe / refresh correctness ultimately means.
* Supply a controllable `now=` callable so we advance "time" past
  expiry without touching wall-clock or sleeping.
"""
from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from typing import Any

import pytest

pytest.importorskip('httpx')

import httpx  # noqa: E402

from openhands.server.push import fcm_client as fcm_client_module  # noqa: E402
from openhands.server.push.fcm_client import (  # noqa: E402
    _TOKEN_REFRESH_SKEW_SECONDS,
    FCMClient,
)


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


_SERVICE_ACCOUNT: dict[str, str] = {
    'project_id': 'test-project',
    'private_key': 'PEM',
    'client_email': 'svc@test.iam.gserviceaccount.com',
}


class _Clock:
    """Manually-advanced UTC clock injected via `FCMClient(now=)`.

    Mirrors `_utcnow`'s timezone-aware contract. Tests advance it
    explicitly so we can cross the refresh-skew / expiry boundary without
    sleeping or monkeypatching the module clock.
    """

    def __init__(self, start: datetime) -> None:
        self._now = start

    def __call__(self) -> datetime:
        return self._now

    def advance(self, seconds: float) -> None:
        self._now = self._now + timedelta(seconds=seconds)


class _StubRequest:
    """Stand-in for `google.auth.transport.requests.Request`.

    `_get_access_token` constructs one and passes it to
    `credentials.refresh(request)`. The real Request wraps a urllib3
    session; the stub does nothing because our `_StubCredentials.refresh`
    never actually calls back through it.
    """


class _StubCredentialsClass:
    """Placeholder for the `Credentials` class returned by the lazy import.

    `_get_access_token` never actually uses it (we pass
    `credentials=<instance>` to `FCMClient.__init__`, so
    `_ensure_credentials` short-circuits before any class is referenced),
    but the lazy import returns a 2-tuple so the stub has to be tuple-
    compatible.
    """


class _StubCredentials:
    """Mocks the slice of `google.oauth2.service_account.Credentials`
    that `FCMClient` actually touches: `token`, `expiry`, and
    `refresh(request)`.

    Each `refresh()` call mints a new token via `token_factory(n)` and
    sets `expiry = now() + ttl_seconds`. `expiry` is stored as a NAIVE
    UTC datetime — that is how google-auth itself exposes it (see
    `_token_is_fresh`'s tz-lift comment in `fcm_client.py`), so we
    mirror that shape exactly to exercise the same code path.
    """

    def __init__(
        self,
        *,
        clock: _Clock,
        ttl_seconds: float,
        token_factory: Any | None = None,
    ) -> None:
        self.token: str | None = None
        self.expiry: datetime | None = None
        self.refresh_calls: int = 0
        self._clock = clock
        self._ttl_seconds = ttl_seconds
        self._token_factory = token_factory or (lambda n: f'minted-token-{n}')

    def refresh(self, request: Any) -> None:
        # google-auth's real refresh is blocking + synchronous; FCMClient
        # wraps it with `asyncio.to_thread`, so this stub stays sync too.
        self.refresh_calls += 1
        self.token = self._token_factory(self.refresh_calls)
        naive_expiry = (
            self._clock() + timedelta(seconds=self._ttl_seconds)
        ).replace(tzinfo=None)
        self.expiry = naive_expiry


class _CapturingTransport(httpx.MockTransport):
    """`httpx.MockTransport` that records every request the FCM client sends.

    Each captured entry pins the `authorization` header so the assertion
    surface is "what token was actually on the wire?" — the only way to
    prove dedupe / refresh behaviour from the outside without poking at
    `client._credentials.token` directly.
    """

    def __init__(self) -> None:
        self.requests: list[dict[str, Any]] = []
        super().__init__(self._handler)

    def _handler(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(
            {
                'url': str(request.url),
                'method': request.method,
                'authorization': request.headers.get('authorization'),
            }
        )
        return httpx.Response(
            200,
            json={'name': f'projects/test-project/messages/{len(self.requests)}'},
        )

    @property
    def auth_headers(self) -> list[str | None]:
        return [r['authorization'] for r in self.requests]


def _patch_lazy_google_auth(monkeypatch: pytest.MonkeyPatch) -> None:
    """Stub `_lazy_google_credentials` so the test never needs google-auth.

    The function returns a 2-tuple `(Credentials, Request)`. We pass
    `credentials=` directly to `FCMClient.__init__`, so the Credentials
    class is never touched — only `Request()` is, when
    `_get_access_token` builds the transport for `credentials.refresh`.
    A no-op `_StubRequest` is enough for the stubbed `refresh` to ignore.
    """
    monkeypatch.setattr(
        fcm_client_module,
        '_lazy_google_credentials',
        lambda: (_StubCredentialsClass, _StubRequest),
    )


def _build_client(
    *,
    monkeypatch: pytest.MonkeyPatch,
    clock: _Clock,
    ttl_seconds: float,
    token_factory: Any | None = None,
) -> tuple[FCMClient, _StubCredentials, _CapturingTransport]:
    """Wire up a `FCMClient` with all three stubs in one place.

    Returns the client plus its stubs so tests can assert directly on
    `creds.refresh_calls` (drives the "minted once / reused / refreshed"
    contract) and on `transport.auth_headers` (proves which token was
    on the wire per request).
    """
    _patch_lazy_google_auth(monkeypatch)
    creds = _StubCredentials(
        clock=clock,
        ttl_seconds=ttl_seconds,
        token_factory=token_factory,
    )
    transport = _CapturingTransport()
    client = FCMClient(
        service_account=_SERVICE_ACCOUNT,
        transport=transport,
        credentials=creds,
        now=clock,
    )
    return client, creds, transport


# --------------------------------------------------------------------------
# T-FCM-S19 acceptance gates
# --------------------------------------------------------------------------


def test_first_send_mints_token_via_credentials_refresh(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """A cold client (no cached token) mints one on the first `send()`.

    Pre-state: `_StubCredentials.token` is `None`, so `_token_is_fresh`
    returns False and `_get_access_token` falls through to the refresh
    branch. Post-state: `refresh_calls == 1`, the captured request's
    Authorization header carries the minted bearer token, and exactly
    one FCM POST was made (no spurious double-fire from the
    double-checked-locking dance in `_get_access_token`).
    """
    clock = _Clock(datetime(2026, 5, 25, 12, 0, 0, tzinfo=timezone.utc))
    client, creds, transport = _build_client(
        monkeypatch=monkeypatch,
        clock=clock,
        ttl_seconds=3600,
    )

    assert creds.token is None, 'precondition: stub has no token before first send'

    asyncio.run(
        client.send({'topic': 'conversations.abc', 'data': {'kind': 'finished'}})
    )

    assert creds.refresh_calls == 1, (
        f'first send must trigger exactly one Credentials.refresh(); '
        f'got {creds.refresh_calls}'
    )
    assert len(transport.requests) == 1
    assert transport.auth_headers == ['Bearer minted-token-1']
    # Endpoint pin — the URL must derive from the service account's
    # project_id (the only auth-adjacent invariant in scope here).
    assert transport.requests[0]['url'] == (
        'https://fcm.googleapis.com/v1/projects/test-project/messages:send'
    )


def test_token_reused_across_sends_within_ttl(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """N sends within the TTL window perform ONE refresh and reuse the token.

    After the first send mints `minted-token-1` (expires `now + 3600s`),
    we drive three more sends without advancing the clock. The
    `_token_is_fresh` check must accept the cached token each time so
    `Credentials.refresh()` fires once total — and every Authorization
    header carries the same bearer.

    This is the "reuses it across sends within the TTL" half of the
    T-FCM-S19 contract.
    """
    clock = _Clock(datetime(2026, 5, 25, 12, 0, 0, tzinfo=timezone.utc))
    client, creds, transport = _build_client(
        monkeypatch=monkeypatch,
        clock=clock,
        ttl_seconds=3600,
    )

    async def _drive_four_sends() -> None:
        for i in range(4):
            await client.send(
                {'topic': f'conversations.c{i}', 'data': {'kind': 'finished'}}
            )

    asyncio.run(_drive_four_sends())

    assert creds.refresh_calls == 1, (
        f'4 sends inside the TTL window must share ONE minted token; '
        f'got {creds.refresh_calls} refresh calls'
    )
    assert len(transport.requests) == 4
    assert transport.auth_headers == ['Bearer minted-token-1'] * 4


def test_token_refreshed_after_expiry(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Once the cached token's expiry passes, the next send mints a new one.

    Sequence:
      1. First send at t=0 mints `minted-token-1`, expiry = t+3600s.
      2. Advance clock to t+3700s — strictly past expiry.
      3. Second send must observe a stale cache, fire
         `Credentials.refresh()` a second time, and emit
         `Bearer minted-token-2` on the wire.

    This is the "refreshes after expiry" half of the T-FCM-S19 contract.
    The asserted tokens come straight from the default `token_factory`
    so a future refactor that mistakenly returns the cached token
    instead of re-reading after refresh would fail loudly here.
    """
    clock = _Clock(datetime(2026, 5, 25, 12, 0, 0, tzinfo=timezone.utc))
    client, creds, transport = _build_client(
        monkeypatch=monkeypatch,
        clock=clock,
        ttl_seconds=3600,
    )

    asyncio.run(
        client.send({'topic': 'conversations.before', 'data': {'kind': 'finished'}})
    )
    assert creds.refresh_calls == 1
    assert transport.auth_headers[-1] == 'Bearer minted-token-1'

    # Cross the expiry boundary by a wide margin so neither skew nor
    # rounding can leave the token "still fresh".
    clock.advance(3700)

    asyncio.run(
        client.send({'topic': 'conversations.after', 'data': {'kind': 'finished'}})
    )

    assert creds.refresh_calls == 2, (
        f'send after expiry must trigger a second Credentials.refresh(); '
        f'got {creds.refresh_calls}'
    )
    assert transport.auth_headers == [
        'Bearer minted-token-1',
        'Bearer minted-token-2',
    ]


def test_refresh_skew_triggers_proactive_refresh(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """A token whose expiry is *inside* the skew window is treated as stale.

    Per `fcm_client._token_is_fresh`, a token is "fresh" iff
    `now() + _TOKEN_REFRESH_SKEW_SECONDS < expiry`. So a token expiring
    in (skew - 1) seconds must trigger a proactive refresh on the next
    send, even though it has not yet technically expired. This guards
    against the boundary case the larger-than-google-auth skew was
    introduced for (per the comment in `_token_is_fresh`): a slow FCM
    round-trip landing right at the expiry moment.

    Beyond the headline mint/reuse/refresh trio, this pins the *skew
    behaviour itself* — otherwise a future tweak that dropped the skew
    to zero would silently pass `test_token_reused_across_sends_within_ttl`
    while breaking the documented safety margin.
    """
    clock = _Clock(datetime(2026, 5, 25, 12, 0, 0, tzinfo=timezone.utc))
    # Mint a token with a TTL strictly shorter than the skew window:
    # `now + skew < expiry` is therefore false on the very first check,
    # so the first send mints once and the second send must mint again
    # immediately (no clock advance needed).
    short_ttl = float(_TOKEN_REFRESH_SKEW_SECONDS - 1)
    client, creds, transport = _build_client(
        monkeypatch=monkeypatch,
        clock=clock,
        ttl_seconds=short_ttl,
    )

    asyncio.run(
        client.send({'topic': 'conversations.first', 'data': {'kind': 'finished'}})
    )
    assert creds.refresh_calls == 1

    asyncio.run(
        client.send({'topic': 'conversations.second', 'data': {'kind': 'finished'}})
    )

    assert creds.refresh_calls == 2, (
        f'a token whose expiry is inside the {_TOKEN_REFRESH_SKEW_SECONDS}s '
        f'skew window must be re-minted on the next send; '
        f'got refresh_calls={creds.refresh_calls}'
    )
    assert transport.auth_headers == [
        'Bearer minted-token-1',
        'Bearer minted-token-2',
    ]
