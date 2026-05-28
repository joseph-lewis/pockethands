"""Fix C part 3 — GitLab refresh-token background refresher (T-OH-S8).

PRD POCKETHANDS_OAUTH_HARDENING §1.4 + §3 T-OH-S8. Five tests covering
``gitlab_refresher.maybe_refresh``:

 1. ``test_no_refresh_when_token_fresh``          — far-future expiry → no-op, no HTTP.
 2. ``test_refresh_when_token_near_expiry``        — within 7d → refresh, persists new token.
 3. ``test_refresh_failure_leaves_old_token_in_place`` — non-200 → old token untouched.
 4. ``test_refresh_no_refresh_token_in_file_is_noop``  — missing refresh_token → no-op.
 5. ``test_provider_tokens_atomic_write``          — persist crash leaves OLD token valid.

All five exercise the stdlib + httpx-mock path only (no FastAPI / jwt), so they
run on a bare dev box AND in the container. ``maybe_refresh`` is ``async``; the
tests drive it with ``asyncio.run`` to avoid a pytest-asyncio dependency (the
GitLab suite uses FastAPI's TestClient for its async routes; this module has no
route, so a direct ``asyncio.run`` is cleaner).

The ``home_dir`` fixture relocates ``$HOME`` so the per-user
``~/.openhands/users/<id>/provider_tokens.json`` writes (via
``provider_token_store``) never touch the real home — mirrors
``test_refresh_tokens.py``.
"""
from __future__ import annotations

import asyncio
import time
from pathlib import Path
from typing import Any

import pytest

from openhands.server.auth import gitlab_refresher, provider_token_store

# Canonical test user id in the ``^[a-z]+:[0-9]+$`` shape the store accepts.
USER_A = 'github:111'

#: 7-day refresh window from the module; below it we refresh, above it we skip.
_WINDOW = gitlab_refresher.REFRESH_WINDOW_SECONDS


@pytest.fixture
def home_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Point ``$HOME`` at a tmp dir so per-user token files stay isolated."""
    home = tmp_path / 'home'
    home.mkdir()
    monkeypatch.setenv('HOME', str(home))
    return home


@pytest.fixture
def gitlab_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Stamp the GitLab OAuth credentials the refresh POST body reads.

    The transport is mocked, so the exact values are irrelevant to the
    assertion — but setting them keeps the POST realistic (non-empty
    ``client_id`` / ``client_secret``) and documents what the live path sends.
    """
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_ID', 'test-gitlab-client-id')
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_SECRET', 'test-gitlab-client-secret')
    monkeypatch.setenv(
        'GITLAB_OAUTH_REDIRECT_URI',
        'https://oh.test.invalid/auth/gitlab/link/callback',
    )


