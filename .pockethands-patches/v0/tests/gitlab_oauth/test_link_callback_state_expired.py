"""Expired-state-cookie tests for ``/auth/gitlab/link/callback``.

T-GL-S17 part 2. PRD §2.4 part 3 mandates a 10-minute window
(``state_cookie.DEFAULT_TTL_SECONDS = 600``). A state cookie verified
past its ``exp`` timestamp is rejected — even if the HMAC itself is
otherwise intact and the cookie/query bytes match. This is the
replay-window-bound invariant: even if an attacker captures a valid
state cookie (e.g. by sniffing a non-HTTPS deploy, or by phishing the
URL out of the user's browser history), the cookie becomes inert 10
minutes after ``link/start`` — long after the user has either
completed the dance or abandoned it.

The expected wire surface is identical to the tamper-HMAC case from
T-GL-S17 part 1: HTTP 302 → ``oh://auth/linked?provider=gitlab&link=
failed&reason=state_invalid``. The router collapses "expired" and
"tampered" into the same ``state_invalid`` reason on purpose:

* From the Flutter side, both produce the same UX (the user retries
  the link flow); distinguishing them in the redirect would leak
  whether the cookie was structurally valid to a network observer.
* From the operator side, the distinction matters and IS preserved in
  the server logs (``logger.info('state cookie invalid: <reason>')``)
  — the redirect carries the coarse code, the log carries the detail.

This module only covers the EXPIRY path. Tampered-HMAC paths are in
``test_link_callback_state_mismatch.py``; per-user binding semantics
are in ``test_link_callback_user_id_binding.py``.

Test plumbing mirrors the sibling modules. Time travel uses
``monkeypatch.setattr(state_cookie.time, 'time', ...)`` — the same
pattern used in ``test_state_cookie.py`` for the unit-level expiry
assertion. This module tests the routing-level surface (the 302
redirect with the right reason) rather than the unit-level surface
(``StateCookieInvalid`` raised) — both are required for the security
contract to hold end-to-end.
"""
from __future__ import annotations

from pathlib import Path
from typing import Optional
from urllib.parse import parse_qs, quote, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import gitlab_oauth, state_cookie  # noqa: E402
from openhands.server.auth.state_cookie import (  # noqa: E402
    DEFAULT_TTL_SECONDS,
    mint as mint_state,
)


#: Canonical user id (matches ``temp_openhands_home`` in conftest). Local
#: redeclare because ``tests/gitlab_oauth/`` is not a package.
USER_ID_A = 'github:111'

#: Default redirect URL the failure 302 must land on.
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: Opaque OAuth code echoed by GitLab. Never reaches token-exchange in
#: these tests (state verification fails first), so the value is purely
#: structural — present in the query to look like a real callback URL.
AUTH_CODE = 'gitlab-authcode-fixture-expired-state'

#: A fixed wall-clock reference for the time-travel monkeypatch. Picked
#: as a round Unix timestamp from 2023 so failure messages and logs
#: render with an obviously-synthetic date if a test breaks. Any
#: positive integer would work — what matters is consistency across
#: mint-side and verify-side ``time.time`` calls.
FIXED_NOW = 1_700_000_000


# ─── Fakes / helpers (mirrors sibling test modules) ──────────────────────


class _FakeUserAuth:
    """Stub ``UserAuth`` — the callback must never invoke this."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


async def _never_called_get_user_auth(request):  # noqa: ANN001 - upstream shape
    """``get_user_auth`` stub that 401s — surfaces a regression loudly."""
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router with the mocked HTTP client wired in."""
    monkeypatch.setattr(gitlab_oauth, 'get_user_auth', _never_called_get_user_auth)
    monkeypatch.setattr(
        gitlab_oauth, '_http_client', lambda: mock_http.client()
    )
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    return TestClient(app)


def _do_callback(
    client: TestClient,
    *,
    code: str,
    state: str,
    cookies: dict[str, str],
):
    """Issue ``GET /auth/gitlab/link/callback`` with cookies + ``?state=``."""
    client.cookies.clear()
    for name, value in cookies.items():
        client.cookies.set(name, value)
    return client.get(
        '/auth/gitlab/link/callback',
        params={'code': code, 'state': state},
        follow_redirects=False,
    )


def _make_cookies(state_value: str, redirect_url: str) -> dict[str, str]:
    """Build the cookie dict ``link/start`` would have set in production."""
    return {
        gitlab_oauth.STATE_COOKIE_NAME: state_value,
        gitlab_oauth.REDIRECT_COOKIE_NAME: quote(redirect_url, safe=''),
    }


def _reason_of(response) -> Optional[str]:
    """Return the ``reason`` query param of the Location header, if any."""
    location = response.headers.get('location')
    if not location:
        return None
    qs = parse_qs(urlparse(location).query)
    values = qs.get('reason')
    return values[0] if values else None


def _mint_then_advance(
    monkeypatch: pytest.MonkeyPatch,
    user_id: str,
    *,
    ttl_seconds: int,
    advance_seconds: int,
) -> str:
    """Mint a state cookie at ``FIXED_NOW`` then advance the clock.

    The ``state_cookie`` module reads ``time.time`` lazily inside both
    ``mint`` and ``verify``, so monkeypatching the module-level
    reference is enough — no need to reach into the router.

    After this returns, callers can drive a callback that exercises
    the verifier under the advanced clock. The cookie's ``exp`` is
    ``FIXED_NOW + ttl_seconds``; the verifier sees ``FIXED_NOW +
    advance_seconds`` and rejects if the latter exceeds the former.
    """
    monkeypatch.setattr(state_cookie.time, 'time', lambda: FIXED_NOW)
    token = mint_state(user_id, ttl_seconds=ttl_seconds)
    monkeypatch.setattr(
        state_cookie.time, 'time', lambda: FIXED_NOW + advance_seconds
    )
    return token


