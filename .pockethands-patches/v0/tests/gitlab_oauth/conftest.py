"""Pytest conftest — shared fixtures for the GitLab OAuth test suite.

T-GL-S9 / PRD §3. Establishes four things:

* ``sys.path`` + namespace-package wiring so the v0 overlay imports as
  ``openhands.server.auth.*`` (mirrors ``tests/push/conftest.py``).
* ``temp_openhands_home`` — a tmp ``$HOME`` pre-seeded with two
  ``~/.openhands/users/<user_id>/`` directories (``github:111`` and
  ``github:222``), used by the per-user-file isolation tests
  (T-GL-S11 / T-GL-S20). Path layout matches PRD §0.2 (NOT the legacy
  ``~/.openhands-state/users/...`` shape).
* ``jwt_secret`` + ``jwt_user_a`` / ``jwt_user_b`` — HS256-signed tokens
  bound to ``OPENHANDS_JWT_SECRET`` (the same secret the GitHub OAuth
  callback signs JWTs with AND the state cookie HMACs with — PRD §2.4,
  re-used by design so the deploy has one secret to rotate). Two
  distinct ``sub`` claims so cross-user isolation tests can prove
  per-user separation. Tests that monkeypatch ``get_user_auth``
  (the dominant pattern in the push suite) treat these strings as
  opaque; T-GL-S14 uses them as a real ``Authorization: Bearer ...``
  header AND as the ``?jwt=`` query fallback against ``link/start``.
* ``gitlab_oauth_env`` — sets the four ``GITLAB_OAUTH_*`` env vars so
  ``gitlab_oauth_config.is_configured()`` returns True. Cleaned up
  automatically via ``monkeypatch``.
* ``mock_gitlab_http`` — an ``httpx.MockTransport`` that returns canned
  ``/oauth/token`` and ``/api/v4/user`` responses. Tests inject the
  paired async client by monkeypatching ``gitlab_oauth._http_client``
  to ``lambda: mock_gitlab_http.client()``. Mutable response state on
  the wrapper drives the error-path tests in T-GL-S18.

The conftest deliberately does NOT autouse any fixture — every test
opts in explicitly so the fixture call graph remains visible in test
signatures (matches the push-suite convention).
"""
from __future__ import annotations

import sys
import time
import types
from pathlib import Path
from typing import Any

import pytest


# ─── sys.path + user_auth stub (mirrors tests/push/conftest.py) ──────────

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


