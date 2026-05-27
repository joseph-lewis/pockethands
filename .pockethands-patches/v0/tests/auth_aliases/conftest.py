"""Pytest conftest — shared fixtures for the identity-alias / login-with-either suite.

T-LE-S1 / PRD §3 (``.ralph/prd.md`` — *Login With Either (GitHub OR GitLab, with
Identity Aliasing)*). This conftest pattern-mirrors ``tests/gitlab_oauth/conftest.py``
and establishes the test-time scaffolding the Phase 1–5 backend ACs (AC-1 … AC-15)
build on:

* ``sys.path`` + namespace-package wiring so the v0 overlay imports as
  ``openhands.server.auth.*`` (mirrors ``tests/gitlab_oauth/conftest.py`` /
  ``tests/push/conftest.py``).
* ``fake_users_root`` — **the T-LE-S1 deliverable.** A tmp ``$HOME`` whose
  ``~/.openhands/users/`` tree is pre-seeded with one GitHub-primary canonical dir
  and one GitLab-primary canonical dir, matching the recon-confirmed on-disk shape
  (``docs/test-reports/2026-05-28-login-with-either-recon.md`` §"WSL user-dir shape").
  Returns the ``users/`` root ``Path`` so tests can assert that a JWT minted under a
  canonical ``sub`` lands in the right per-user directory — and **never** in another
  user's directory (the AC-11 / T-LE-S20 isolation gate). ``OPENHANDS_USERS_DIR`` and
  ``HOME`` are both set so ``provider_token_store._users_root()`` and the global
  ``~/.openhands/identity_aliases.json`` resolve to the same tmp tree.
* ``fake_openhands_home`` — the parent of ``fake_users_root``; tests that only need
  the global ``identity_aliases.json`` location (outside any per-user dir, PRD §2.4)
  request this instead.
* ``identity_aliases_path`` — the path to the (not-yet-created) global alias file
  ``$HOME/.openhands/identity_aliases.json``. Tests seed it or assert against it.
* ``jwt_secret`` + ``jwt_github_canonical`` / ``jwt_gitlab_canonical`` — HS256-signed
  tokens bound to ``OPENHANDS_JWT_SECRET`` (the single secret the OAuth callbacks sign
  JWTs with AND the state cookie HMACs with — PRD §2.4). One ``github:``-prefixed
  canonical and one ``gitlab:``-prefixed canonical so "login with either" alias-side
  tests have both shapes available (recon flagged ``get_instance`` currently rejects
  non-``github:`` subs — T-LE-S20 widens it; these fixtures give the test data).
* ``mock_gitlab_http`` / ``mock_github_http`` — ``httpx.MockTransport`` wrappers with
  canned ``/oauth/token`` + userinfo responses for both providers, so the alias-aware
  login-callback tests (T-LE-S9 … S14) can drive the full code→token→numeric-id path
  without a live OAuth server. Mutable response state drives the error-path ACs.

The conftest deliberately does NOT autouse any fixture — every test opts in
explicitly so the fixture call graph stays visible in test signatures (matches the
gitlab_oauth / push-suite convention).
"""
from __future__ import annotations

import sys
import time
import types
from pathlib import Path
from typing import Any

import pytest


# ─── sys.path + user_auth stub (mirrors tests/gitlab_oauth/conftest.py) ───

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


def _install_user_auth_stub() -> None:
    """Stub ``openhands.app_server.user_auth.user_auth`` if upstream is absent.

    The real module ships in the OpenHands container; unit tests run in
    isolation without the upstream tree on PYTHONPATH. Tests still
    monkeypatch ``get_user_auth`` on the routes modules directly — the
    stub is here so the import in the routers' module body resolves at
    collection time.
    """
    mod_path = 'openhands.app_server.user_auth.user_auth'
    if mod_path in sys.modules:
        return
    try:
        __import__(mod_path)
        return
    except ImportError:
        pass

    for parent in (
        'openhands.app_server',
        'openhands.app_server.user_auth',
    ):
        if parent not in sys.modules:
            sys.modules[parent] = types.ModuleType(parent)

    stub = types.ModuleType(mod_path)

    class UserAuth:  # type: ignore[no-redef]
        async def get_user_id(self) -> str | None:  # pragma: no cover - stub
            return None

    async def get_user_auth(request):  # pragma: no cover - replaced by tests
        return UserAuth()

    stub.UserAuth = UserAuth  # type: ignore[attr-defined]
    stub.get_user_auth = get_user_auth  # type: ignore[attr-defined]
    sys.modules[mod_path] = stub