class MockGitLabToken:
    """An ``httpx.MockTransport`` wrapper for GitLab's ``/oauth/token`` endpoint.

    Mutable response state drives the success / failure branches:

    * ``status`` / ``body`` — the canned response (dict → JSON; str → raw body,
      to exercise the non-JSON branch).
    * ``timeout`` — raise ``httpx.TimeoutException`` to drive the network path.

    Every inbound request is recorded on ``requests`` so a test can assert the
    endpoint was (or was NOT) hit and inspect the posted form fields.
    """

    def __init__(self) -> None:
        import httpx

        self.requests: list[Any] = []
        self.status: int = 200
        self.body: Any = {
            'access_token': 'glab-new-access-token',
            'refresh_token': 'glab-new-refresh-token',
            'token_type': 'bearer',
            'expires_in': 7200,
        }
        self.timeout: bool = False
        self.transport = httpx.MockTransport(self._handler)

    def _handler(self, request):
        import httpx

        self.requests.append(request)
        if self.timeout:
            raise httpx.TimeoutException('simulated refresh timeout', request=request)
        if isinstance(self.body, str):
            return httpx.Response(self.status, content=self.body)
        return httpx.Response(self.status, json=self.body)

    def client(self):
        import httpx

        return httpx.AsyncClient(transport=self.transport)

    def install(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Make ``gitlab_refresher._http_client()`` return this mock client."""
        monkeypatch.setattr(gitlab_refresher, '_http_client', self.client)


@pytest.fixture
def mock_gitlab_token(monkeypatch: pytest.MonkeyPatch) -> MockGitLabToken:
    """A :class:`MockGitLabToken` already wired into ``gitlab_refresher``."""
    pytest.importorskip('httpx')
    mock = MockGitLabToken()
    mock.install(monkeypatch)
    return mock


def _seed_gitlab(
    user_id: str,
    *,
    refresh_token: str | None = 'glab-old-refresh-token',
    expires_at: float | None = None,
    token: str = 'glab-old-access-token',
) -> dict[str, Any]:
    """Write a gitlab provider block for ``user_id`` and return it.

    ``refresh_token=None`` omits the key entirely (the no-refresh-token-on-file
    case). ``expires_at`` is written verbatim when provided.
    """
    block: dict[str, Any] = {
        'token': token,
        'user_id': '4242',
        'host': 'gitlab.com',
        'username': 'octo',
        'linked_at': '2026-05-26T00:00:00Z',
    }
    if refresh_token is not None:
        block['refresh_token'] = refresh_token
    if expires_at is not None:
        block['expires_at'] = expires_at
    provider_token_store.set_provider_token(user_id, 'gitlab', block)
    return block


def _gitlab_block(user_id: str) -> dict[str, Any]:
    """Read the on-disk gitlab block back for assertions."""
    return provider_token_store.read(user_id).get('gitlab', {})


# ─── 1: fresh token → no refresh ─────────────────────────────────────────────


def test_no_refresh_when_token_fresh(
    home_dir, gitlab_env, mock_gitlab_token
) -> None:
    """A token expiring well beyond the 7-day window is left untouched."""
    _seed_gitlab(USER_A, expires_at=time.time() + 30 * 86400)

    refreshed = asyncio.run(gitlab_refresher.maybe_refresh(USER_A))

    assert refreshed is False
    assert mock_gitlab_token.requests == []  # endpoint never hit.
    block = _gitlab_block(USER_A)
    assert block['token'] == 'glab-old-access-token'
    assert block['refresh_token'] == 'glab-old-refresh-token'


# ─── 2: near expiry → refresh + persist ──────────────────────────────────────


def test_refresh_when_token_near_expiry(
    home_dir, gitlab_env, mock_gitlab_token
) -> None:
    """A token inside the 7-day window is refreshed and the new token stored."""
    # Also seed a github block to prove never-clobber-other-keys on the write.
    provider_token_store.set_provider_token(
        USER_A, 'github', {'token': 'gho-untouched', 'user_id': '111'}
    )
    old_expires = time.time() + 3600  # 1 h out → well inside the 7-day window.
    _seed_gitlab(USER_A, expires_at=old_expires)

    refreshed = asyncio.run(gitlab_refresher.maybe_refresh(USER_A))

    assert refreshed is True
    assert len(mock_gitlab_token.requests) == 1  # the refresh POST fired once.
    block = _gitlab_block(USER_A)
    assert block['token'] == 'glab-new-access-token'
    assert block['refresh_token'] == 'glab-new-refresh-token'
    # New expiry computed from expires_in (7200s) > the old near-expiry stamp.
    assert block['expires_at'] > old_expires
    # Untouched metadata + the sibling github block both survive the write.
    assert block['username'] == 'octo'
    assert provider_token_store.read(USER_A)['github']['token'] == 'gho-untouched'


# ─── 3: refresh failure leaves the old token in place ────────────────────────


def test_refresh_failure_leaves_old_token_in_place(
    home_dir, gitlab_env, mock_gitlab_token
) -> None:
    """A non-200 from GitLab leaves the stored token exactly as it was.

    PRD §1.4: on refresh failure we keep the old (possibly stale) access token
    so the downstream GitLab call surfaces its own 401 — we never blank it.
    """
    old_expires = time.time() + 3600
    _seed_gitlab(USER_A, expires_at=old_expires)
    mock_gitlab_token.status = 401
    mock_gitlab_token.body = {'error': 'invalid_grant'}

    refreshed = asyncio.run(gitlab_refresher.maybe_refresh(USER_A))

    assert refreshed is False
    assert len(mock_gitlab_token.requests) == 1  # we did attempt the refresh.
    block = _gitlab_block(USER_A)
    assert block['token'] == 'glab-old-access-token'
    assert block['refresh_token'] == 'glab-old-refresh-token'
    assert block['expires_at'] == old_expires  # untouched.


# ─── 4: no refresh_token on file → no-op ─────────────────────────────────────


def test_refresh_no_refresh_token_in_file_is_noop(
    home_dir, gitlab_env, mock_gitlab_token
) -> None:
    """A near-expiry block lacking a ``refresh_token`` is a silent no-op."""
    _seed_gitlab(USER_A, refresh_token=None, expires_at=time.time() + 3600)

    refreshed = asyncio.run(gitlab_refresher.maybe_refresh(USER_A))

    assert refreshed is False
    assert mock_gitlab_token.requests == []  # never reached the HTTP call.
    block = _gitlab_block(USER_A)
    assert block['token'] == 'glab-old-access-token'
    assert 'refresh_token' not in block


# ─── 5: persist crash leaves the OLD token valid ─────────────────────────────


def test_provider_tokens_atomic_write(
    home_dir, gitlab_env, mock_gitlab_token, monkeypatch
) -> None:
    """A write failure during persistence leaves the OLD token intact.

    The refresh round-trip succeeds (mock returns 200 + a new token), but the
    store's ``_write_fd`` raises before mutating the file — modelling a disk
    error at the atomic-write step. ``maybe_refresh`` must swallow the ``OSError``,
    return ``False``, and leave the on-disk gitlab block byte-for-byte as it was
    (PRD §1.4 / §7 "atomic file writes ... the OLD valid token"). Mirrors the
    ``test_rotate_atomic_on_failure`` idiom in ``test_refresh_tokens.py``.
    """
    old_expires = time.time() + 3600
    _seed_gitlab(USER_A, expires_at=old_expires)  # seeded with the REAL writer.

    def _boom(*_a, **_k):
        raise OSError('simulated disk-full during provider_tokens write')

    # Patch only after seeding, so the failure hits the refresh persist alone.
    monkeypatch.setattr(provider_token_store, '_write_fd', _boom)

    refreshed = asyncio.run(gitlab_refresher.maybe_refresh(USER_A))

    assert refreshed is False
    # Reads don't go through _write_fd, so the original document survives intact.
    block = _gitlab_block(USER_A)
    assert block['token'] == 'glab-old-access-token'
    assert block['refresh_token'] == 'glab-old-refresh-token'
    assert block['expires_at'] == old_expires
