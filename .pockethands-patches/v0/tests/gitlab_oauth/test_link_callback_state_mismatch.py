"""State-mismatch / tampered-HMAC tests for ``/auth/gitlab/link/callback``.

T-GL-S17 part 1. PRD §2.4 part 4 (defence-in-depth state comparison) +
PRD §2.4 part 2 (HMAC integrity) mandate that ``link_callback``:

* Rejects requests where the ``gl_link_state`` cookie value is NOT
  byte-for-byte equal to the inbound ``?state=`` query parameter. The
  defence-in-depth comparison protects against a class of CSRF where an
  attacker can plant the cookie via a sibling subdomain but can't
  control the ``?state=`` value the OAuth dance round-trips through
  GitLab.
* Rejects requests where either side is missing. A request with a
  cookie but no query (or vice versa) is structurally impossible from
  the real OAuth dance — surfacing this as a clean ``state_mismatch``
  failure prevents an attacker from probing for half-state behaviour.
* Rejects requests whose state cookie has a tampered payload+HMAC. The
  state cookie's HMAC is the security invariant for §2.4 part 2 —
  any byte mutation outside the canonical mint format fails verify
  and surfaces as ``state_invalid`` (distinct from ``state_mismatch``
  because the operator triage path differs: ``state_mismatch`` is a
  client/network bug, ``state_invalid`` is either an active attack or
  a server secret rotation gone wrong).

The failure-mode contract is:

* ``state_mismatch`` — cookie and query disagree, or either is absent.
* ``state_invalid`` — cookie present + query present + equal, but the
  HMAC doesn't verify (tampered) OR the payload is malformed.

Both surface as HTTP 302 to the saved redirect URL with
``?provider=gitlab&link=failed&reason=<code>`` — the Flutter
``gitlab_link_service.dart`` (T-GL-F3) parses these into
``LinkResult.failed(reason)``.

No outbound HTTP call to GitLab is made on any of these paths. We
inject ``mock_gitlab_http`` for parity with the happy-path test setup,
but also assert that ``mock_gitlab_http.requests`` stays empty — a
regression that called the token-exchange endpoint BEFORE verifying
state would let an attacker burn rate-limit against GitLab and leak
information about the configured client_id via the ``Origin`` /
``Referer`` headers.

Test plumbing mirrors ``test_link_callback_happy_path.py``:

* Mount the router on a bare ``FastAPI`` app with a stub
  ``get_user_auth`` that 401s if called (the callback never calls it
  — auth comes from the state cookie).
* Use ``temp_openhands_home`` + ``gitlab_oauth_env`` so
  ``cfg.is_configured()`` is True and ``OPENHANDS_JWT_SECRET`` is set.
* Use ``mint_state`` from the production module so a "valid" cookie
  is genuinely signed under the right secret (the tests that need a
  "wrong cookie" then mutate this value byte-by-byte).

Per-user binding regressions (state cookie minted for user A, callback
fires with user B's file in place) live in
``test_link_callback_user_id_binding.py``. Expiry-window regressions
live in ``test_link_callback_state_expired.py``. This module covers
ONLY mismatch + tamper.
"""
from __future__ import annotations

import json
from base64 import urlsafe_b64decode, urlsafe_b64encode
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
from openhands.server.auth.state_cookie import (  # noqa: E402
    PREFIX as STATE_PREFIX,
    mint as mint_state,
)


#: Canonical user id matching ``temp_openhands_home`` (the conftest
#: fixture pre-seeds ``~/.openhands/users/github:111/`` for this id).
#: Redeclared locally because ``tests/gitlab_oauth/`` is not a package
#: — sibling test modules follow the same redeclare-don't-import
#: convention as ``test_link_callback_happy_path.py``.
USER_ID_A = 'github:111'

