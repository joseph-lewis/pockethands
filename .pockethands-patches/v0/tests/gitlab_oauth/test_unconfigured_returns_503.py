"""Unconfigured-degrade tests for the GitLab OAuth surface (T-GL-S21).

PRD §1.5 — "the server boots clean when GITLAB_OAUTH_* env vars are
unset" — pins the contract for what the four endpoints must do while
linking is disabled. The four-way matrix the tracker enumerates:

* ``GET  /auth/gitlab/link/start``    → ``503 {"error":"gitlab_oauth_not_configured"}``
* ``GET  /auth/gitlab/link/callback`` → ``503 {"error":"gitlab_oauth_not_configured"}``
* ``GET  /api/v1/auth/linked-providers``        → ``200`` with only the
  ``github`` row. **Not** 503 — the listing surface must keep working
  even when linking is disabled, otherwise the Flutter Linked-Providers
  screen 503s on a fresh deploy that hasn't yet been configured.
* ``DELETE /api/v1/auth/linked-providers/gitlab`` → ``204`` regardless
  of env-var state. The tracker explicitly flags this as a judgement
  call (PRD §1.5 / tracker T-GL-S21: *"DELETE → 503 ... but it's a
  judgement call — Ralph implements either behaviour and documents it"*).
  The implementation in ``linked_providers.py`` chose **permit unlink
  even when env is unset** so users who linked under a prior deployment
  are never trapped. This test pins that choice — flipping it back to
  503 would be a backward-incompatible API change and should fail this
  test loudly.

Test mechanics:

* All four ``GITLAB_OAUTH_*`` env vars are ``monkeypatch.delenv``'d at
  test entry to force ``cfg.is_configured() == False``. We deliberately
  do NOT request the ``gitlab_oauth_env`` fixture — that fixture would
  populate the env vars and defeat the test.
* The two link-flow endpoints (``link/start`` / ``link/callback``) are
  expected to short-circuit on the ``is_configured()`` gate *before*
  any auth check runs — so no JWT plumbing is needed for them.
* The linked-providers endpoints still require a valid Bearer JWT
  (PRD §5 rule 11 — JWT-auth is orthogonal to OAuth-env presence), so
  the GET / DELETE tests reuse the same header-decoding fake
  ``get_user_auth`` pattern as ``test_linked_providers_get.py`` /
  ``test_linked_providers_delete.py``.
* Both routers are mounted on a single ``FastAPI`` app so a single
  ``TestClient`` instance can exercise the cross-router matrix without
  spinning up two clients. Mirrors the convention in
  ``test_link_start_requires_jwt.py``.

Per the project's "tests are the spec" rule (PRD §3 + AGENTS.md rule 4):
this test is the canonical contract. If a future refactor decides DELETE
should 503 under unconfigured env, this test must be edited DELIBERATELY
in the same commit that makes that decision — flipping the assertion
without explanation would be a silent API break.
"""
from __future__ import annotations

from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import (  # noqa: E402
    gitlab_oauth,
    gitlab_oauth_config,
    linked_providers,
    provider_token_store,
)


#: Canonical user id matching ``temp_openhands_home`` (the conftest
#: fixture pre-seeds ``~/.openhands/users/github:111/``). Redeclared
#: locally because ``tests/gitlab_oauth/`` is not a Python package
#: (sibling-files convention).
USER_ID_A = 'github:111'


# ─── Fakes / helpers ─────────────────────────────────────────────────────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth`` (only ``get_user_id`` is used)."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Header-only Bearer-decoder fake — identical to sibling test files.

    Kept duplicated rather than imported because ``tests/gitlab_oauth/``
    is not a package. The fake ONLY reads the ``Authorization`` header
    (not ``?jwt=``) — matches the production ``_require_user_id``
    contract in ``linked_providers.py``.
    """

    async def _fake(request):  # noqa: ANN001 - upstream shape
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


@pytest.fixture
def unconfigured_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Clear every ``GITLAB_OAUTH_*`` env var so ``is_configured()`` is False.

    Includes ``POCKETHANDS_GITLAB_BASE_URL`` for completeness even though
    it doesn't gate ``is_configured()`` (PRD §1.5 — base_url defaults to
    gitlab.com). Deleting it here keeps the test environment hermetic
    against a developer who exported the var globally.
    """
    for key in (
        'GITLAB_OAUTH_CLIENT_ID',
        'GITLAB_OAUTH_CLIENT_SECRET',
        'GITLAB_OAUTH_REDIRECT_URI',
        'POCKETHANDS_GITLAB_BASE_URL',
    ):
        monkeypatch.delenv(key, raising=False)
    # Belt-and-braces: confirm the gate really is closed before any test
    # body runs. A regression that defaulted `is_configured` to True
    # would otherwise silently make all the 503 assertions pass via the
    # wrong code path.
    assert gitlab_oauth_config.is_configured() is False


