"""Pytest conftest — shared fixtures for the OAuth-hardening suite.

T-OH-S2 / PRD POCKETHANDS_OAUTH_HARDENING §3. This is the test
scaffolding the downstream server tasks (T-OH-S3..S8) build on. It
establishes:

* ``sys.path`` + namespace-package wiring so the v0 overlay imports as
  ``openhands.server.auth.*`` (mirrors ``tests/gitlab_oauth/conftest.py``).
  Upstream OpenHands modules the GitHub OAuth module imports
  (``DefaultUserAuth``, ``AuthType``, ``UserAuth``) are stubbed when the
  real upstream tree is absent (unit runs outside the container) and
  left untouched when it's present (in-container CI). The stub install
  is additive + idempotent so it composes with the GitLab suite's
  conftest during a full ``pytest tests/`` collection.

The five fixtures named in the tracker line, mapped to the four fixes:

* ``monkeypatch_env`` — returns a callable that stamps the known-good
  OAuth env vars (and accepts per-test overrides). Used by every fix.
* ``state_store_dir`` — points the file-backed state store (Fix D) at a
  tmp dir via ``OPENHANDS_OAUTH_STATE_DIR``. Used by T-OH-S4.
* ``mock_github_token_endpoint`` / ``mock_github_user_endpoint`` — a
  shared ``httpx.MockTransport`` wrapper with canned success + failure
  responses for GitHub's ``/login/oauth/access_token`` and ``/user``
  endpoints. Used by Fix B (T-OH-S5) and Fix C (T-OH-S6) callback tests.
* ``frozen_time`` — pins ``time.time()`` so TTL tests (Fix A, T-OH-S3)
  are deterministic, with ``.advance()`` / ``.set()`` controls.

Convention (matches the GitLab suite): no fixture is ``autouse`` — every
test opts in explicitly so the fixture call graph stays visible in test
signatures. Optional runtime deps (``httpx``, ``jwt``) are imported
lazily inside fixtures via ``importorskip`` so this conftest collects
cleanly even in a minimal environment (the container always has them).

Import-time caveat for downstream tasks: ``github_oauth_user_auth.py``
reads several env vars into module-level constants AT IMPORT
(``CLIENT_ID``, ``JWT_SECRET``, ``ALLOWED_LOGINS``, ...). Setting those
via ``monkeypatch_env`` AFTER the module is imported will NOT change the
constants — set the env before first import, ``importlib.reload`` the
module, or monkeypatch the module attribute directly. The new Fix A TTL
plumbing (``oauth_config.state_ttl_seconds()``) is read lazily by
design, so ``monkeypatch_env`` alone drives the TTL tests.
"""
from __future__ import annotations

import sys
import time
import types
from pathlib import Path
from typing import Any, Callable

import pytest


# ─── sys.path + upstream stub (mirrors tests/gitlab_oauth/conftest.py) ─────

#: The v0 overlay root (…/.pockethands-patches/v0). Two parents up from
#: this file: tests/oauth_hardening/conftest.py → tests → v0.
_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


def _ensure_module(name: str) -> types.ModuleType:
    """Return ``sys.modules[name]``, creating an empty stub if absent."""
    mod = sys.modules.get(name)
    if mod is None:
        mod = types.ModuleType(name)
        sys.modules[name] = mod
    return mod


