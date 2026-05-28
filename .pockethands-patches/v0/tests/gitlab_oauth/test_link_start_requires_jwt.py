"""Auth-surface tests for ``/auth/gitlab/link/start`` (T-GL-S14).

PRD §1.2 + §5 rule 11 + T-GL-S14 mandate four things about the two
``link/start`` JWT-acceptance paths and one negative assertion about
the linked-providers DELETE:

1. **No JWT → 401.** ``link/start`` with neither an ``Authorization``
   header nor a ``?jwt=`` query param is unauthenticated. PRD §2.4
   forbids minting a state cookie for an unidentified caller, so the
   handler returns 401 *before* touching ``mint_state``.
2. **Invalid JWT → 401.** A garbage Bearer / a garbage ``?jwt=`` both
   reach the upstream auth chain, which raises ``HTTPException(401)``.
   The handler converges that to a 401 response.
3. **Valid JWT via ``Authorization: Bearer`` → 302** to GitLab.
4. **Valid JWT via ``?jwt=`` query → 302** to GitLab. This is the
   browser-redirect-dance fallback (PRD §2.2 step 1 — headers can't
   ride a 302 from the Flutter app's ``flutter_web_auth_2`` open).
5. **BOTH header AND query, header wins.** When the caller supplies
   both, ``_user_id_for_link_start`` prefers the header — the query
   JWT is ignored. The proof is: header carries user A's JWT,
   ``?jwt=`` carries user B's JWT, the resulting state cookie verifies
   to user A (not user B).

And one negative assertion (the "**not accepted on any OTHER endpoint**"
half of T-GL-S14):

6. **``DELETE /api/v1/auth/linked-providers/gitlab`` rejects ``?jwt=``**
   — the query-param JWT fallback is strictly scoped to
   ``/auth/gitlab/link/start`` and EVERY other endpoint must require the
   ``Authorization`` header. Supplying a valid ``?jwt=`` against the
   DELETE returns 401 (because ``_require_user_id`` in
   ``linked_providers.py`` short-circuits to 401 when the header is
   absent). With the header set, the same JWT yields a 204.

The test plumbing follows the push-suite convention:

* The fake ``get_user_auth`` is monkeypatched onto each routes module
  (``gitlab_oauth`` for #1–#5, ``linked_providers`` for #6). The fake
  reads the ``Authorization`` header itself and decodes the JWT with
  PyJWT against the same ``OPENHANDS_JWT_SECRET`` the conftest fixtures
  signed with — so a request that reaches the synthetic Request built
  inside ``_user_id_for_link_start`` (the ``?jwt=`` path) is validated
  end-to-end without us re-implementing JWT verification.
* The ``mock_gitlab_http`` conftest fixture is NOT used here — none of
  these tests exercise the callback's HTTP-out path. The 302 ``Location``
  assertions only need the static prefix to be ``cfg.authorize_url()``.
* ``gitlab_oauth_env`` IS used so ``cfg.is_configured()`` returns True
  (otherwise every ``link/start`` would 503 before the auth check ran
  — that branch is T-GL-S21's territory).
"""
from __future__ import annotations

from typing import Optional
from urllib.parse import parse_qs, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import gitlab_oauth, linked_providers  # noqa: E402
from openhands.server.auth.state_cookie import verify as verify_state  # noqa: E402


#: Two distinct user ids, matching the values seeded by
#: ``temp_openhands_home`` in ``conftest.py``. Redeclared here (rather
#: than imported) because ``tests/gitlab_oauth/`` is not a package and
#: relative imports won't resolve at collection time — the sibling
#: ``test_provider_token_store.py`` uses the same redeclare-don't-import
#: convention.
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'