#: Default redirect URL — what ``link/start`` saves into the redirect
#: cookie and what the callback honours on every failure path.
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: Opaque OAuth code echoed by GitLab. The callback never reaches the
#: token-exchange step in any of these tests (state fails first), so
#: the value is purely structural — present in the query to look like
#: a real callback URL.
AUTH_CODE = 'gitlab-authcode-fixture-state-mismatch'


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
    would make the test fail in an obvious way.
    """
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router with the mocked HTTP client wired in.

    Even though these tests don't exercise the outbound HTTP path, we
    still monkeypatch ``_http_client`` so that IF a regression let the
    callback proceed past state verification, the spurious request
    would land in the mock (and we'd see it in ``mock_http.requests``)
    rather than escape to the real ``gitlab.com``.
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
    state_query: Optional[str],
    cookies: dict[str, str],
):
    """Issue ``GET /auth/gitlab/link/callback`` with cookies + ``?state=``.

    ``state_query=None`` means omit the ``?state=`` query param entirely
    (distinct from passing an empty string, which the callback also
    rejects as ``state_mismatch``).
    """
    client.cookies.clear()
    for name, value in cookies.items():
        client.cookies.set(name, value)
    params: dict[str, str] = {'code': code}
    if state_query is not None:
        params['state'] = state_query
    return client.get(
        '/auth/gitlab/link/callback',
        params=params,
        follow_redirects=False,
    )


def _make_cookies(
    state_value: Optional[str], redirect_url: str
) -> dict[str, str]:
    """Build cookie dict; omit the state cookie when ``state_value`` is None."""
    cookies: dict[str, str] = {
        gitlab_oauth.REDIRECT_COOKIE_NAME: quote(redirect_url, safe=''),
    }
    if state_value is not None:
        cookies[gitlab_oauth.STATE_COOKIE_NAME] = state_value
    return cookies


def _reason_of(response) -> Optional[str]:
    """Return the ``reason`` query param of the Location header, if any."""
    location = response.headers.get('location')
    if not location:
        return None
    qs = parse_qs(urlparse(location).query)
    values = qs.get('reason')
    return values[0] if values else None


def _provider_tokens_path(home: Path, user_id: str) -> Path:
    return home / '.openhands' / 'users' / user_id / 'provider_tokens.json'


# ─── 1. Mismatch: cookie and query disagree ──────────────────────────────


def test_callback_state_cookie_differs_from_query_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Different cookie / query state values → 302 (not 400).

    PRD §1.2 fixes the failure surface as a redirect-with-reason rather
    than a JSON 400 — Flutter's ``flutter_web_auth_2`` listener only
    fires on the registered scheme (``oh://``), so a 400 body would
    leave the in-app browser stuck on a blank page. The 302 ensures the
    listener wakes up and the controller can render the failure state.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    assert resp.status_code == 302


def test_callback_state_cookie_differs_from_query_reports_state_mismatch(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Mismatched values → ``reason=state_mismatch`` (NOT ``state_invalid``).

    The two reason codes are diagnostically distinct: ``state_mismatch``
    surfaces a client/network bug (the dance lost a cookie somewhere);
    ``state_invalid`` surfaces a cryptographic problem (active attack
    or server secret rotation). Conflating them would make operator
    triage harder.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    assert _reason_of(resp) == 'state_mismatch'


def test_callback_state_mismatch_redirects_to_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The failure redirect honours the saved redirect cookie verbatim.

    Even on failure, the Flutter callback URL must be reached — a 302
    that landed on a different host/scheme would prevent the in-app
    browser listener from waking up at all, so the user would see a
    blank screen rather than a failure state.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL


def test_callback_state_mismatch_carries_provider_and_link_failed(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The failure redirect query carries ``provider=gitlab`` + ``link=failed``.

    The Flutter ``LinkResult`` parser dispatches on these two fields
    plus ``reason``; missing either would make the controller treat the
    response as a successful link with no username (broken UI), or
    fail to recognise the callback as the GitLab link callback at all.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['failed']


def test_callback_state_mismatch_does_not_call_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No outbound HTTP request happens before state is verified.

    Calling ``/oauth/token`` BEFORE verifying state would let an
    attacker probe the token-exchange surface (e.g. for the configured
    ``client_id`` value via the request body that GitLab would echo on
    a 400). The state check must short-circuit the entire token-fetch
    path, not just the persistence step.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    assert mock_gitlab_http.requests == []


def test_callback_state_mismatch_does_not_write_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No file is written when the state check fails.

    Persistence runs LAST on the happy path. Asserting the file's
    absence is belt-and-braces: any future refactor that reordered
    steps (e.g. wrote provisional tokens BEFORE the /user lookup) would
    fail here too.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    _do_callback(
        client,
        code=AUTH_CODE,
        state_query='not-the-same-value-as-cookie',
        cookies=cookies,
    )

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


# ─── 2. Mismatch: one side missing ───────────────────────────────────────


def test_callback_missing_cookie_reports_state_mismatch(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No state cookie sent → ``state_mismatch`` (cookie expired / stripped)."""
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(state_value=None, redirect_url=EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=valid_state,
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_mismatch'


def test_callback_missing_query_state_reports_state_mismatch(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No ``?state=`` query → ``state_mismatch``.

    GitLab always echoes the ``state`` value back on the callback — a
    missing one means the redirect was forged or intercepted. We reject
    rather than fall back to the cookie value alone (which would defeat
    the defence-in-depth comparison entirely).
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=None,
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_mismatch'


def test_callback_empty_query_state_reports_state_mismatch(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``?state=`` present-but-empty → ``state_mismatch``.

    A ``?state=`` with an empty value would compare unequal to the
    real cookie value AND would also fail a ``not query_state`` falsy
    check — either path produces ``state_mismatch``. Pinning the
    behaviour here so a future refactor that switches from
    ``not query_state`` to ``query_state is None`` doesn't quietly
    accept empty values.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    cookies = _make_cookies(valid_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query='',
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_mismatch'


def test_callback_both_missing_reports_state_mismatch(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Neither cookie nor query → still ``state_mismatch``.

    A naked GET ``/auth/gitlab/link/callback`` (e.g. someone bookmarked
    the URL and revisited it) must fall through the same failure path.
    The redirect query carries the failure code so the Flutter listener
    sees a clean ``LinkResult.failed('state_mismatch')`` rather than
    hanging.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    cookies = _make_cookies(state_value=None, redirect_url=EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=None,
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_mismatch'


# ─── 3. Tampered HMAC: cookie+query match but cookie's signature is bad ──


def _b64_unpad_decode(text: str) -> bytes:
    """Decode an unpadded URL-safe base64 string back to bytes."""
    pad = '=' * (-len(text) % 4)
    return urlsafe_b64decode(text + pad)


def _b64_unpad_encode(data: bytes) -> str:
    return urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _tamper_state_payload(token: str, mutate_user_id_to: str) -> str:
    """Forge a state cookie with a mutated user_id but the ORIGINAL HMAC.

    Decodes the cookie's payload segment, swaps ``user_id`` for the
    supplied value, re-encodes the payload, and re-assembles the
    cookie with the unchanged HMAC. This is the exact attack the
    cookie's HMAC integrity is designed to defeat — the verifier sees
    the mismatch and raises ``StateCookieInvalid``.
    """
    body = token[len(STATE_PREFIX):]
    payload_b64, mac_b64 = body.split('.')
    payload = json.loads(_b64_unpad_decode(payload_b64))
    payload['user_id'] = mutate_user_id_to
    new_payload_b64 = _b64_unpad_encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    return f'{STATE_PREFIX}{new_payload_b64}.{mac_b64}'


def test_callback_tampered_hmac_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A tampered state cookie still produces a 302 (no 500 leak).

    A 500 would surface the failure mode to the attacker as "you broke
    something" rather than "you're not authenticated"; the 302 path
    preserves the standard failure UX.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    tampered = _tamper_state_payload(valid_state, 'github:999')
    cookies = _make_cookies(tampered, EXPECTED_REDIRECT_URL)

    # The QUERY also has the tampered value so the byte-compare
    # passes — we want HMAC verification to be the deciding gate, not
    # the cookie-vs-query mismatch.
    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=tampered,
        cookies=cookies,
    )

    assert resp.status_code == 302


def test_callback_tampered_hmac_reports_state_invalid(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Tampered cookie + matching query → ``reason=state_invalid``.

    The reason code is distinct from ``state_mismatch`` (which is for
    cookie/query disagreement). This separation is the operator-triage
    contract: ``state_invalid`` indicates a cryptographic problem
    (active forge attempt OR ``OPENHANDS_JWT_SECRET`` rotation
    invalidating an in-flight cookie). A regression that collapsed the
    two reasons into one would obscure security incidents.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    tampered = _tamper_state_payload(valid_state, 'github:999')
    cookies = _make_cookies(tampered, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=tampered,
        cookies=cookies,
    )

    assert _reason_of(resp) == 'state_invalid'


def test_callback_tampered_hmac_does_not_call_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No outbound HTTP request when the HMAC fails.

    Same defensive contract as state_mismatch — verification must
    short-circuit before any GitLab call.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    tampered = _tamper_state_payload(valid_state, 'github:999')
    cookies = _make_cookies(tampered, EXPECTED_REDIRECT_URL)

    _do_callback(
        client,
        code=AUTH_CODE,
        state_query=tampered,
        cookies=cookies,
    )

    assert mock_gitlab_http.requests == []


def test_callback_tampered_hmac_does_not_write_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """No file is written when the HMAC verification fails.

    Belt-and-braces over the "no outbound HTTP" assertion — even if
    persistence somehow ran without the GitLab calls, we'd want it to
    not land tokens. Asserting BOTH absences pins the failure-path
    contract from both ends.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_state = mint_state(USER_ID_A)
    tampered = _tamper_state_payload(valid_state, 'github:999')
    cookies = _make_cookies(tampered, EXPECTED_REDIRECT_URL)

    _do_callback(
        client,
        code=AUTH_CODE,
        state_query=tampered,
        cookies=cookies,
    )

    # The would-have-been-tampered user_id (github:999) and the
    # original user_id (github:111) BOTH must be untouched.
    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()
    forged_path = (
        temp_openhands_home / '.openhands' / 'users' / 'github:999'
        / 'provider_tokens.json'
    )
    assert not forged_path.exists()


def test_callback_garbage_state_reports_state_invalid(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Cookie with the right prefix but garbage body → ``state_invalid``.

    Distinct attack from the structured-tamper case: the attacker
    knows the wire prefix (``state.v1.``) but can't forge a payload.
    The verifier rejects this at the segment-split or HMAC-compare
    step. Either way, the surfaced reason is ``state_invalid``.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    garbage_state = f'{STATE_PREFIX}AAAA.BBBB'
    cookies = _make_cookies(garbage_state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=garbage_state,
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_invalid'


def test_callback_wrong_prefix_state_reports_state_invalid(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A state cookie missing the ``state.v1.`` prefix is rejected.

    A future v2 format must NEVER round-trip as v1 (the PREFIX is
    part of the HMAC input precisely to prevent that). Asserting v1
    rejection of a non-v1 prefix locks the version-downgrade defence.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    # An arbitrary opaque string that doesn't carry the v1 prefix.
    wrong_prefix = 'some-other-format-value'
    cookies = _make_cookies(wrong_prefix, EXPECTED_REDIRECT_URL)

    resp = _do_callback(
        client,
        code=AUTH_CODE,
        state_query=wrong_prefix,
        cookies=cookies,
    )

    assert resp.status_code == 302
    assert _reason_of(resp) == 'state_invalid'