def _install_upstream_stubs() -> None:
    """Stub the upstream ``openhands.app_server.user_auth.*`` symbols.

    ``github_oauth_user_auth.py`` does, at module body::

        from openhands.app_server.user_auth.default_user_auth import (
            DefaultUserAuth,
        )
        from openhands.app_server.user_auth.user_auth import AuthType, UserAuth

    and defines ``GitHubOAuthUserAuth(DefaultUserAuth)``. The real
    modules ship inside the OpenHands container; unit tests run without
    that tree on ``PYTHONPATH``. We only stub when the real import
    fails, and the install is additive (it fills in any symbol the
    GitLab suite's conftest left out) so the two conftests compose
    regardless of collection order.
    """
    try:  # real upstream present (in-container CI) → never stub.
        import openhands.app_server.user_auth.default_user_auth  # noqa: F401
        import openhands.app_server.user_auth.user_auth  # noqa: F401
        return
    except Exception:  # noqa: BLE001 — any import failure → install stubs.
        pass

    for parent in (
        'openhands',
        'openhands.app_server',
        'openhands.app_server.user_auth',
    ):
        _ensure_module(parent)

    ua = _ensure_module('openhands.app_server.user_auth.user_auth')
    if not hasattr(ua, 'AuthType'):
        import enum

        class AuthType(enum.Enum):  # minimal stand-in for the upstream enum.
            BEARER = 'bearer'
            COOKIE = 'cookie'

        ua.AuthType = AuthType  # type: ignore[attr-defined]
    if not hasattr(ua, 'UserAuth'):
        class UserAuth:  # type: ignore[no-redef]
            async def get_user_id(self) -> str | None:  # pragma: no cover
                return None

        ua.UserAuth = UserAuth  # type: ignore[attr-defined]
    if not hasattr(ua, 'get_user_auth'):
        async def get_user_auth(request):  # pragma: no cover - tests replace.
            return ua.UserAuth()  # type: ignore[attr-defined]

        ua.get_user_auth = get_user_auth  # type: ignore[attr-defined]

    dua = _ensure_module(
        'openhands.app_server.user_auth.default_user_auth'
    )
    if not hasattr(dua, 'DefaultUserAuth'):
        from dataclasses import dataclass

        @dataclass
        class DefaultUserAuth:  # type: ignore[no-redef]
            """Stub base so ``@dataclass GitHubOAuthUserAuth`` resolves.

            The real class implements the bulk of the UserAuth contract;
            unit tests that exercise the router never instantiate it, and
            tests that need user-id behavior monkeypatch the subclass
            directly (the GitLab-suite pattern).
            """

        dua.DefaultUserAuth = DefaultUserAuth  # type: ignore[attr-defined]


_install_upstream_stubs()


# ─── Shared constants ──────────────────────────────────────────────────────

#: HS256 secret reused by the JWT mint path AND the refresh-token HMAC
#: (PRD §2.3 — one secret to rotate). Obvious non-secret string so a
#: credential grep never matches this file. Same value the GitLab suite
#: uses, so a full ``tests/`` run shares one secret.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: Two distinct test user ids in the canonical ``^[a-z]+:[0-9]+$`` shape
#: that ``provider_token_store`` / refresh-token storage accept. Used by
#: the per-user isolation tests (T-OH-S6 ``test_per_user_isolation``).
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: A fixed wall-clock anchor for ``frozen_time`` (2023-11-14T22:13:20Z).
#: Far from any TTL boundary so tests advance relative to it.
FROZEN_START = 1_700_000_000

#: Known-good OAuth env, applied by ``monkeypatch_env``. ``ALLOWED`` empty
#: == open sign-in (anyone with a GitHub account), matching the module's
#: documented default.
DEFAULT_OAUTH_ENV: dict[str, str] = {
    'OPENHANDS_JWT_SECRET': TEST_JWT_SECRET,
    'GITHUB_OAUTH_CLIENT_ID': 'test-github-client-id',
    'GITHUB_OAUTH_CLIENT_SECRET': 'test-github-client-secret',
    'OPENHANDS_PUBLIC_BASE_URL': 'https://oh.test.invalid',
    'OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES': 'oh,https',
    'OPENHANDS_ALLOWED_GITHUB_LOGINS': '',
}


# ─── Fixtures ────────────────────────────────────────────────────────────────


@pytest.fixture
def monkeypatch_env(
    monkeypatch: pytest.MonkeyPatch,
) -> Callable[..., dict[str, str]]:
    """Return a callable that stamps the OAuth env vars for the test.

    Calling it with no arguments installs :data:`DEFAULT_OAUTH_ENV`.
    Keyword overrides win over the defaults and may introduce keys not in
    the defaults (e.g. ``OPENHANDS_OAUTH_STATE_TTL_SECONDS='300'`` for the
    Fix A clamp tests). A value of ``None`` *deletes* the variable (for
    the "no env var present → default" path) rather than setting it to an
    empty string. All values are coerced to ``str``. Returns the effective
    env dict (excluding deleted keys) for assertion convenience::

        def test_env_override(monkeypatch_env):
            env = monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS=300)
            assert env['OPENHANDS_OAUTH_STATE_TTL_SECONDS'] == '300'

    All changes revert automatically at test teardown via ``monkeypatch``.
    """

    def _apply(**overrides: Any) -> dict[str, str]:
        merged: dict[str, Any] = {**DEFAULT_OAUTH_ENV, **overrides}
        effective: dict[str, str] = {}
        for key, value in merged.items():
            if value is None:
                monkeypatch.delenv(key, raising=False)
                continue
            str_value = str(value)
            monkeypatch.setenv(key, str_value)
            effective[key] = str_value
        return effective

    return _apply