def _build_client(
    monkeypatch: pytest.MonkeyPatch, secret: str
) -> TestClient:
    """Mount both routers on a fresh ``FastAPI`` app.

    Patches ``get_user_auth`` on the ``linked_providers`` module only —
    ``gitlab_oauth.link/start`` / ``link/callback`` 503 BEFORE the auth
    check runs, so there is no need to plumb a fake into that module
    for these tests. If a regression accidentally let auth run first,
    the un-patched upstream stub would 401 the request and the 503
    assertion would fail loudly — which is the right outcome (the
    is_configured() gate must come first).
    """
    monkeypatch.setattr(
        linked_providers,
        'get_user_auth',
        _decoding_fake_get_user_auth(secret),
    )
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    app.include_router(linked_providers.linked_providers_router)
    return TestClient(app)


# ─── 1. /auth/gitlab/link/start → 503 ────────────────────────────────────


def test_link_start_returns_503_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """No GITLAB_OAUTH_* env vars → ``link/start`` returns 503.

    The gate is evaluated BEFORE the JWT check, so this assertion holds
    even without an ``Authorization`` header. A regression that swapped
    the order (auth before is_configured) would surface here as a 401
    instead of a 503 and fail this test.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/auth/gitlab/link/start', follow_redirects=False)

    assert resp.status_code == 503


def test_link_start_503_body_is_canonical_error_marker(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """The 503 body is exactly ``{"error":"gitlab_oauth_not_configured"}``.

    PRD §1.5 fixes the JSON marker so the Flutter
    ``linked_providers_service.dart`` (T-GL-F2) can dispatch on it to
    surface the friendly "GitLab linking is not enabled on this server"
    banner (T-GL-F5). A drift in the marker string would silently break
    the UX without any backend-test failure — pin it here.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/auth/gitlab/link/start', follow_redirects=False)

    assert resp.json() == {'error': 'gitlab_oauth_not_configured'}


def test_link_start_503_does_not_set_state_cookie(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """503 short-circuit MUST NOT mint a state cookie.

    Minting before the gate would burn HMAC + JWT secret on a request
    we already know we're refusing — defence-in-depth against an
    accidental side-channel that leaks the secret presence (or signals
    "I would have signed this if I were configured" to a probing
    attacker).
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/auth/gitlab/link/start', follow_redirects=False)

    assert gitlab_oauth.STATE_COOKIE_NAME not in resp.cookies


def test_link_start_503_ignores_jwt_header(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Even a valid JWT does not flip 503 → 302 when env is unset.

    The gate is unconditional on configuration state. A regression that
    let an authenticated user past the gate would expose either the
    real ``cfg.authorize_url()`` (a noisy `None` concatenation) or worse
    — leak that the credentials are present but withheld.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
        follow_redirects=False,
    )

    assert resp.status_code == 503


# ─── 2. /auth/gitlab/link/callback → 503 ─────────────────────────────────


def test_link_callback_returns_503_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """No GITLAB_OAUTH_* env vars → ``link/callback`` returns 503.

    Important: this is 503 (config gate), NOT 302 with
    ``link=failed&reason=...`` (the normal token-exchange failure
    surface). The Flutter ``LinkResult`` parser treats 503 as
    ``unsupported`` rather than ``failed`` — different UX, different
    operator triage. Conflating them would make the failure mode
    indistinguishable from a real OAuth dance failure.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/callback',
        params={'code': 'irrelevant', 'state': 'irrelevant'},
        follow_redirects=False,
    )

    assert resp.status_code == 503


