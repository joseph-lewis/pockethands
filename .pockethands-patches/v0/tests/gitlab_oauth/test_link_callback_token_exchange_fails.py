"""Outbound-HTTP failure tests for ``/auth/gitlab/link/callback``.

T-GL-S18. The state-mismatch / tampered / expired paths are covered in
T-GL-S17; here we exercise the THREE failure surfaces that fire AFTER
the state cookie verifies cleanly but BEFORE the persistence step:

1. ``/oauth/token`` returns a non-200 status (GitLab rejected the
   ``code`` for any reason — already-redeemed, expired, malformed
   ``redirect_uri`` parameter, mis-pasted ``client_secret``). The
   callback maps this to ``reason=token_exchange``.
2. ``/api/v4/user`` returns 401 (the token came back fine but GitLab
   rejected it on the very next call — most commonly because the
   token was revoked between issuance and use, or because GitLab
   itself is in a degraded state). The callback maps this to
   ``reason=userinfo``.
3. Either outbound call raises ``httpx.TimeoutException`` (gitlab.com
   is unreachable from the WSL container, the operator's egress
   firewall dropped the connection, GitLab's own gateway is hung).
   The callback maps this to ``reason=network``.

The expected wire surface for all three is a 302 redirect back to the
saved ``oh://auth/linked`` callback URL with
``?provider=gitlab&link=failed&reason=<code>`` — the Flutter
``gitlab_link_service.dart`` (T-GL-F3) parses this into
``LinkResult.failed(reason)`` and the controller (T-GL-F4) surfaces a
user-readable message in the linked-providers screen (T-GL-F5).

Critical invariants this module pins:

* **Never persist on failure.** ``provider_tokens.json`` must NOT be
  written when ANY outbound call fails. A regression that swallowed
  the HTTP error and wrote a half-empty payload would leave the user
  in a permanently broken state (their next ``GET linked-providers``
  would see a "linked" entry whose token doesn't authenticate).
* **Never persist on timeout for /user.** Even after a successful
  token-exchange, a timed-out userinfo call must abort persistence.
  Writing a "linked" record with no ``username`` (or with a
  placeholder) would block the unlink-then-relink retry path.
* **Reason codes are distinct.** ``token_exchange`` / ``userinfo`` /
  ``network`` are diagnostically distinct — operator triage relies
  on them. Conflating any pair would force operators back to log
  digging for the original failure mode.
* **No leakage of the access token on failure.** On the ``userinfo``
  401 path, the token-exchange returned a real access_token, but
  because we never persist (above) AND never log the token (PRD §5
  rule 12), the bytes never leave the request scope.

Test plumbing mirrors ``test_link_callback_happy_path.py`` and the
sibling failure modules:

* Mount the router on a bare ``FastAPI`` app with the JWT-decoding
  stub ``_never_called_get_user_auth`` (the callback authenticates
  via the state cookie, never via Authorization headers).
* Use ``temp_openhands_home`` + ``gitlab_oauth_env`` so
  ``cfg.is_configured()`` is True and ``OPENHANDS_JWT_SECRET`` is set.
* Use ``mock_gitlab_http`` from conftest — its mutable
  ``token_response_status`` / ``userinfo_response_status`` /
  ``simulate_*_timeout`` drivers exist specifically for this module
  (see conftest's ``MockGitLabHTTP`` docstring).
* Mint the state cookie via the production ``state_cookie.mint`` so
  the cookie verifies under the same secret the callback uses — the
  failure must happen at the HTTP layer, not at state verification.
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

from openhands.server.auth import gitlab_oauth  # noqa: E402
from openhands.server.auth.state_cookie import mint as mint_state  # noqa: E402


#: Canonical user id (matches ``temp_openhands_home`` in conftest). Local
#: redeclare because ``tests/gitlab_oauth/`` is not a package — sibling
#: modules follow the same redeclare-don't-import convention.
USER_ID_A = 'github:111'

#: Default redirect URL the Flutter app supplies on ``link/start``. The
#: failure 302 must honour this verbatim — failing to do so leaves the
#: ``flutter_web_auth_2`` listener (registered on the ``oh://`` scheme)
#: hung on a blank in-app browser page.
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: Opaque OAuth code echoed by GitLab. Each test runs through the
#: state-verification step into the token-exchange step, so the code's
#: literal value matters — using a fixed string lets one of the tests
#: assert the request body forwarded the same value the query carried.
AUTH_CODE = 'gitlab-authcode-fixture-token-exchange-fails'


# ─── Fakes / helpers (shared shape with happy-path module) ───────────────


class _FakeUserAuth:
    """Stub ``UserAuth`` — the callback must never invoke this."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


