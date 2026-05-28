"""Fix A — configurable OAuth state TTL (T-OH-S3).

PRD POCKETHANDS_OAUTH_HARDENING §1.1 + §3 T-OH-S3. Six tests:

1. ``test_default_ttl_is_1800``            — no env var → 1800.
2. ``test_env_override``                   — env=300 → 300.
3. ``test_clamp_low``                      — env below floor → 60.
4. ``test_clamp_high``                     — env above cap → 7200.
5. ``test_invalid_falls_back_to_default``  — env="banana" → 1800 + WARNING.
6. ``test_github_login_uses_configured_ttl`` — login stores expiry at
   ``now + configured_ttl``; callback within the window succeeds, past
   the window hits the expired-state path.

Tests 1-5 exercise :func:`openhands.server.auth.oauth_config.state_ttl_seconds`
directly (a pure ``os.environ`` reader). Test 6 drives the real
``github_login`` → ``github_callback`` round trip against the
``frozen_time`` clock and the ``mock_github_token_endpoint`` HTTP mock
from ``conftest.py`` to prove the login path delegates to the config.

The GitLab side of Fix A (``state_cookie.mint`` delegating its default
``ttl_seconds`` to the same accessor) is covered for backward
compatibility by the existing ``tests/gitlab_oauth/test_state_cookie.py``
suite, which must stay green (``DEFAULT_TTL_SECONDS == 600`` is pinned
there; the symbol is unchanged — only ``mint``'s *default behavior* now
delegates).
"""
from __future__ import annotations

import asyncio
import importlib
import logging

import pytest

from openhands.server.auth import oauth_config


# ─── Tests 1-5: the oauth_config accessor ─────────────────────────────────


def test_default_ttl_is_1800(monkeypatch: pytest.MonkeyPatch) -> None:
    """No env var present → the 30-minute default."""
    monkeypatch.delenv(oauth_config.ENV_STATE_TTL_SECONDS, raising=False)
    assert oauth_config.state_ttl_seconds() == 1800


def test_env_override(monkeypatch_env) -> None:
    """A valid in-range override is honored verbatim."""
    monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS=300)
    assert oauth_config.state_ttl_seconds() == 300


def test_clamp_low(monkeypatch_env) -> None:
    """A value below the 60s floor clamps up to 60 (NOT the default)."""
    monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS=5)
    assert oauth_config.state_ttl_seconds() == 60


def test_clamp_high(monkeypatch_env) -> None:
    """A value above the 7200s cap clamps down to 7200 (NOT the default)."""
    monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS=99999)
    assert oauth_config.state_ttl_seconds() == 7200


def test_invalid_falls_back_to_default(
    monkeypatch_env, caplog: pytest.LogCaptureFixture
) -> None:
    """A non-integer value falls back to the default and logs a WARNING.

    In-container, OpenHands configures the ``openhands`` ancestor logger
    with ``propagate=False`` plus its own stderr handler, so the WARNING
    never reaches the root handler ``caplog`` installs (it shows up in
    captured stderr but ``caplog.records`` stays empty). Force propagation
    across the ancestor chain for the duration of the assertion — and
    restore it afterwards — so the record reaches ``caplog`` regardless of
    the host logging configuration. The product behaviour under test (a
    WARNING is emitted on invalid input) is unchanged; this only fixes the
    capture mechanism so the suite is green in CI as well as standalone.
    """
    monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS='banana')
    saved: list[tuple[logging.Logger, bool]] = []
    name = oauth_config.__name__
    while True:
        ancestor = logging.getLogger(name)
        saved.append((ancestor, ancestor.propagate))
        ancestor.propagate = True
        if '.' not in name:
            break
        name = name.rsplit('.', 1)[0]
    try:
        with caplog.at_level(logging.WARNING, logger=oauth_config.__name__):
            assert oauth_config.state_ttl_seconds() == 1800
        assert any(
            record.levelno == logging.WARNING for record in caplog.records
        ), 'expected a WARNING when the TTL env var is not an integer'
    finally:
        for ancestor, propagate in saved:
            ancestor.propagate = propagate


# ─── Test 6: the github_login → github_callback round trip ────────────────