# ─── Fakes / helpers ─────────────────────────────────────────────────────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth`` (only ``get_user_id`` is called)."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Build a fake ``get_user_auth`` that decodes Bearer JWTs via PyJWT.

    The synthetic Request that ``_user_id_for_link_start`` builds for the
    ``?jwt=`` fallback carries the query JWT as ``Authorization: Bearer
    <jwt>``, so a single header-aware fake serves BOTH the direct-header
    and the query-fallback code paths. This mirrors the way upstream's
    real ``get_user_auth`` reads the header — we're not adding test-only
    behaviour, we're replicating the production contract minus the
    container-level user-store lookup.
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
    monkeypatch: pytest.MonkeyPatch,
    secret: str,
    *,
    patch_link: bool = True,
    patch_delete: bool = True,
) -> TestClient:
    """Mount the link/start + linked-providers routers on a fresh app.

    Both routers are installed so a single test client can exercise the
    cross-endpoint assertion in #6 (DELETE rejects ``?jwt=``) without
    spinning up two clients. The ``patch_link`` / ``patch_delete`` flags
    let a future test that wants to drive the production ``get_user_auth``
    chain on one side opt out — currently both are always patched.
    """
    fake = _decoding_fake_get_user_auth(secret)
    if patch_link:
        monkeypatch.setattr(gitlab_oauth, 'get_user_auth', fake)
    if patch_delete:
        monkeypatch.setattr(linked_providers, 'get_user_auth', fake)
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    app.include_router(linked_providers.linked_providers_router)
    # `raise_server_exceptions=False` is NOT set: we WANT a real 500 to
    # bubble up as a test failure rather than a silent 200.
    return TestClient(app)


# ─── 1. No JWT → 401 ──────────────────────────────────────────────────────


def test_link_start_no_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
) -> None:
    """No ``Authorization`` header AND no ``?jwt=`` query → 401."""
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/auth/gitlab/link/start', follow_redirects=False)

    assert resp.status_code == 401
    # No state cookie should have been set — minting only happens after
    # the auth check passes (PRD §2.4 ordering).
    assert gitlab_oauth.STATE_COOKIE_NAME not in resp.cookies


# ─── 2. Invalid JWT → 401 ─────────────────────────────────────────────────


def test_link_start_invalid_bearer_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
) -> None:
    """A non-decodable Bearer token → 401 with no state cookie."""
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': 'Bearer not-a-real-jwt'},
        follow_redirects=False,
    )

    assert resp.status_code == 401
    assert gitlab_oauth.STATE_COOKIE_NAME not in resp.cookies


def test_link_start_invalid_query_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
) -> None:
    """A garbage ``?jwt=`` value also fails the fallback path → 401.

    The fallback synthesises a request with the query value as a Bearer
    header and re-runs the auth chain. A garbage value is rejected by
    PyJWT exactly as a garbage real-Bearer would be — guarantees the
    ``?jwt=`` path is not a back-door past auth validation.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        params={'jwt': 'absolutely-not-a-jwt'},
        follow_redirects=False,
    )

    assert resp.status_code == 401
    assert gitlab_oauth.STATE_COOKIE_NAME not in resp.cookies


def test_link_start_wrong_secret_signed_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
) -> None:
    """A well-formed JWT signed with the WRONG secret → 401.

    Defence-in-depth: catches the case where an attacker has a JWT from
    a different OpenHands deployment (or a stolen-key incident from before
    rotation). The fake decoder enforces signature validation, so this
    really tests the auth chain, not the JWT shape.
    """
    bad_token = pyjwt.encode(
        {'sub': USER_ID_A, 'exp': 9_999_999_999},
        'a-completely-different-secret-than-the-deploy-uses',
        algorithm='HS256',
    )
    if isinstance(bad_token, bytes):
        bad_token = bad_token.decode('ascii')
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {bad_token}'},
        follow_redirects=False,
    )

    assert resp.status_code == 401
    assert gitlab_oauth.STATE_COOKIE_NAME not in resp.cookies


# ─── 3. Valid JWT via Authorization: Bearer → 302 ────────────────────────


def test_link_start_valid_bearer_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Valid Bearer JWT → 302 to GitLab's ``/oauth/authorize`` URL.

    Asserts the structural shape only: 302 + Location starts with the
    configured ``authorize_url()`` and carries a ``state`` query param.
    Detailed query-string + cookie-flag assertions are T-GL-S15's job;
    here we only need to know the auth check passed (status code +
    Location host).
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
        follow_redirects=False,
    )

    assert resp.status_code == 302
    location = resp.headers['location']
    assert location.startswith(gitlab_oauth.cfg.authorize_url())
    qs = parse_qs(urlparse(location).query)
    assert 'state' in qs
    assert qs.get('response_type') == ['code']


# ─── 4. Valid JWT via ?jwt= query → 302 ───────────────────────────────────


def test_link_start_valid_query_jwt_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Valid ``?jwt=`` → 302 to GitLab (fallback path used by Flutter)."""
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        params={'jwt': jwt_user_a},
        follow_redirects=False,
    )

    assert resp.status_code == 302
    location = resp.headers['location']
    assert location.startswith(gitlab_oauth.cfg.authorize_url())
    qs = parse_qs(urlparse(location).query)
    assert 'state' in qs