def test_link_callback_503_body_is_canonical_error_marker(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """Same canonical JSON marker as ``link/start``.

    The Flutter dispatch logic uses the marker, not the path, to
    classify "linking not enabled" — pinning both routes to the same
    body ensures the controller has one branch to handle.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/auth/gitlab/link/callback',
        params={'code': 'irrelevant', 'state': 'irrelevant'},
        follow_redirects=False,
    )

    assert resp.json() == {'error': 'gitlab_oauth_not_configured'}


def test_link_callback_503_ignores_state_cookie(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """A pre-existing state cookie does NOT bypass the 503 gate.

    Belt-and-braces against a regression where the callback evaluated
    the state cookie BEFORE the config gate — a stale cookie from a
    pre-rotation deploy could otherwise let an attacker probe the
    callback after the operator deliberately wiped GITLAB_OAUTH_*.
    """
    client = _build_client(monkeypatch, jwt_secret)
    # Set an arbitrary cookie to simulate a stale link/start from a
    # previous deploy. The value doesn't matter — the 503 must fire
    # before the state-verification path runs.
    client.cookies.set(
        gitlab_oauth.STATE_COOKIE_NAME, 'stale-state-from-prior-deploy'
    )

    resp = client.get(
        '/auth/gitlab/link/callback',
        params={'code': 'irrelevant', 'state': 'stale-state-from-prior-deploy'},
        follow_redirects=False,
    )

    assert resp.status_code == 503


# ─── 3. GET /api/v1/auth/linked-providers → 200 (listing always works) ───


def test_linked_providers_get_returns_200_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """GET still 200 with NO ``GITLAB_OAUTH_*`` env vars.

    PRD §1.5 / T-GL-S21: listing must always work — the Flutter
    Linked-Providers screen renders the GitHub row regardless of
    whether GitLab linking is enabled. A regression that gated GET on
    ``is_configured()`` would break the screen on every fresh deploy
    before the operator finishes the env-var setup.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200


def test_linked_providers_get_surfaces_only_github_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """GET response has exactly one row, ``kind=github``.

    The GitHub row is derived from the JWT, NOT from the GitLab OAuth
    env vars — so it must surface regardless of configuration. The
    GitLab row is omitted because no gitlab block exists on disk (the
    seeded ``temp_openhands_home`` user dir starts empty).
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    providers = resp.json()['providers']
    assert len(providers) == 1
    assert providers[0]['kind'] == 'github'


def test_linked_providers_get_includes_gitlab_row_when_token_persisted(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """A pre-existing gitlab block surfaces on GET even with env unset.

    Captures the migration scenario: a user who linked GitLab under a
    PRIOR deployment (when env vars were configured) must still see
    that link in the UI after env vars are wiped — otherwise the unlink
    button would have nothing to act on and the user would be trapped.
    """
    provider_token_store.set_provider_token(
        USER_ID_A,
        'gitlab',
        {
            'token': 'glab-prior-deploy-token',
            'user_id': '4242',
            'username': 'octocat-gl',
            'host': 'gitlab.com',
            'linked_at': '2026-04-01T00:00:00Z',
        },
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    kinds = [p['kind'] for p in providers]
    assert kinds == ['github', 'gitlab']
    gitlab_row = providers[1]
    assert gitlab_row['username'] == 'octocat-gl'
    # The 503 marker MUST NOT leak into the body either — listing is a
    # totally separate code path from the link-flow gate.
    assert 'gitlab_oauth_not_configured' not in resp.text


def test_linked_providers_get_unauthenticated_still_401_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """No JWT → 401, NOT 503. Auth check runs regardless of env state.

    The two failure modes are orthogonal: missing-JWT (always 401)
    versus missing-env (only matters for link/start + link/callback).
    A regression that 503'd here would mask auth bugs behind the env
    gate.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/api/v1/auth/linked-providers')

    assert resp.status_code == 401


# ─── 4. DELETE /api/v1/auth/linked-providers/gitlab → 204 (judgement call) ─


def test_linked_providers_delete_returns_204_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """DELETE permitted even when ``GITLAB_OAUTH_*`` unset → 204.

    Tracker T-GL-S21 flags this as a judgement call. The implementation
    in ``linked_providers.unlink_gitlab`` chose **permit unlink even
    when env is unset** (documented in the module docstring + the
    handler comment around line 245). Rationale: users who linked
    under a prior deployment must always be able to unlink, otherwise
    a deploy that rotated env vars to "" would trap their tokens
    permanently.

    Flipping this to 503 in the future is a BREAKING API CHANGE — any
    such change MUST edit this test deliberately in the same commit.
    """
    # Seed a gitlab token so the DELETE has something concrete to
    # remove (mirrors the prior-deploy migration scenario above).
    provider_token_store.set_provider_token(
        USER_ID_A,
        'gitlab',
        {
            'token': 'glab-prior-deploy-token',
            'user_id': '4242',
            'username': 'octocat-gl',
            'host': 'gitlab.com',
            'linked_at': '2026-04-01T00:00:00Z',
        },
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.delete(
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204


def test_linked_providers_delete_actually_removes_gitlab_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """DELETE under unconfigured env mutates the file — not just a 204 stub.

    Confirms the implementation actually removes the gitlab key (not
    just returns 204 as a no-op). Without this, a buggy short-circuit
    could "succeed" (HTTP 204) while leaving the token on disk — the
    worst possible failure mode because the UI would render "Not
    linked" while the agent could still use the orphaned token.
    """
    provider_token_store.set_provider_token(
        USER_ID_A,
        'gitlab',
        {
            'token': 'glab-prior-deploy-token',
            'user_id': '4242',
            'username': 'octocat-gl',
            'host': 'gitlab.com',
            'linked_at': '2026-04-01T00:00:00Z',
        },
    )
    # Sanity-check the seed landed.
    assert 'gitlab' in provider_token_store.read(USER_ID_A)
    client = _build_client(monkeypatch, jwt_secret)

    client.delete(
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    # Post-DELETE the gitlab key is gone.
    assert 'gitlab' not in provider_token_store.read(USER_ID_A)


def test_linked_providers_delete_idempotent_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """A second DELETE with nothing to remove still returns 204.

    PRD §1.2 fixes the idempotency contract. The env-unset path must
    not regress that — a first DELETE succeeds (204), a second DELETE
    against the now-empty file also succeeds (204).
    """
    client = _build_client(monkeypatch, jwt_secret)

    first = client.delete(
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    second = client.delete(
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert first.status_code == 204
    assert second.status_code == 204


def test_linked_providers_delete_unauthenticated_still_401_when_unconfigured(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
) -> None:
    """DELETE without JWT → 401, NOT 503 (auth gate runs regardless).

    Mirrors the GET unauthenticated assertion above — the env-config
    gate and the JWT-auth gate are independent. A 503 here would mean
    the unconfigured short-circuit leaked past the JWT check.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.delete('/api/v1/auth/linked-providers/gitlab')

    assert resp.status_code == 401


# ─── 5. Cross-endpoint matrix sanity check ───────────────────────────────


def test_unconfigured_matrix_503_vs_200_vs_204(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    unconfigured_env: None,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """One test, four endpoints — pins the full T-GL-S21 matrix together.

    The other tests in this file each pin one cell of the matrix in
    detail. This test runs all four endpoints sequentially against a
    single client + env state and asserts the per-cell status codes
    in one place — so a future eye-balling of the contract can see
    the matrix at a glance, and a regression in the cross-routing
    (e.g. accidentally swapping ``link/callback`` and ``linked-
    providers`` paths) shows up as multiple failures in one test.
    """
    client = _build_client(monkeypatch, jwt_secret)

    start_resp = client.get(
        '/auth/gitlab/link/start',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
        follow_redirects=False,
    )
    callback_resp = client.get(
        '/auth/gitlab/link/callback',
        params={'code': 'x', 'state': 'y'},
        follow_redirects=False,
    )
    get_resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    delete_resp = client.delete(
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert start_resp.status_code == 503
    assert callback_resp.status_code == 503
    assert get_resp.status_code == 200
    assert delete_resp.status_code == 204
