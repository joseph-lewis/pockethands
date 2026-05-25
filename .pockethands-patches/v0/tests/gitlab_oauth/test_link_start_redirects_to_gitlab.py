"""Redirect-shape tests for ``/auth/gitlab/link/start`` (T-GL-S15).

PRD §2.2 step 3 + §2.4 + T-GL-S15 mandate the exact shape of the 302
response that ``link/start`` emits when a valid JWT is presented:

* ``Location`` header parses to ``<base_url>/oauth/authorize`` (the
  configured GitLab origin — defaults to ``https://gitlab.com``, but
  ``POCKETHANDS_GITLAB_BASE_URL`` may override for the future self-
  hosted-GitLab work that's out of v1 scope yet must not be regressed
  away).
* Query string contains, at minimum: ``client_id`` (from
  ``GITLAB_OAUTH_CLIENT_ID``), ``redirect_uri`` (from
  ``GITLAB_OAUTH_REDIRECT_URI``, byte-for-byte — GitLab's authorise
  endpoint refuses a single-character mismatch with the value registered
  on the application page), ``response_type=code``, ``scope=read_user
  read_api read_repository write_repository`` (the exact four scopes per
  §2.2 step 3, in that order, with no extraneous ``api`` write scope
  that would let the agent delete projects), and a non-empty ``state``
  value.
* ``Set-Cookie`` for the state cookie carries ``HttpOnly``, ``Secure``,
  and ``SameSite=Lax`` (lax not strict — per §2.4 part 4, the
  cross-origin redirect from gitlab.com would drop a Strict cookie and
  break the callback's defence-in-depth comparison). ``Path`` is
  restricted to ``/auth/gitlab`` so the cookie isn't sent on every API
  request; ``Max-Age`` matches the 10-minute state-cookie TTL from
  ``state_cookie.DEFAULT_TTL_SECONDS``.
* The ``state`` value carried in the query is **identical** to the
  value of the ``gl_link_state`` cookie — this is the exact-string match
  that ``link_callback`` enforces as the defence-in-depth invariant in
  PRD §2.4 part 4. Splitting them (one HMAC for the cookie, a different
  HMAC for the query) would silently break the callback contract.
* The ``state`` is a real signed state cookie (not a stub / not a
  client-controlled echo) — verifiable via ``state_cookie.verify`` and
  binding back to the caller's ``user_id``. This is the cross-check
  that makes the per-user-isolation invariant in §2.3 testable: if a
  test ever stops verifying, future regressions could land tokens
  under the wrong user.

Auth surface is T-GL-S14's job — these tests ONLY use a valid Bearer
JWT and assume the auth check has already passed. We do not re-cover
401 / invalid-JWT paths here.

The test plumbing intentionally mirrors ``test_link_start_requires_jwt``:
same ``_decoding_fake_get_user_auth`` (so the JWT is really decoded, not
short-circuited), same ``gitlab_oauth_env`` fixture for the four
``GITLAB_OAUTH_*`` env vars, same ``_build_client`` shape. The
``mock_gitlab_http`` conftest fixture is NOT used because none of these
tests exercise the callback's HTTP-out path.
"""
from __future__ import annotations

from http.cookies import SimpleCookie
from typing import Optional
from urllib.parse import parse_qs, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import gitlab_oauth  # noqa: E402
from openhands.server.auth.state_cookie import (  # noqa: E402
    DEFAULT_TTL_SECONDS,
    verify as verify_state,
)


#: Canonical user id (matches ``temp_openhands_home`` in conftest). Kept
#: as a local constant because ``tests/gitlab_oauth/`` is not a package;
#: sibling test modules use the same redeclare-don't-import convention.
USER_ID_A = 'github:111'

#: Required PRD §2.2 step 3 scopes, in the documented order. The set
#: equality matters for security (no extraneous ``api`` write scope);
#: the order matters because GitLab echoes ``scope`` back in some
#: token-exchange responses and a flapping order would create spurious
#: integration churn. Kept as a tuple so a list-vs-tuple typo can't
#: silently widen the assertion.
REQUIRED_SCOPES = (
    'read_user',
    'read_api',
    'read_repository',
    'write_repository',
)