@pytest.fixture
def state_store_dir(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Path:
    """Point the file-backed OAuth state store (Fix D) at a tmp dir.

    Sets ``OPENHANDS_OAUTH_STATE_DIR`` to ``<tmp>/oauth_state`` (the env
    var ``oauth_state_store`` reads, default ``~/.openhands/oauth_state/``)
    and returns the Path so T-OH-S4 tests can introspect file modes and
    on-disk JSON. The directory is created here; the store itself is
    responsible for the 0700/0600 mode invariants under test.
    """
    target = tmp_path / 'oauth_state'
    target.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv('OPENHANDS_OAUTH_STATE_DIR', str(target))
    return target


class FrozenClock:
    """A controllable stand-in for ``time.time()``.

    Installed by the :func:`frozen_time` fixture via
    ``monkeypatch.setattr(time, 'time', clock)`` so every module that
    calls ``time.time()`` (the GitHub auth module, ``oauth_config``, the
    state store, refresh tokens) reads the same pinned value. The clock
    is callable (returns the current pinned epoch as a float) and exposes
    ``advance`` / ``set`` for TTL-boundary tests::

        def test_expiry(frozen_time):
            frozen_time.set(0)        # login at t=0
            ...                       # mint state with ttl
            frozen_time.advance(1801) # cross the 30-min boundary
            ...                       # callback now sees expired state
    """

    def __init__(self, start: float = FROZEN_START) -> None:
        self.now: float = float(start)

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> float:
        """Move the clock forward by ``seconds`` and return the new time."""
        self.now += float(seconds)
        return self.now

    def set(self, epoch: float) -> float:
        """Pin the clock to an absolute ``epoch`` and return it."""
        self.now = float(epoch)
        return self.now


@pytest.fixture
def frozen_time(monkeypatch: pytest.MonkeyPatch) -> FrozenClock:
    """Pin ``time.time()`` to a controllable :class:`FrozenClock`.

    Patches the shared ``time`` module's ``time`` callable, so any code
    under test that does ``import time; time.time()`` observes the frozen
    value. Does NOT patch ``time.monotonic`` / ``time.sleep`` (TTL logic
    uses wall-clock ``time.time()`` only). Reverts at teardown.
    """
    clock = FrozenClock()
    monkeypatch.setattr(time, 'time', clock)
    return clock


# ─── GitHub HTTP mock ──────────────────────────────────────────────────────

#: Default canned ``/login/oauth/access_token`` body — GitHub's
#: happy-path token-exchange response (form-style fields returned as JSON
#: because the callback sends ``Accept: application/json``).
DEFAULT_TOKEN_RESPONSE: dict[str, Any] = {
    'access_token': 'gho_test_access_token_fixture',
    'token_type': 'bearer',
    'scope': 'repo,read:org',
}

#: Default canned ``GET https://api.github.com/user`` body. Numeric
#: ``id`` + string ``login`` match the callback's persistence path.
DEFAULT_USER_RESPONSE: dict[str, Any] = {
    'login': 'octocat',
    'id': 583231,
    'name': 'The Octocat',
}


class MockGitHubHTTP:
    """Wraps an ``httpx.MockTransport`` with mutable response state.

    Two endpoints are mocked, matching the calls in
    ``github_callback()``:

    * ``*/login/oauth/access_token`` — the token-exchange POST.
    * ``*/user`` — the ``api.github.com/user`` GET.

    Any other path returns 404 so a misrouted call fails loud. Every
    request is appended to ``requests`` for later assertion (e.g. that
    the ``Authorization: Bearer <access_token>`` header is set on the
    ``/user`` call).

    Error-path drivers (set on the instance before triggering the call):

    * ``token_response_status`` / ``token_response_body`` — drive the
      OAuth-failure and "bad token response" branches. A *string* body
      exercises the non-JSON 502 path; a dict is serialised as JSON.
    * ``user_response_status`` / ``user_response_body`` — drive the
      ``/user`` 502 / missing-fields branches.
    * ``simulate_token_timeout`` / ``simulate_user_timeout`` — raise
      ``httpx.TimeoutException`` to drive the network-error path.
    """

    def __init__(self) -> None:
        import httpx

        self.requests: list[Any] = []
        self.token_response_status: int = 200
        self.token_response_body: Any = dict(DEFAULT_TOKEN_RESPONSE)
        self.user_response_status: int = 200
        self.user_response_body: Any = dict(DEFAULT_USER_RESPONSE)
        self.simulate_token_timeout: bool = False
        self.simulate_user_timeout: bool = False
        self.transport = httpx.MockTransport(self._handler)

    def _handler(self, request):
        import httpx

        self.requests.append(request)
        path = request.url.path
        if path.endswith('/login/oauth/access_token'):
            if self.simulate_token_timeout:
                raise httpx.TimeoutException(
                    'simulated token-exchange timeout', request=request
                )
            return self._response(
                self.token_response_status, self.token_response_body
            )
        if path.endswith('/user'):
            if self.simulate_user_timeout:
                raise httpx.TimeoutException(
                    'simulated /user timeout', request=request
                )
            return self._response(
                self.user_response_status, self.user_response_body
            )
        return self._response(404, {'error': 'unmocked path', 'path': path})

    @staticmethod
    def _response(status_code: int, body: Any):
        """Build the canned ``httpx.Response`` (str body → raw, dict → JSON)."""
        import httpx

        if isinstance(body, str):
            return httpx.Response(status_code, content=body)
        return httpx.Response(status_code, json=body)

    def client(self):
        """Return a fresh ``httpx.AsyncClient`` bound to the mock transport.

        A new client per call mirrors the GitLab suite: the callback uses
        the client inside an ``async with`` block, so a shared client
        would be closed after the first ``__aexit__``.
        """
        import httpx

        return httpx.AsyncClient(transport=self.transport)

    def install_into_httpx(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Bind this transport to every ``httpx.AsyncClient(...)`` call.

        ``github_callback()`` constructs its client inline as
        ``httpx.AsyncClient(timeout=10)`` (no injectable factory yet), so
        the simplest way to mock it without refactoring the route is to
        wrap the constructor to inject ``transport=self.transport``::

            def test_callback_happy(monkeypatch, mock_github_token_endpoint):
                mock_github_token_endpoint.install_into_httpx(monkeypatch)
                ...

        If a later task refactors the callback to take an injectable
        client, tests can drop this and use :meth:`client` directly.
        """
        import httpx

        real_client = httpx.AsyncClient
        transport = self.transport

        def _factory(*args, **kwargs):
            kwargs.setdefault('transport', transport)
            return real_client(*args, **kwargs)

        monkeypatch.setattr(httpx, 'AsyncClient', _factory)


@pytest.fixture
def _mock_github_http() -> MockGitHubHTTP:
    """Per-test :class:`MockGitHubHTTP` (one shared transport per test).

    Private: tests request the public ``mock_github_token_endpoint`` /
    ``mock_github_user_endpoint`` fixtures, both of which resolve to this
    same instance (pytest caches fixtures per test), so a test that needs
    both endpoints drives one coherent transport. Skips cleanly if
    ``httpx`` is unavailable.
    """
    pytest.importorskip('httpx')
    return MockGitHubHTTP()


@pytest.fixture
def mock_github_token_endpoint(
    _mock_github_http: MockGitHubHTTP,
) -> MockGitHubHTTP:
    """Mock for GitHub's ``/login/oauth/access_token`` exchange.

    Returns the shared :class:`MockGitHubHTTP`; set ``token_response_*``
    / ``simulate_token_timeout`` on it to drive the token-exchange
    success and failure paths. Identical object to
    :func:`mock_github_user_endpoint` within one test.
    """
    return _mock_github_http


@pytest.fixture
def mock_github_user_endpoint(
    _mock_github_http: MockGitHubHTTP,
) -> MockGitHubHTTP:
    """Mock for GitHub's ``GET /user`` call.

    Returns the shared :class:`MockGitHubHTTP`; set ``user_response_*`` /
    ``simulate_user_timeout`` on it to drive the userinfo success and
    failure paths. Identical object to
    :func:`mock_github_token_endpoint` within one test.
    """
    return _mock_github_http