def test_link_start_query_jwt_binds_state_cookie_to_caller(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The state cookie minted via ``?jwt=`` verifies to the caller's id.

    Proves the ``?jwt=`` path doesn't drop the user_id on the floor — the
    HMAC bound user_id is the one the callback will write tokens for.
    Without this assertion the test in #4 would only confirm the auth
    check passed, not that the caller's identity propagated correctly
    into the cookie.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        params={'jwt': jwt_user_a},
        follow_redirects=False,
    )

    state = resp.cookies.get(gitlab_oauth.STATE_COOKIE_NAME)
    assert state, 'state cookie missing on successful link/start'
    assert verify_state(state) == USER_ID_A


# ─── 5. BOTH header and query — header wins ──────────────────────────────


def test_link_start_header_wins_when_both_jwts_present(
    monkeypatch: pytest.MonkeyPatch,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """Header JWT decides the user_id; ``?jwt=`` is ignored when both set.

    Header carries user A, query carries user B → the minted state cookie
    must verify to user A. This is the key assertion that ``?jwt=`` can
    NEVER override a header — a stale browser query param can't hijack a
    fresh authenticated session.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
        params={'jwt': jwt_user_b},
        follow_redirects=False,
    )

    assert resp.status_code == 302
    state = resp.cookies.get(gitlab_oauth.STATE_COOKIE_NAME)
    assert state, 'state cookie missing on successful link/start'
    bound_user = verify_state(state)
    assert bound_user == USER_ID_A
    assert bound_user != USER_ID_B


# ─── 6. linked-providers DELETE rejects ?jwt= ─────────────────────────────


def test_linked_providers_delete_rejects_query_jwt(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``DELETE`` ignores ``?jwt=`` and returns 401 without the header.

    The PRD §5 rule 11 scope: the query-JWT fallback is permitted ONLY on
    ``link/start``. The linked-providers DELETE — like every other API
    endpoint — must reject query-param JWTs. The ``_require_user_id``
    helper short-circuits to 401 on a missing ``Authorization`` header
    BEFORE the upstream auth chain runs, so even if upstream's
    ``get_user_auth`` happened to honour query JWTs in some deployment,
    THIS endpoint would still reject it.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        params={'jwt': jwt_user_a},
    )

    assert resp.status_code == 401


def test_linked_providers_delete_accepts_authorization_header(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Same DELETE, but with the header, returns 204 (success).

    Pairs with the previous test to PROVE the difference is the auth
    surface, not some unrelated 401 (e.g. the store rejecting the
    user_id). With ``temp_openhands_home`` seeding the user dir, the
    store accepts the user_id and the idempotent delete returns 204.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204


def test_linked_providers_delete_with_both_header_and_query_uses_header(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """Header wins on DELETE too — ``?jwt=`` is a no-op, never a fallback.

    A request supplying header=A and query=B succeeds (because the header
    is valid) and the user-id the DELETE acts on is A's, not B's. This
    asserts a stronger guarantee than #6 alone: the DELETE does not even
    *read* the query parameter for the purpose of identifying the user.
    """
    client = _build_client(monkeypatch, jwt_secret)

    # Pre-seed user A so we can prove the DELETE touched A's file (not B's).
    from openhands.server.auth import provider_token_store

    provider_token_store.set_provider_token(
        USER_ID_A,
        'gitlab',
        {
            'token': 'glab-precondition',
            'user_id': '777',
            'host': 'gitlab.com',
            'username': 'preconditioned',
            'linked_at': '2026-05-25T00:00:00Z',
        },
    )
    provider_token_store.set_provider_token(
        USER_ID_B,
        'gitlab',
        {
            'token': 'glab-untouched',
            'user_id': '888',
            'host': 'gitlab.com',
            'username': 'untouched',
            'linked_at': '2026-05-25T00:00:00Z',
        },
    )

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
        params={'jwt': jwt_user_b},
    )

    assert resp.status_code == 204
    # User A's gitlab key is gone; user B's survives untouched.
    assert provider_token_store.read(USER_ID_A) == {}
    assert provider_token_store.read(USER_ID_B) == {
        'gitlab': {
            'token': 'glab-untouched',
            'user_id': '888',
            'host': 'gitlab.com',
            'username': 'untouched',
            'linked_at': '2026-05-25T00:00:00Z',
        }
    }