_install_user_auth_stub()


# ─── Shared constants ────────────────────────────────────────────────────

#: A GitHub-primary canonical user id (PRD §1.1 ``<provider>:<numeric-id>``).
GITHUB_CANONICAL = 'github:42229769'
#: A GitLab-primary canonical user id — exercises the recon-flagged non-``github:``
#: ``sub`` path (T-LE-S20 widens ``get_instance`` validation to accept it).
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret used by both the state cookie (PRD §2.4) and the test JWTs.
#: Fixed across the suite — tests needing a "wrong secret" rotate via
#: ``monkeypatch.setenv`` directly. Obvious non-secret string so a credentials
#: grep never matches this file.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Filesystem fixtures ──────────────────────────────────────────────────


@pytest.fixture
def fake_openhands_home(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Path:
    """Set ``$HOME`` to a fresh tmp dir containing an empty ``.openhands/``.

    Installs ``OPENHANDS_JWT_SECRET`` so the state-cookie / JWT modules (imported
    unconditionally by the routers) can mint+verify within the test process — the
    same constant the JWT fixtures use. Returns the tmp ``$HOME`` so tests can
    locate the global ``identity_aliases.json`` (PRD §2.4 — it lives at
    ``$HOME/.openhands/identity_aliases.json``, *outside* any per-user dir).
    """
    home = tmp_path / 'home'
    (home / '.openhands').mkdir(parents=True)
    monkeypatch.setenv('HOME', str(home))
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET)
    return home


@pytest.fixture
def fake_users_root(fake_openhands_home: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """T-LE-S1 deliverable — a tmp ``~/.openhands/users/`` tree.

    Pre-seeds two canonical per-user directories matching the recon-confirmed
    on-disk shape (``docs/test-reports/2026-05-28-login-with-either-recon.md``):

    * ``users/github:42229769/`` — a GitHub-primary canonical user.
    * ``users/gitlab:7891011/``  — a GitLab-primary canonical user.

    Both get the minimal sub-tree the merge/migration ACs touch (``chats/``,
    ``settings.json``, ``llm_profiles/``, ``rules/``) so collision/preservation
    tests start from a known-isolated state. ``OPENHANDS_USERS_DIR`` is pointed at
    this tree so ``provider_token_store._users_root()`` resolves here, while the
    global alias file (home-relative) lands in the same ``$HOME``.

    Returns the ``users/`` root ``Path`` so tests can assert per-user separation:
    a JWT minted with canonical ``sub`` must read/write only ``<root>/<sub>/`` and
    never another user's dir (AC-11 / T-LE-S20 isolation gate).
    """
    users_root = fake_openhands_home / '.openhands' / 'users'
    for canonical in (GITHUB_CANONICAL, GITLAB_CANONICAL):
        user_dir = users_root / canonical
        (user_dir / 'chats').mkdir(parents=True)
        (user_dir / 'llm_profiles').mkdir()
        (user_dir / 'rules').mkdir()
        (user_dir / 'settings.json').write_text('{}\n', encoding='utf-8')
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(users_root))
    return users_root


@pytest.fixture
def identity_aliases_path(fake_openhands_home: Path) -> Path:
    """Path to the global ``identity_aliases.json`` (PRD §2.4).

    The file is NOT created — tests seed it (or leave it absent to exercise the
    empty-init path). It lives at ``$HOME/.openhands/identity_aliases.json``,
    deliberately *outside* any per-user directory.
    """
    return fake_openhands_home / '.openhands' / 'identity_aliases.json'


# ─── JWT fixtures ──────────────────────────────────────────────────────────