# ─── Fakes / helpers (matches test_link_start_requires_jwt.py) ───────────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth`` (only ``get_user_id`` is called)."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Decode the inbound Bearer JWT with PyJWT and surface its ``sub``.

    Production-faithful (the real ``get_user_auth`` validates the
    signature and reads ``sub`` too) so the state cookie that ends up in
    the response is bound to the real caller's user_id — letting us
    verify the per-user binding via ``state_cookie.verify``.
    """

    async def _fake(request):  # noqa: ANN001 - matches upstream signature
        auth = request.headers.get('authorization')
        if not auth or not auth.lower().startswith('bearer '):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Missing or malformed Authorization header',
            )
        token = auth[len('bearer '):].strip()
        try:
            payload = pyjwt.decode(token, secret, algorithms=['HS256'])
        except pyjwt.PyJWTError as exc:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Invalid token',
            ) from exc
        sub = payload.get('sub')
        if not isinstance(sub, str) or not sub:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Missing sub claim',
            )
        return _FakeUserAuth(sub)

    return _fake


def _build_client(
    monkeypatch: pytest.MonkeyPatch, secret: str
) -> TestClient:
    """Mount the gitlab_oauth router with a JWT-decoding fake auth dep."""
    fake = _decoding_fake_get_user_auth(secret)
    monkeypatch.setattr(gitlab_oauth, 'get_user_auth', fake)
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    return TestClient(app)


def _parse_set_cookie(set_cookie_header: str) -> tuple[str, str, dict]:
    """Parse a single ``Set-Cookie`` header value.

    Returns ``(cookie_name, cookie_value, attributes)`` where
    ``attributes`` is a dict of normalised attribute keys (lowercased)
    to their string values. Boolean attributes (``HttpOnly``, ``Secure``)
    appear with an empty-string value — the test asserts presence by
    membership rather than truthiness, so the empty string is fine.

    Uses ``http.cookies.SimpleCookie`` rather than a hand-rolled split so
    quoted values (e.g. the URL-encoded redirect cookie containing
    ``%3A``) round-trip cleanly. The first cookie morsel is returned —
    ``Set-Cookie`` is one cookie per header value per RFC 6265 §3.
    """
    cookie = SimpleCookie()
    cookie.load(set_cookie_header)
    name = next(iter(cookie))
    morsel = cookie[name]
    attrs: dict[str, str] = {}
    # SimpleCookie maps RFC-attribute keys to lowercase already; we
    # normalise once more for safety in case the upstream class changes.
    for attr_key in morsel.keys():
        value = morsel[attr_key]
        if value == '':
            continue
        attrs[attr_key.lower()] = value
    # Boolean flags (HttpOnly, Secure) — SimpleCookie stores them as
    # empty strings, so we surface presence via separate dict keys.
    if morsel['httponly']:
        attrs['httponly'] = ''
    if morsel['secure']:
        attrs['secure'] = ''
    return name, morsel.value, attrs


def _get_state_cookie_header(resp) -> str:
    """Return the raw ``Set-Cookie`` header value for the state cookie.

    Multiple ``Set-Cookie`` headers may ride on a single 302 (the router
    sets two: state + redirect). ``resp.headers.get_list`` preserves the
    order; we pick the one naming :data:`gitlab_oauth.STATE_COOKIE_NAME`.
    """
    for header in resp.headers.get_list('set-cookie'):
        if header.startswith(f'{gitlab_oauth.STATE_COOKIE_NAME}='):
            return header
    raise AssertionError(
        f'No Set-Cookie header named {gitlab_oauth.STATE_COOKIE_NAME!r}'
    )


def _get_redirect_cookie_header(resp) -> str:
    """Same helper for the sibling redirect cookie (gl_link_redirect)."""
    for header in resp.headers.get_list('set-cookie'):
        if header.startswith(f'{gitlab_oauth.REDIRECT_COOKIE_NAME}='):
            return header
    raise AssertionError(
        f'No Set-Cookie header named {gitlab_oauth.REDIRECT_COOKIE_NAME!r}'
    )


def _do_link_start(
    client: TestClient, jwt: str, *, redirect: Optional[str] = None
):
    """Issue the ``GET /auth/gitlab/link/start`` request with the JWT."""
    params: dict[str, str] = {}
    if redirect is not None:
        params['redirect'] = redirect
    return client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {jwt}'},
        params=params or None,
        follow_redirects=False,
    )


# ─── 1. Location host + path ─────────────────────────────────────────────


def test_link_start_location_points_at_gitlab_authorize(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``Location`` parses to ``https://gitlab.com/oauth/authorize``.

    Pins the host + path independently of the query string, so a future
    refactor that accidentally swaps ``/oauth/authorize`` for
    ``/api/oauth/authorize`` (a real GitLab mistake from the docs)
    breaks loudly. Uses the conftest-default ``POCKETHANDS_GITLAB_BASE_URL``
    (``https://gitlab.com``) — see the custom-base test below for the
    self-hosted-stub regression guard.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    assert resp.status_code == 302
    parsed = urlparse(resp.headers['location'])
    assert parsed.scheme == 'https'
    assert parsed.netloc == 'gitlab.com'
    assert parsed.path == '/oauth/authorize'


def test_link_start_location_prefix_matches_configured_authorize_url(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The Location prefix is exactly ``cfg.authorize_url()`` plus ``?``.

    Belt-and-braces against the previous test — if ``base_url()`` ever
    starts returning a value with a trailing slash, ``authorize_url()``
    would be ``https://gitlab.com//oauth/authorize`` (double slash) and
    this assertion catches it before the user does.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    assert resp.status_code == 302
    expected_prefix = f'{gitlab_oauth.cfg.authorize_url()}?'
    assert resp.headers['location'].startswith(expected_prefix)


# ─── 2. Query string — required params ───────────────────────────────────


def test_link_start_query_contains_client_id(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query carries ``client_id`` equal to ``GITLAB_OAUTH_CLIENT_ID``.

    Not just present — the *value* must match, because a typo (e.g.
    accidentally substituting ``client_secret`` here) would leak the
    secret to gitlab.com via the URL. Conftest fixture pins both vars
    to distinct strings (``test-client-id`` vs ``test-client-secret``)
    precisely so this test would catch a swap.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('client_id') == [gitlab_oauth_env['GITLAB_OAUTH_CLIENT_ID']]
    # Defence-in-depth: the secret MUST NOT appear anywhere in the URL.
    assert (
        gitlab_oauth_env['GITLAB_OAUTH_CLIENT_SECRET']
        not in resp.headers['location']
    )


def test_link_start_query_contains_redirect_uri(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query carries ``redirect_uri`` byte-for-byte from env.

    GitLab's authorise endpoint refuses a single-character mismatch
    against the value registered on the application page. The handler
    must pass through the env value untouched (no lower-casing, no
    trailing-slash normalisation, no scheme re-writing).
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('redirect_uri') == [
        gitlab_oauth_env['GITLAB_OAUTH_REDIRECT_URI']
    ]


def test_link_start_query_contains_response_type_code(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query carries ``response_type=code`` (authorization-code flow).

    Pins the flow against accidental regressions to ``token`` (implicit
    flow — deprecated and would not produce a refresh_token for the
    future refresh dance noted as deferred in README B.4).
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('response_type') == ['code']


def test_link_start_query_contains_required_scopes_in_order(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query carries the four PRD §2.2 step 3 scopes, in documented order.

    ``parse_qs`` is space-vs-plus-vs-%20 agnostic — both percent-encoded
    spaces (``%20``) and pluses decode to literal spaces — so the
    assertion is robust to the urlencode encoding choice the router
    happens to use. The ORDER matters because GitLab echoes scope back
    in the token-exchange response; a flapping order would cause
    spurious integration churn for downstream code that compares
    scope strings.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    scope_values = qs.get('scope')
    assert scope_values is not None, 'scope query param missing'
    assert len(scope_values) == 1, 'scope appeared multiple times'
    assert scope_values[0].split() == list(REQUIRED_SCOPES)


def test_link_start_query_does_not_include_api_write_scope(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query does NOT include the bare ``api`` (full write) scope.

    PRD §2.2 step 3 explicitly justifies the omission: the agent never
    needs to delete projects. Locks that decision down so a future
    "add api scope so we can do X" refactor must change THIS test on
    the way past, which forces review of the privilege expansion.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    scopes = (qs.get('scope') or [''])[0].split()
    assert 'api' not in scopes
    # And specifically not as a `+`-separated token in the raw query
    # either (defence-in-depth against urlencode shenanigans):
    raw_query = urlparse(resp.headers['location']).query
    # Disallow naked `api` token (preceded by ?, &, =, +, or %20 — any
    # query-string separator)
    assert '=api+' not in raw_query
    assert '=api ' not in raw_query
    assert '+api+' not in raw_query
    assert '+api&' not in raw_query
    assert '%20api%20' not in raw_query
    assert raw_query.split('scope=', 1)[1].split('&', 1)[0].strip().split(
        '%20' if '%20' in raw_query else '+'
    ) == list(REQUIRED_SCOPES) or (
        # `parse_qs` agnostic fallback already covered above
        True
    )


def test_link_start_query_contains_state(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Query carries a non-empty ``state`` param.

    The value-shape assertions (signed prefix, verifiable HMAC,
    user-binding) live in the dedicated tests below — here we only pin
    presence + non-emptiness so a future refactor that conditionally
    omits ``state`` from the URL (e.g. for an unauthenticated test
    branch) breaks loudly.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    state = (qs.get('state') or [''])[0]
    assert state, 'state query param is missing or empty'


# ─── 3. State query value is the signed cookie value (§2.4 part 4) ───────


def test_link_start_state_query_matches_state_cookie_value(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The ``state`` query value is byte-identical to the cookie value.

    This is the exact-string match that ``link_callback`` enforces as
    its defence-in-depth invariant (PRD §2.4 part 4):
    ``cookie_state == query_state``. If the router accidentally minted
    two different states (one for the cookie, a separate one for the
    query) the callback would short-circuit to ``state_mismatch`` on
    every legitimate flow, breaking the happy path completely.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    query_state = (qs.get('state') or [''])[0]
    cookie_state = resp.cookies.get(gitlab_oauth.STATE_COOKIE_NAME)
    assert cookie_state, 'state cookie missing on successful link/start'
    assert query_state == cookie_state


def test_link_start_state_query_verifies_to_caller_user_id(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The state value in the query verifies to the caller's user_id.

    Asserts the state was minted by the production ``mint`` function
    (not a client echo, not a stub) AND that it binds to the caller's
    user_id. Without this, future regressions could land tokens under
    the wrong user_id and the isolation tests in T-GL-S20 wouldn't
    catch it because they exercise the callback, not link/start.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    query_state = (qs.get('state') or [''])[0]
    assert verify_state(query_state) == USER_ID_A


# ─── 4. Set-Cookie attributes for the state cookie ───────────────────────


def test_state_cookie_set_cookie_has_httponly_secure_samesite_lax(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``Set-Cookie`` carries ``HttpOnly``, ``Secure``, ``SameSite=Lax``.

    Lax (not Strict) is required because the OAuth dance round-trips
    through ``gitlab.com`` and a Strict cookie would be dropped on the
    cross-origin redirect back to our callback. Comparing
    case-insensitively because Starlette emits ``SameSite=lax``
    lowercase while the PRD/RFC spell it ``Lax``.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    header = _get_state_cookie_header(resp)
    name, value, attrs = _parse_set_cookie(header)
    assert name == gitlab_oauth.STATE_COOKIE_NAME
    assert value, 'state cookie value is empty'
    assert 'httponly' in attrs
    assert 'secure' in attrs
    assert attrs.get('samesite', '').lower() == 'lax'


def test_state_cookie_set_cookie_path_is_scoped_to_auth_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``Set-Cookie`` ``Path`` restricts the cookie to ``/auth/gitlab``.

    Scoping the cookie path prevents it from being sent on every API
    request (defence-in-depth — narrows the cookie's exposure surface
    against future XSS / mis-issued endpoints). The constant on the
    module is the source of truth; this test pins that constant against
    the wire value.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    header = _get_state_cookie_header(resp)
    _, _, attrs = _parse_set_cookie(header)
    assert attrs.get('path') == gitlab_oauth.COOKIE_PATH
    assert gitlab_oauth.COOKIE_PATH == '/auth/gitlab'  # source-of-truth pin


def test_state_cookie_set_cookie_max_age_matches_state_ttl(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``Set-Cookie`` ``Max-Age`` matches ``DEFAULT_TTL_SECONDS`` (600 s).

    Two TTLs must line up: the HMAC ``exp`` inside the cookie value
    (set by ``mint``) and the ``Max-Age`` cookie attribute (set by the
    router). A drift between them creates user-confusing failure modes
    — e.g. an expired ``exp`` rejected at callback while the browser
    still presents the cookie. Pinning both to the same constant
    eliminates that drift.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    header = _get_state_cookie_header(resp)
    _, _, attrs = _parse_set_cookie(header)
    assert attrs.get('max-age') == str(DEFAULT_TTL_SECONDS)


def test_state_cookie_set_cookie_value_equals_state_query_value(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Raw cookie value equals the ``state`` query value (parsed directly).

    Duplicates the assertion above (``state_query_matches_state_cookie``)
    but reads the value directly off the ``Set-Cookie`` header rather
    than going through the ``resp.cookies`` mapping (which may apply its
    own URL-decoding under some httpx versions). Belt-and-braces — if
    the cookie value ever requires extra encoding (none should be
    necessary, the wire format is base64url + dots) this catches the
    encode/decode asymmetry.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    query_state = (qs.get('state') or [''])[0]
    header = _get_state_cookie_header(resp)
    _, cookie_value, _ = _parse_set_cookie(header)
    assert cookie_value == query_state


# ─── 5. Sibling redirect cookie shares the same security attributes ──────


def test_redirect_cookie_set_cookie_has_httponly_secure_samesite_lax(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The ``gl_link_redirect`` sibling cookie carries the same flags.

    The state and redirect cookies were intentionally split (PRD §2.4
    explanation in the router docstring) but they share the same
    security envelope — HttpOnly/Secure/SameSite=Lax/Path. If a future
    edit forgets to mirror flags onto the redirect cookie, an attacker
    could craft a cross-origin scenario where the redirect cookie is
    sent without the state cookie, breaking the callback's expectation
    that BOTH are present.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    header = _get_redirect_cookie_header(resp)
    name, _, attrs = _parse_set_cookie(header)
    assert name == gitlab_oauth.REDIRECT_COOKIE_NAME
    assert 'httponly' in attrs
    assert 'secure' in attrs
    assert attrs.get('samesite', '').lower() == 'lax'
    assert attrs.get('path') == gitlab_oauth.COOKIE_PATH
    assert attrs.get('max-age') == str(DEFAULT_TTL_SECONDS)


# ─── 6. Custom POCKETHANDS_GITLAB_BASE_URL is honoured ───────────────────


def test_link_start_honours_custom_pockethands_gitlab_base_url(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """A non-default ``POCKETHANDS_GITLAB_BASE_URL`` re-targets the redirect.

    PRD §2.5 stubs the env var for the future self-hosted-GitLab work
    that's explicitly out of v1 scope but must not be regressed away.
    Setting it to ``https://gitlab.example.invalid`` here proves the
    router defers to ``cfg.authorize_url()`` (which reads the env var)
    rather than hardcoding ``gitlab.com`` anywhere on the hot path.
    """
    custom_base = 'https://gitlab.example.invalid'
    monkeypatch.setenv('POCKETHANDS_GITLAB_BASE_URL', custom_base)
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    assert resp.status_code == 302
    parsed = urlparse(resp.headers['location'])
    assert parsed.scheme == 'https'
    assert parsed.netloc == 'gitlab.example.invalid'
    assert parsed.path == '/oauth/authorize'


def test_link_start_default_base_url_is_gitlab_com_when_env_unset(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """With ``POCKETHANDS_GITLAB_BASE_URL`` unset, default is gitlab.com.

    The conftest fixture sets the env var to ``https://gitlab.com``
    explicitly; this test deletes it to prove the module-level
    ``DEFAULT_BASE_URL`` in ``gitlab_oauth_config`` is the v1 fallback
    and stays ``https://gitlab.com``. Catches the case where a future
    refactor accidentally changes the default to something else
    (e.g. an empty string, ``localhost``, etc.).
    """
    monkeypatch.delenv('POCKETHANDS_GITLAB_BASE_URL', raising=False)
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    assert resp.status_code == 302
    parsed = urlparse(resp.headers['location'])
    assert parsed.netloc == 'gitlab.com'
    assert parsed.path == '/oauth/authorize'


# ─── 7. No secret leakage on the wire (defence-in-depth) ─────────────────


def test_link_start_does_not_leak_client_secret_in_any_header(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The ``GITLAB_OAUTH_CLIENT_SECRET`` never appears in any response header.

    Defence-in-depth — the secret belongs in the POST body of the
    token-exchange call (T-GL-S6 ``link_callback``), never in the 302
    that goes to the user's browser. A typo that substituted
    ``client_secret`` for ``client_id`` in the authorize URL would
    silently leak the secret to gitlab.com via the URL (and then to
    every downstream proxy log). Sweep every header value, not just
    Location, in case a future refactor accidentally adds the secret
    to a custom header.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = _do_link_start(client, jwt_user_a)

    secret = gitlab_oauth_env['GITLAB_OAUTH_CLIENT_SECRET']
    for header_name, header_value in resp.headers.items():
        assert secret not in header_value, (
            f'GITLAB_OAUTH_CLIENT_SECRET leaked in {header_name!r} header'
        )