def test_github_login_uses_configured_ttl(
    monkeypatch: pytest.MonkeyPatch,
    monkeypatch_env,
    frozen_time,
    state_store_dir,
    mock_github_token_endpoint,
) -> None:
    """``github_login`` stamps state expiry at ``now + configured_ttl``.

    Uses a deliberately non-default TTL (300s) so the assertion proves
    the login read the *configured* value rather than a hard-coded
    constant. A callback one second inside the window completes the OAuth
    flow (302 with ``token=``); a fresh login whose state has aged one
    second past the window hits the expired-state path.

    Post-Fix D (T-OH-S4) the state lives in the file-backed
    ``oauth_state_store`` (under the ``state_store_dir`` tmp dir) rather
    than an in-process dict, so we recover the minted ``state`` from the
    GitHub authorize URL and assert the on-disk expiry.
    """
    import json
    from urllib.parse import parse_qs, urlparse

    from fastapi.responses import RedirectResponse
    from starlette.requests import Request

    def _fake_request() -> Request:
        """Minimal ASGI ``Request`` for the now-``request``-typed callback.

        Fix C (T-OH-S6) added ``request: Request`` to ``github_callback`` to
        record the caller's UA/IP on the minted refresh token; a direct
        (non-TestClient) call must supply one. Only ``.headers`` / ``.client``
        are read by the happy path.
        """
        return Request(
            {
                'type': 'http',
                'method': 'GET',
                'path': '/auth/github/callback',
                'headers': [(b'user-agent', b'pytest')],
                'query_string': b'',
                'client': ('127.0.0.1', 12345),
            }
        )

    # Env must be set BEFORE (re)importing the GitHub module, because it
    # reads CLIENT_ID / PUBLIC_BASE / JWT_SECRET into module constants at
    # import. The TTL itself is read lazily, so it tracks the env live.
    configured_ttl = 300
    monkeypatch_env(OPENHANDS_OAUTH_STATE_TTL_SECONDS=configured_ttl)
    # Isolate $HOME so the happy-path refresh-token write (Fix C) lands in the
    # tmp tree, not the real home dir.
    monkeypatch.setenv('HOME', str(state_store_dir.parent))

    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    mock_github_token_endpoint.install_into_httpx(monkeypatch)

    redirect = 'oh://auth/callback'

    def _state_of(resp: RedirectResponse) -> str:
        return parse_qs(urlparse(resp.headers['location']).query)['state'][0]

    # ── Phase A: login at t=0 stamps expiry at exactly now + configured_ttl.
    frozen_time.set(0)
    login_resp = asyncio.run(gh.github_login(redirect=redirect))
    assert isinstance(login_resp, RedirectResponse)
    state_valid = _state_of(login_resp)
    state_file = state_store_dir / f'{state_valid}.json'
    assert state_file.exists()
    payload = json.loads(state_file.read_text())
    assert payload['redirect'] == redirect
    assert payload['expires_at'] == float(configured_ttl)

    # ── Phase B: a callback one second inside the window succeeds.
    frozen_time.set(configured_ttl - 1)
    ok_resp = asyncio.run(
        gh.github_callback(_fake_request(), code='fake-code', state=state_valid)
    )
    assert ok_resp.status_code == 302
    assert 'token=' in ok_resp.headers['location']
    # The state was consumed (popped) by the successful callback.
    assert not state_file.exists()

    # ── Phase C: a fresh login whose state ages past the window now renders
    # the Fix B (T-OH-S5) friendly retry page (200 text/html) instead of
    # raising HTTPException(400, "Expired state"). The TTL is still enforced —
    # the state is genuinely past its window — only the surface changed from
    # raw JSON to a branded, single-click-recoverable HTML page.
    frozen_time.set(0)
    login_resp2 = asyncio.run(gh.github_login(redirect=redirect))
    state_expired = _state_of(login_resp2)
    frozen_time.set(configured_ttl + 1)
    expired_resp = asyncio.run(
        gh.github_callback(_fake_request(), code='fake-code', state=state_expired)
    )
    assert expired_resp.status_code == 200
    assert 'text/html' in expired_resp.headers['content-type']
    assert 'Try again' in expired_resp.body.decode()