@pytest.fixture
def jwt_secret(monkeypatch: pytest.MonkeyPatch) -> str:
    """Install ``OPENHANDS_JWT_SECRET`` for the test and return its value.

    Composes safely with :func:`fake_openhands_home` / :func:`fake_users_root`
    (all set the same env var to the same value; pytest applies monkeypatches in
    fixture-request order and reverts in reverse).
    """
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET)
    return TEST_JWT_SECRET


def _mint_test_jwt(
    sub: str,
    secret: str,
    *,
    auth_provider: str | None = None,
    auth_provider_id: str | None = None,
    login: str = '',
    ttl_seconds: int = 3600,
) -> str:
    """Produce an HS256-signed JWT with the canonical-aware claim shape (PRD §2.2).

    ``sub`` carries the CANONICAL user id verbatim. ``auth_provider`` /
    ``auth_provider_id`` (the provider used THIS session — informational only,
    never authoritative, PRD §1.1) are included when supplied. Uses PyJWT — the
    same library upstream's user-auth chain uses. Returns ``str`` regardless of
    PyJWT version (1.x returned ``bytes``).
    """
    jwt = pytest.importorskip('jwt')
    now = int(time.time())
    payload: dict[str, Any] = {
        'sub': sub,
        'login': login,
        'iat': now,
        'exp': now + ttl_seconds,
    }
    if auth_provider is not None:
        payload['auth_provider'] = auth_provider
    if auth_provider_id is not None:
        payload['auth_provider_id'] = auth_provider_id
    encoded = jwt.encode(payload, secret, algorithm='HS256')
    if isinstance(encoded, bytes):
        encoded = encoded.decode('ascii')
    return encoded


@pytest.fixture
def jwt_github_canonical(jwt_secret: str) -> str:
    """Signed JWT for the GitHub-primary canonical (``sub=github:42229769``)."""
    return _mint_test_jwt(
        GITHUB_CANONICAL,
        jwt_secret,
        auth_provider='github',
        auth_provider_id=GITHUB_CANONICAL,
        login='octocat',
    )


@pytest.fixture
def jwt_gitlab_canonical(jwt_secret: str) -> str:
    """Signed JWT for the GitLab-primary canonical (``sub=gitlab:7891011``)."""
    return _mint_test_jwt(
        GITLAB_CANONICAL,
        jwt_secret,
        auth_provider='gitlab',
        auth_provider_id=GITLAB_CANONICAL,
        login='octocat-gl',
    )


# ─── Provider HTTP mocks ────────────────────────────────────────────────────

#: Default canned GitLab ``/oauth/token`` body (happy-path token exchange).
DEFAULT_GITLAB_TOKEN_RESPONSE: dict[str, Any] = {
    'access_token': 'glab-access-token-fixture',
    'refresh_token': 'glab-refresh-token-fixture',
    'token_type': 'Bearer',
    'expires_in': 7200,
    'scope': 'read_user',
    'created_at': 1700000000,
}

#: Default canned GitLab ``/api/v4/user`` body (numeric ``id`` + ``username``).
DEFAULT_GITLAB_USERINFO_RESPONSE: dict[str, Any] = {
    'id': 7891011,
    'username': 'octocat-gl',
    'name': 'Octocat (GitLab)',
    'email': 'octocat@example.invalid',
    'state': 'active',
}

#: Default canned GitHub ``/login/oauth/access_token`` body.
DEFAULT_GITHUB_TOKEN_RESPONSE: dict[str, Any] = {
    'access_token': 'gh-access-token-fixture',
    'token_type': 'bearer',
    'scope': 'read:user',
}

#: Default canned GitHub ``https://api.github.com/user`` body (numeric ``id`` +
#: ``login`` — the two fields ``github_oauth_user_auth.github_callback`` reads).
DEFAULT_GITHUB_USERINFO_RESPONSE: dict[str, Any] = {
    'id': 42229769,
    'login': 'octocat',
    'name': 'The Octocat',
    'email': 'octocat@example.invalid',
}