async def _never_called_get_user_auth(request):  # noqa: ANN001 - upstream shape
    """``get_user_auth`` stub that 401s — surfaces a regression loudly.

    The callback authenticates via the signed state cookie, not via
    ``Authorization`` headers. If a future refactor accidentally
    reintroduces a JWT dependency on this route, the 401 surface here
    would make the test fail in an obvious way (the failure tests
    would see a 401 instead of a 302).
    """
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router and wire in the mocked HTTP client.

    Two monkeypatches mirror the happy-path test module:

    * ``gitlab_oauth.get_user_auth`` → stub that 401s; the callback
      must never call it (state cookie is the sole auth authority).
    * ``gitlab_oauth._http_client`` → factory returning a fresh
      ``httpx.AsyncClient`` bound to the mock transport per call. The
      router uses ``async with _http_client()`` blocks, so a shared
      client would close after the first ``__aexit__``.
    """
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
    """Issue ``GET /auth/gitlab/link/callback`` with cookies + ``?state=``.

    Cookies are set on the ``client`` instance (Starlette deprecates
    the per-request ``cookies=`` kwarg). Each test creates a fresh
    ``TestClient`` so no cross-test contamination is possible, but
    the explicit ``client.cookies.clear()`` makes the per-test
    isolation invariant visible at the call site.
    """
    client.cookies.clear()
    for name, value in cookies.items():
        client.cookies.set(name, value)
    return client.get(
        '/auth/gitlab/link/callback',
        params={'code': code, 'state': state},
        follow_redirects=False,
    )


def _make_cookies(state_value: str, redirect_url: str) -> dict[str, str]:
    """Build the cookie dict ``link/start`` would have set in production.

    The redirect cookie value is URL-encoded with ``quote(safe='')`` —
    matching the exact encoding ``link_start`` uses so the callback's
    ``unquote()`` round-trips back to the raw ``oh://...`` URL.
    """
    return {
        gitlab_oauth.STATE_COOKIE_NAME: state_value,
        gitlab_oauth.REDIRECT_COOKIE_NAME: quote(redirect_url, safe=''),
    }


def _reason_of(response) -> Optional[str]:
    """Return the ``reason`` query param of the Location header, if any.

    Used by every test in this module — the failure contract is
    "302 to redirect URL with ``?reason=<code>``" and every assertion
    boils down to reading that code out of the Location header.
    """
    location = response.headers.get('location')
    if not location:
        return None
    qs = parse_qs(urlparse(location).query)
    values = qs.get('reason')
    return values[0] if values else None


def _provider_tokens_path(home: Path, user_id: str) -> Path:
    """Canonical on-disk location for a user's ``provider_tokens.json``.

    Mirrors ``provider_token_store._token_path``. Failure-path tests
    assert this file does NOT exist after the callback — never-persist
    on failure is the headline invariant for this module.
    """
    return home / '.openhands' / 'users' / user_id / 'provider_tokens.json'


# ─── 1. /oauth/token returns 400 → reason=token_exchange ────────────────


def test_token_exchange_400_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """GitLab token-exchange 400 → HTTP 302 (redirect, not 500).

    PRD §1.2 fixes the failure surface as a redirect-with-reason rather
    than a 4xx/5xx JSON body. The Flutter ``flutter_web_auth_2``
    listener only fires on the registered scheme (``oh://``), so a 400
    body would leave the in-app browser stuck on a blank page rather
    than waking the controller to render the failure state.
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {
        'error': 'invalid_grant',
        'error_description': 'The provided authorization code is invalid.',
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert resp.status_code == 302


def test_token_exchange_400_reports_reason_token_exchange(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange 400 → ``reason=token_exchange`` (not ``network``).

    The reason code is the operator's first triage signal:
    ``token_exchange`` means GitLab rejected the code at the OAuth
    layer (config bug — wrong client_secret, wrong redirect_uri, or
    the user took >10 minutes to click "Authorize"); ``network``
    means the request didn't reach GitLab at all (egress firewall,
    DNS, etc.). Conflating them would force operators to grep the
    server log to recover the original distinction.
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'token_exchange'


def test_token_exchange_400_redirects_to_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange 400 redirect honours the saved Flutter callback URL.

    Even on failure, the Flutter callback URL must be reached — a 302
    that landed on a different host/scheme would prevent the in-app
    browser listener from waking up at all, leaving the user with a
    blank screen rather than a recoverable failure state. Asserts only
    scheme+host+path (the failure query suffix is the previous test).
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL


def test_token_exchange_400_carries_provider_gitlab_and_link_failed(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Failure query carries ``provider=gitlab`` AND ``link=failed``.

    The Flutter ``LinkResult`` parser dispatches on these two fields
    plus ``reason``. Missing either would make the controller treat
    the response as a successful link with no username (broken UI) or
    silently drop the failure (the user would never see why the link
    flow ended). Asserting both fields here keeps the failure shape
    pinned without coupling to the exact reason code.
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['failed']


def test_token_exchange_400_does_not_call_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange failure short-circuits BEFORE the /user call.

    Calling ``/api/v4/user`` without a valid access token would 401
    (the access_token field is absent in the 400 body), produce a
    confused ``userinfo`` reason on the redirect (drowning the real
    ``token_exchange`` cause), and burn a gratuitous request against
    GitLab's rate-limit budget. Pinning request count here surfaces a
    regression that didn't short-circuit on the first failure.
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_requests = [
        r
        for r in mock_gitlab_http.requests
        if r.url.path.endswith('/api/v4/user')
    ]
    assert user_requests == []


def test_token_exchange_400_does_not_persist_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``provider_tokens.json`` is NOT written on a token-exchange 400.

    The headline never-persist-on-failure invariant. A regression that
    wrote a half-empty payload would leave the user permanently broken:
    their next ``GET /api/v1/auth/linked-providers`` would surface a
    "linked" gitlab entry whose token field is missing or junk, and
    the upstream ``GitLabService`` would 401 on every subsequent call.
    The retry path (unlink → relink) would also fail until the user
    manually deleted the half-written file from disk.
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_token_exchange_500_also_reports_reason_token_exchange(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Any non-200 token-exchange status → ``reason=token_exchange``.

    PRD §1.2 doesn't distinguish 4xx from 5xx in the reason code —
    both indicate "token exchange failed at the OAuth layer". A
    regression that special-cased 500 (e.g. mapped it to ``network``)
    would break operator triage because gitlab.com occasionally
    serves 502/503 on the OAuth endpoint during deployments. The 500
    case is structurally identical to 400 from the callback's
    perspective: status != 200 → bail with ``token_exchange``.
    """
    mock_gitlab_http.token_response_status = 500
    mock_gitlab_http.token_response_body = {'error': 'internal_error'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'token_exchange'


def test_token_exchange_non_json_body_reports_reason_token_exchange(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """200 status but non-JSON body → ``reason=token_exchange``.

    Failure mode in the wild: an upstream proxy (CDN, WAF) returns a
    200 with an HTML error page while the real gitlab.com is in a
    degraded state. The callback can't parse the body, can't extract
    ``access_token``, and must bail with the same ``token_exchange``
    code as a 4xx — distinguishing the two would surface a leaky
    abstraction to the Flutter side (which has no recourse either way).
    """
    mock_gitlab_http.token_response_status = 200
    mock_gitlab_http.token_response_body = '<html>not json</html>'
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'token_exchange'
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_token_exchange_missing_access_token_reports_reason_token_exchange(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """200 + valid JSON but no ``access_token`` field → ``reason=token_exchange``.

    Edge case: gitlab.com (or a buggy GitLab CE deploy) returns the
    OAuth equivalent of an empty handshake — a JSON object with
    ``token_type`` / ``expires_in`` but no ``access_token``. Without
    a token we cannot proceed to the /user call, and persisting a
    record with ``token: None`` would break the upstream service. The
    callback must collapse this into the same ``token_exchange``
    failure surface as the explicit-error cases above.
    """
    mock_gitlab_http.token_response_status = 200
    mock_gitlab_http.token_response_body = {
        'token_type': 'Bearer',
        'expires_in': 7200,
        # NOTE: deliberately no `access_token` key.
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'token_exchange'
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


# ─── 2. /api/v4/user returns 401 → reason=userinfo ──────────────────────


def test_userinfo_401_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """GitLab /user 401 → HTTP 302 (redirect, not 500).

    Same wire-shape contract as the token-exchange failure: the
    Flutter listener only fires on the registered ``oh://`` scheme,
    so any non-302 response (a 401 passthrough, a 500 from an
    unhandled exception in the persistence layer) would dead-end the
    in-app browser. The default mock token response (succeeds) +
    overridden userinfo response (401) drives the second-call failure.
    """
    mock_gitlab_http.userinfo_response_status = 401
    mock_gitlab_http.userinfo_response_body = {
        'message': '401 Unauthorized',
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert resp.status_code == 302


def test_userinfo_401_reports_reason_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 401 → ``reason=userinfo`` (not ``token_exchange``, not ``network``).

    Diagnostic distinction matters: ``userinfo`` means the token came
    back fine but GitLab rejected it on the next call — usually the
    token was revoked between issuance and use (race against an
    admin), or the GitLab instance is in a partial-failure state.
    ``token_exchange`` would mis-blame the OAuth config; ``network``
    would mis-blame egress. Each maps to a different operator
    runbook action.
    """
    mock_gitlab_http.userinfo_response_status = 401
    mock_gitlab_http.userinfo_response_body = {
        'message': '401 Unauthorized',
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'userinfo'


def test_userinfo_401_redirects_to_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 401 redirect honours the saved Flutter callback URL.

    Same scheme/host/path invariant as the token-exchange path — the
    in-app browser listener must wake up regardless of which step in
    the dance failed.
    """
    mock_gitlab_http.userinfo_response_status = 401
    mock_gitlab_http.userinfo_response_body = {'message': '401'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL


def test_userinfo_401_did_call_token_exchange_first(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The token-exchange call DID happen before /user was attempted.

    Symmetric to the "no /user call on token-exchange failure" test
    above: here we want to confirm that the failure is genuinely on
    the SECOND outbound call. A regression that swapped the call order
    (calling /user before /oauth/token) would still surface this test
    with the correct ``reason=userinfo`` if the userinfo 401 fires
    independent of having a token — pinning the request order here
    catches that bug.
    """
    mock_gitlab_http.userinfo_response_status = 401
    mock_gitlab_http.userinfo_response_body = {'message': '401'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    paths = [r.url.path for r in mock_gitlab_http.requests]
    relevant = [
        p for p in paths if p.endswith('/oauth/token') or p.endswith('/api/v4/user')
    ]
    assert relevant == ['/oauth/token', '/api/v4/user']


def test_userinfo_401_does_not_persist_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``provider_tokens.json`` is NOT written when /user fails after token success.

    Even though the access token IS in-hand at this point, persisting
    a record with no ``username`` (or a fabricated placeholder) would
    break the linked-providers UI surface and force a manual file
    edit to recover. The contract is binary: either both halves of
    the dance succeed and we persist, or we don't persist at all.
    """
    mock_gitlab_http.userinfo_response_status = 401
    mock_gitlab_http.userinfo_response_body = {'message': '401'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_userinfo_403_also_reports_reason_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 403 → ``reason=userinfo`` (any non-200 maps the same way).

    A revoked OAuth app or scope-mismatch produces 403 rather than
    401 (GitLab returns 403 when the token is structurally valid but
    lacks ``read_user``). The callback must collapse it into the
    same ``userinfo`` failure code — the Flutter side has no
    different recourse, and operator triage uses the server log for
    the precise status.
    """
    mock_gitlab_http.userinfo_response_status = 403
    mock_gitlab_http.userinfo_response_body = {'message': '403 Forbidden'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'userinfo'


def test_userinfo_non_json_body_reports_reason_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 200 with non-JSON body → ``reason=userinfo``.

    Same mode as the non-JSON token-exchange test, but on the second
    call. Upstream proxy returns a 200 HTML body during a degraded
    GitLab state. We can't extract ``id`` or ``username``, so we
    can't persist — collapse into ``userinfo``.
    """
    mock_gitlab_http.userinfo_response_status = 200
    mock_gitlab_http.userinfo_response_body = '<html>not json</html>'
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'userinfo'
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_userinfo_missing_id_field_reports_reason_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 200 with valid JSON but no ``id`` field → ``reason=userinfo``.

    Edge case: a non-conformant GitLab compatible (Gitea/Forgejo in a
    "GitLab API compat mode" misconfiguration) returns a /user body
    missing the numeric ``id``. Without an id we can't persist the
    stringified ``user_id`` field (T-GL-S16 / README §A.3), so we
    bail with ``userinfo``. Persisting a placeholder would corrupt
    the upstream ``Secrets.gitlab.user_id`` invariant downstream.
    """
    mock_gitlab_http.userinfo_response_status = 200
    mock_gitlab_http.userinfo_response_body = {
        # `id` deliberately absent
        'username': 'octocat-gl',
        'name': 'Octocat',
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'userinfo'
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_userinfo_missing_username_field_reports_reason_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user 200 with valid JSON but no ``username`` field → ``reason=userinfo``.

    Mirror of the missing-``id`` case — both fields are required for
    the persistence step (T-GL-S16 mandates the
    ``{token, refresh_token, user_id, username, host, linked_at}``
    key set). A regression that persisted with ``username: None``
    would render as a blank row in the Flutter linked-providers UI
    (T-GL-F5) and break the success-redirect ``?username=`` param too.
    """
    mock_gitlab_http.userinfo_response_status = 200
    mock_gitlab_http.userinfo_response_body = {
        'id': 9001,
        # `username` deliberately absent
        'name': 'Octocat',
    }
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'userinfo'
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


# ─── 3. Network timeout → reason=network ────────────────────────────────


def test_token_exchange_timeout_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange ``TimeoutException`` → HTTP 302.

    The 10s ``GITLAB_HTTP_TIMEOUT_SECONDS`` (T-GL-S6) wraps every
    outbound call. A timeout raised inside ``async with _http_client()``
    must be caught and translated to a redirect — propagating the
    exception would surface as a 500 from FastAPI's default handler,
    dead-ending the Flutter in-app browser.
    """
    mock_gitlab_http.simulate_token_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert resp.status_code == 302


def test_token_exchange_timeout_reports_reason_network(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange timeout → ``reason=network`` (NOT ``token_exchange``).

    Diagnostic distinction: ``network`` means we never got a response
    from gitlab.com (egress, DNS, GitLab gateway hung); ``token_exchange``
    means GitLab responded but rejected the code. Conflating them would
    send operators chasing a non-existent OAuth config issue when the
    real problem is a network egress firewall blocking outbound HTTPS.
    """
    mock_gitlab_http.simulate_token_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'network'


def test_token_exchange_timeout_redirects_to_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Network-timeout failure honours the saved Flutter callback URL.

    Same scheme/host/path invariant as the token-exchange and userinfo
    failure paths — the in-app browser listener must wake up regardless
    of which failure mode fired.
    """
    mock_gitlab_http.simulate_token_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL


def test_token_exchange_timeout_does_not_persist_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``provider_tokens.json`` is NOT written when token-exchange times out.

    Never-persist-on-failure invariant — same as the 400 and 401
    cases above, but the failure mode is structurally distinct
    (exception raised vs status code returned). Both branches of the
    callback's error-handling code must respect the same contract.
    """
    mock_gitlab_http.simulate_token_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_userinfo_timeout_reports_reason_network(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user ``TimeoutException`` → ``reason=network``.

    A timeout on the SECOND call must surface the same ``network``
    code as a timeout on the first call. The diagnostic is identical
    from the operator's perspective: gitlab.com became unreachable
    mid-dance. The fact that we have a valid access_token in memory
    at this point is irrelevant — it's never persisted (next test).
    """
    mock_gitlab_http.simulate_userinfo_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'network'


def test_userinfo_timeout_does_not_persist_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """/user timeout: token in memory but NOT persisted to disk.

    The access token came back from a successful token-exchange and
    lives in the request scope at the moment the userinfo timeout
    fires. Persisting it with no ``username`` (or a placeholder)
    would put the user in the same broken state as the userinfo-401
    case (unrenderable Flutter row, unrecoverable without manual
    file edit). The never-persist contract must hold even when the
    in-memory token is structurally usable.
    """
    mock_gitlab_http.simulate_userinfo_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_userinfo_timeout_did_call_token_exchange_first(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Userinfo timeout still recorded the prior successful token-exchange.

    Confirms the failure is genuinely on the second call — the
    request log shows ``/oauth/token`` (succeeded, recorded as the
    first request) followed by ``/api/v4/user`` (timed out, recorded
    as the second request before the exception). A regression that
    skipped the token-exchange entirely would surface here as an
    empty request list or as ``/api/v4/user`` alone.
    """
    mock_gitlab_http.simulate_userinfo_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    paths = [r.url.path for r in mock_gitlab_http.requests]
    relevant = [
        p for p in paths if p.endswith('/oauth/token') or p.endswith('/api/v4/user')
    ]
    assert relevant == ['/oauth/token', '/api/v4/user']


def test_userinfo_timeout_carries_provider_gitlab_and_link_failed(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Userinfo timeout: ``provider=gitlab&link=failed`` on the redirect.

    Pinned independently of the reason code — same Flutter parser
    invariants as the 400/401 paths. A regression that emitted
    ``link=ok`` on a failure path would land the controller in the
    success branch and surface a "linked with no username" row.
    """
    mock_gitlab_http.simulate_userinfo_timeout = True
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['failed']


# ─── 4. Cross-cutting: no Set-Cookie clear on failure ───────────────────


def test_token_exchange_400_does_not_clear_state_cookie(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Failure 302 does NOT emit a ``Set-Cookie`` deleting the state cookie.

    The happy-path tests assert the state + redirect cookies ARE
    cleared on success (replay defence). On failure, the cookies
    remain — the user is expected to retry the link flow, and the
    cookies' own ``Max-Age`` (10 minutes) bounds the replay window
    naturally. Pinning the no-clear behaviour here surfaces a
    regression where the failure handler accidentally invoked
    ``delete_cookie`` (which would force the user to restart from
    ``link/start`` for any retry, breaking the in-app retry UX).
    """
    mock_gitlab_http.token_response_status = 400
    mock_gitlab_http.token_response_body = {'error': 'invalid_grant'}
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    set_cookies = resp.headers.get_list('set-cookie')
    state_deletions = [
        h
        for h in set_cookies
        if h.startswith(f'{gitlab_oauth.STATE_COOKIE_NAME}=')
        and ('max-age=0' in h.lower() or 'expires=' in h.lower())
    ]
    assert state_deletions == []