def _install_user_auth_stub() -> None:
    """Stub ``openhands.app_server.user_auth.user_auth`` if upstream is absent.

    The real module ships in the OpenHands container; unit tests run in
    isolation without the upstream tree on PYTHONPATH. Tests still
    monkeypatch ``get_user_auth`` on the routes modules directly (see
    the push-suite tests) — the stub is here so the import in the
    routers' module body resolves at collection time.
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

#: Two distinct test user ids — both match the PRD §0.2 / §2.3 canonical
#: ``^[a-z]+:[0-9]+$`` shape so ``provider_token_store`` accepts them.
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: HS256 secret used by both the state cookie (PRD §2.4) and the test
#: JWTs. The value is fixed across the suite — tests that need a
#: "wrong secret" rotate this via ``monkeypatch.setenv`` directly.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Fixtures ────────────────────────────────────────────────────────────


@pytest.fixture
def temp_openhands_home(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Path:
    """Set ``$HOME`` to a tmp dir pre-seeded with two user state dirs.

    Creates ``$HOME/.openhands/users/github:111/`` and
    ``$HOME/.openhands/users/github:222/`` so provider-token tests start
    from a known-isolated state. Also installs ``OPENHANDS_JWT_SECRET``
    so the state-cookie module (which the routers import unconditionally)
    can mint+verify within the test process — the secret is the same
    constant the JWT fixtures use.

    Returns the tmp ``$HOME`` Path so tests can introspect the layout
    (e.g. assert that ``provider_tokens.json`` lands in the right
    subdirectory and not, say, in user B's directory).
    """
    home = tmp_path / 'home'
    (home / '.openhands' / 'users' / USER_ID_A).mkdir(parents=True)
    (home / '.openhands' / 'users' / USER_ID_B).mkdir(parents=True)
    monkeypatch.setenv('HOME', str(home))
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET)
    return home


@pytest.fixture
def jwt_secret(monkeypatch: pytest.MonkeyPatch) -> str:
    """Install ``OPENHANDS_JWT_SECRET`` for the test and return its value.

    Composes safely with :func:`temp_openhands_home` (both set the same
    env var to the same value; pytest applies monkeypatches in fixture
    request order and reverts in reverse).
    """
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET)
    return TEST_JWT_SECRET


def _mint_jwt(sub: str, secret: str, ttl_seconds: int = 3600) -> str:
    """Produce an HS256-signed JWT with ``sub`` and a 1-hour expiry.

    Uses PyJWT — the same library upstream's user-auth chain uses.
    Tests that don't have PyJWT available skip cleanly via the
    ``pytest.importorskip`` indirection. Returns a ``str`` regardless of
    PyJWT version (1.x returned ``bytes``).
    """
    jwt = pytest.importorskip('jwt')
    payload = {
        'sub': sub,
        'iat': int(time.time()),
        'exp': int(time.time()) + ttl_seconds,
    }
    encoded = jwt.encode(payload, secret, algorithm='HS256')
    if isinstance(encoded, bytes):
        encoded = encoded.decode('ascii')
    return encoded


@pytest.fixture
def jwt_user_a(jwt_secret: str) -> str:
    """Signed JWT with ``sub=github:111`` (the canonical "user A")."""
    return _mint_jwt(USER_ID_A, jwt_secret)


@pytest.fixture
def jwt_user_b(jwt_secret: str) -> str:
    """Signed JWT with ``sub=github:222`` (the canonical "user B")."""
    return _mint_jwt(USER_ID_B, jwt_secret)


@pytest.fixture
def gitlab_oauth_env(monkeypatch: pytest.MonkeyPatch) -> dict[str, str]:
    """Populate the four ``GITLAB_OAUTH_*`` env vars with test placeholders.

    Values are obvious non-secret strings so a grep across the codebase
    for the real credentials never matches against this file. Tests
    that need the unconfigured 503 path do NOT request this fixture —
    they rely on ``monkeypatch.delenv`` (or its default-absent state)
    instead.
    """
    env = {
        'GITLAB_OAUTH_CLIENT_ID': 'test-client-id',
        'GITLAB_OAUTH_CLIENT_SECRET': 'test-client-secret',
        'GITLAB_OAUTH_REDIRECT_URI':
            'https://oh.test.invalid/auth/gitlab/link/callback',
        'POCKETHANDS_GITLAB_BASE_URL': 'https://gitlab.com',
    }
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    return dict(env)


# ─── GitLab HTTP mock ────────────────────────────────────────────────────

#: Default canned ``/oauth/token`` body — happy-path token-exchange
#: payload. Mutable on the wrapper so error-path tests can override.
DEFAULT_TOKEN_RESPONSE: dict[str, Any] = {
    'access_token': 'glab-access-token-fixture',
    'refresh_token': 'glab-refresh-token-fixture',
    'token_type': 'Bearer',
    'expires_in': 7200,
    'scope': 'read_user read_api read_repository write_repository',
    'created_at': 1700000000,
}

#: Default canned ``/api/v4/user`` body — what GitLab returns after a
#: successful link. Numeric ``id`` + string ``username`` (matches the
#: callback's persistence path in ``gitlab_oauth.link_callback``).
DEFAULT_USERINFO_RESPONSE: dict[str, Any] = {
    'id': 9001,
    'username': 'octocat-gl',
    'name': 'Octocat (GitLab)',
    'email': 'octocat@example.invalid',
    'state': 'active',
}


class MockGitLabHTTP:
    """Wraps an ``httpx.MockTransport`` with mutable response state.

    Two endpoints are mocked:

    * ``*/oauth/token`` — token-exchange POST.
    * ``*/api/v4/user`` — userinfo GET.

    Any other path returns 404 so a misrouted call fails loud. Each
    request is appended to ``requests`` for later assertion (e.g. that
    the ``Authorization: Bearer ...`` header is set on the userinfo
    call, T-GL-S6 logging policy).

    Error-path drivers:

    * ``token_response_status`` / ``token_response_body`` — drive
      T-GL-S18 ``token_exchange`` and ``token_exchange`` non-JSON paths.
    * ``userinfo_response_status`` / ``userinfo_response_body`` — drive
      ``userinfo`` 401 paths.
    * ``simulate_token_timeout`` / ``simulate_userinfo_timeout`` — drive
      the ``network`` reason path (raises ``httpx.TimeoutException``).
    """

    def __init__(self) -> None:
        import httpx

        self.requests: list[Any] = []
        self.token_response_status = 200
        self.token_response_body: Any = dict(DEFAULT_TOKEN_RESPONSE)
        self.userinfo_response_status = 200
        self.userinfo_response_body: Any = dict(DEFAULT_USERINFO_RESPONSE)
        self.simulate_token_timeout = False
        self.simulate_userinfo_timeout = False
        self.transport = httpx.MockTransport(self._handler)

    def _handler(self, request):
        import httpx

        self.requests.append(request)
        path = request.url.path
        if path.endswith('/oauth/token'):
            if self.simulate_token_timeout:
                raise httpx.TimeoutException(
                    'simulated token-exchange timeout', request=request
                )
            return self._response(
                self.token_response_status, self.token_response_body
            )
        if path.endswith('/api/v4/user'):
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

        ``body`` may be a dict (serialised as JSON) or a raw string —
        the latter lets a test drive the "non-JSON token response"
        branch of the callback by setting
        ``token_response_body='<html>not json</html>'``.
        """
        import httpx

        if isinstance(body, str):
            return httpx.Response(status_code, content=body)
        return httpx.Response(status_code, json=body)

    def client(self):
        """Return a fresh ``httpx.AsyncClient`` bound to the mock transport.

        Tests use this as the replacement value for
        ``gitlab_oauth._http_client``::

            monkeypatch.setattr(
                gitlab_oauth,
                '_http_client',
                lambda: mock_gitlab_http.client(),
            )

        The router calls ``_http_client()`` inside ``async with`` blocks,
        so a new client per call is required (a single client would be
        closed after the first ``__aexit__``).
        """
        import httpx

        return httpx.AsyncClient(transport=self.transport)


@pytest.fixture
def mock_gitlab_http() -> MockGitLabHTTP:
    """Per-test ``MockGitLabHTTP`` instance (fresh request log + state).

    Skips the test cleanly if ``httpx`` isn't importable in the
    environment (production runs always have it).
    """
    pytest.importorskip('httpx')
    return MockGitLabHTTP()