class _MockOAuthHTTP:
    """Base ``httpx.MockTransport`` wrapper with mutable per-test response state.

    Subclasses set ``_token_path_suffix`` / ``_userinfo_path_suffix`` to the two
    paths they mock; any other path returns 404 so a misrouted call fails loud.
    Each request is appended to ``requests`` for later assertion (e.g. that the
    ``Authorization: Bearer ...`` header is set on the userinfo call). Error-path
    drivers mirror the gitlab_oauth suite:

    * ``token_response_status`` / ``token_response_body`` — token-exchange paths.
    * ``userinfo_response_status`` / ``userinfo_response_body`` — userinfo paths.
    * ``simulate_token_timeout`` / ``simulate_userinfo_timeout`` — network path.
    """

    _token_path_suffix = ''
    _userinfo_path_suffix = ''

    def __init__(
        self,
        token_body: dict[str, Any],
        userinfo_body: dict[str, Any],
    ) -> None:
        import httpx

        self.requests: list[Any] = []
        self.token_response_status = 200
        self.token_response_body: Any = dict(token_body)
        self.userinfo_response_status = 200
        self.userinfo_response_body: Any = dict(userinfo_body)
        self.simulate_token_timeout = False
        self.simulate_userinfo_timeout = False
        self.transport = httpx.MockTransport(self._handler)

    def _handler(self, request):
        import httpx

        self.requests.append(request)
        path = request.url.path
        if path.endswith(self._token_path_suffix):
            if self.simulate_token_timeout:
                raise httpx.TimeoutException(
                    'simulated token-exchange timeout', request=request
                )
            return self._response(
                self.token_response_status, self.token_response_body
            )
        if path.endswith(self._userinfo_path_suffix):
            if self.simulate_userinfo_timeout:
                raise httpx.TimeoutException(
                    'simulated userinfo timeout', request=request
                )
            return self._response(
                self.userinfo_response_status, self.userinfo_response_body
            )
        return self._response(404, {'error': 'unmocked path'})

    @staticmethod
    def _response(status_code: int, body: Any):
        """Build the canned ``httpx.Response``.

        ``body`` may be a dict (serialised as JSON) or a raw string — the latter
        lets a test drive the "non-JSON token response" branch by setting
        ``token_response_body='<html>not json</html>'``.
        """
        import httpx

        if isinstance(body, str):
            return httpx.Response(status_code, content=body)
        return httpx.Response(status_code, json=body)

    def client(self):
        """Return a fresh ``httpx.AsyncClient`` bound to the mock transport.

        A new client per call is required because the routers call the
        ``_http_client()`` factory inside ``async with`` blocks (a single shared
        client would be closed after the first ``__aexit__``).
        """
        import httpx

        return httpx.AsyncClient(transport=self.transport)


class MockGitLabHTTP(_MockOAuthHTTP):
    """GitLab token (``*/oauth/token``) + userinfo (``*/api/v4/user``) mock."""

    _token_path_suffix = '/oauth/token'
    _userinfo_path_suffix = '/api/v4/user'

    def __init__(self) -> None:
        super().__init__(
            DEFAULT_GITLAB_TOKEN_RESPONSE, DEFAULT_GITLAB_USERINFO_RESPONSE
        )


class MockGitHubHTTP(_MockOAuthHTTP):
    """GitHub token (``*/login/oauth/access_token``) + userinfo (``*/user``) mock."""

    _token_path_suffix = '/login/oauth/access_token'
    _userinfo_path_suffix = '/user'

    def __init__(self) -> None:
        super().__init__(
            DEFAULT_GITHUB_TOKEN_RESPONSE, DEFAULT_GITHUB_USERINFO_RESPONSE
        )


@pytest.fixture
def mock_gitlab_http() -> MockGitLabHTTP:
    """Per-test ``MockGitLabHTTP`` instance (fresh request log + state)."""
    pytest.importorskip('httpx')
    return MockGitLabHTTP()


@pytest.fixture
def mock_github_http() -> MockGitHubHTTP:
    """Per-test ``MockGitHubHTTP`` instance (fresh request log + state)."""
    pytest.importorskip('httpx')
    return MockGitHubHTTP()