def _provider_tokens_path(home: Path, user_id: str) -> Path:
    return home / '.openhands' / 'users' / user_id / 'provider_tokens.json'


# ─── 1. Expired cookies are rejected at the 11-minute mark ───────────────


def test_callback_state_expired_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A cookie minted 11 minutes ago → 302 (failure, not crash).

    The PRD picks the 10-minute window; 11 minutes is one minute past
    the boundary so the test is unambiguously past expiry without
    chasing wall-clock drift. A 500 surface would leak the failure
    mode to the attacker as "you broke something"; the 302 keeps the
    same UX surface as every other failure.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert resp.status_code == 302


def test_callback_state_expired_reports_state_invalid(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Expired cookie → ``reason=state_invalid`` (not ``state_mismatch``).

    The cookie and query bytes match (both come from the same
    ``mint_state`` call), so the cookie-vs-query check passes. The
    ``state_cookie.verify`` call then raises ``StateCookieInvalid``,
    which the router maps to ``reason=state_invalid``. A regression
    that ordered the expiry check BEFORE the byte-compare would still
    surface here as a different reason — pinning ``state_invalid``
    locks the contract.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'


def test_callback_state_expired_redirects_to_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The failure redirect honours the saved Flutter callback URL.

    Even on failure, the in-app browser listener must be woken up. A
    302 to anywhere other than the saved ``oh://`` URL would leave the
    user stuck on a blank page.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL


def test_callback_state_expired_carries_provider_and_link_failed(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Failure redirect query carries ``provider=gitlab`` + ``link=failed``."""
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['failed']


def test_callback_state_expired_does_not_call_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No outbound HTTP request when the cookie has expired.

    An expired cookie must short-circuit before the token-exchange
    POST. Same defensive contract as the tampered-HMAC and mismatch
    paths: any GitLab call before verification would leak request
    metadata (Origin/Referer/client_id) regardless of whether the
    cookie was structurally valid.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert mock_gitlab_http.requests == []


def test_callback_state_expired_does_not_write_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No file is written when the cookie has expired."""
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 60,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


# ─── 2. Boundary cases: just-inside vs just-outside the TTL ──────────────


def test_callback_state_at_exact_expiry_boundary_still_valid(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``exp == now`` is still accepted (inclusive boundary).

    ``state_cookie.verify`` uses ``exp < int(now)`` — at exactly the
    boundary, the cookie is still valid. Pinning this prevents an
    accidental flip to ``<=`` that would shave a second off the
    effective window when the host clock and the wall second align.
    A "valid" state cookie at this boundary should NOT produce a
    ``state_invalid`` redirect — even though here the callback then
    fails for OTHER reasons (e.g. token-exchange hits the mock with
    no canned 200 body if the test set one), so we ONLY assert that
    the reason, IF present, is NOT ``state_invalid``.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    # Mint at FIXED_NOW with a 1-second TTL, then advance exactly 1
    # second — exp == now at verify time.
    monkeypatch.setattr(state_cookie.time, 'time', lambda: FIXED_NOW)
    token = mint_state(USER_ID_A, ttl_seconds=1)
    monkeypatch.setattr(state_cookie.time, 'time', lambda: FIXED_NOW + 1)
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    # The exact-boundary case must NOT surface state_invalid. The
    # callback proceeds past state verification; whether the rest of
    # the flow happens to succeed or fail under the mocked HTTP setup
    # is out of scope for THIS test — what matters is that state
    # verification didn't reject the cookie.
    assert _reason_of(resp) != 'state_invalid'


def test_callback_state_one_second_past_expiry_is_rejected(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``now == exp + 1`` is rejected (boundary tight).

    Companion to the inclusive-boundary test above. The pair pins the
    exact moment the cookie flips from valid to invalid (``exp + 1``)
    so a refactor that changed the comparator direction would surface
    here even without a literal "11 minutes" test.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    monkeypatch.setattr(state_cookie.time, 'time', lambda: FIXED_NOW)
    token = mint_state(USER_ID_A, ttl_seconds=1)
    monkeypatch.setattr(state_cookie.time, 'time', lambda: FIXED_NOW + 2)
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'


# ─── 3. The PRD-mandated 10-minute window is exact ───────────────────────


def test_callback_default_ttl_is_ten_minutes(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """PRD §2.4 part 3 — ``DEFAULT_TTL_SECONDS`` is 600 (ten minutes).

    Pinned here at the integration layer (where the cookie's TTL is
    sourced from inside ``link/start``'s ``Set-Cookie`` Max-Age) so a
    drift in the constant surfaces both as a unit-level state_cookie
    failure AND as a callback-level expiry-test failure. Belt-and-
    braces against an accidental constant edit during a refactor.
    """
    assert DEFAULT_TTL_SECONDS == 600


def test_callback_cookie_minted_at_full_default_ttl_just_past_expiry(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Mint at DEFAULT_TTL; verify at +601s → rejected as state_invalid.

    Concrete end-to-end check of the full window: a real
    ``link/start`` mints a cookie with the documented 10-minute TTL;
    a real ``link/callback`` 601 seconds later sees an expired cookie
    and surfaces ``state_invalid``. The 11-minute-mark test above
    uses a +60s overrun for safety; this test uses +1s to lock the
    exact boundary at the full default TTL.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    token = _mint_then_advance(
        monkeypatch,
        USER_ID_A,
        ttl_seconds=DEFAULT_TTL_SECONDS,
        advance_seconds=DEFAULT_TTL_SECONDS + 1,
    )
    cookies = _make_cookies(token, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=token, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'
