"""T-LE-S28 (half 2) — DELETE /api/v1/auth/linked-providers/github SUCCEEDS when GitHub is safe to remove.

PRD §0 Scenario D + §1.2 (``DELETE /github`` row) + §9 (``.ralph/prd.md`` —
*Login With Either (GitHub OR GitLab, with Identity Aliasing)*). AC-9 first half.

The endpoint (``linked_providers.unlink_github``, T-LE-S27) only refuses the one
"would orphan the account" case (covered by ``test_delete_github_primary_only_refuses.py``).
Everywhere else it behaves exactly like the existing ``DELETE /gitlab``: it
removes only the caller's ``github`` provider-token block and returns 204, never
touching the other provider keys (never-clobber invariant, AGENTS.md rule 3 /
PRD §2.3).

This module pins the SUCCESS side across the two shapes that are safe to unlink:

* **GitHub is a SECONDARY provider** — the caller's canonical is a ``gitlab:<id>``
  (the JWT ``sub`` prefix is ``gitlab:``), and GitHub was linked later. The
  primary-only guard keys off the ``sub`` prefix, so it never fires here; unlink
  always proceeds (PRD §0 Scenario D — unlink a non-primary provider).
* **GitHub IS primary BUT another provider is linked** — the caller's canonical
  is ``github:<id>`` yet a ``gitlab`` block is present, so the account stays
  reachable via GitLab after the unlink. The guard's "no other linked provider"
  half is false, so unlink proceeds (PRD §9 — "User links GitLab while signed in
  as GitHub-primary, then UNLINKs GitHub" is refused ONLY when GitLab is absent).

Each asserts the symmetric ``DELETE /gitlab`` contract: 204 on success, the
``github`` block removed from disk, the OTHER provider block preserved
bit-for-bit, and idempotency (a second DELETE is still 204).

Auth idiom mirrors ``test_merge_abandon.py`` / the sibling refuse module: a
header-only Bearer-decoder fake stands in for ``get_user_auth``, redeclared (not
imported) because the test trees are not packages.
"""
from __future__ import annotations

import time
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import (  # noqa: E402
    linked_providers,
    provider_token_store,
)

#: GitLab-primary canonical (``sub`` prefix ``gitlab:`` ⇒ GitHub is a SECONDARY
#: provider for this caller — the unguarded direction). Matches the conftest.
GITLAB_CANONICAL = 'gitlab:7891011'
#: GitHub-primary canonical — used for the "primary but another provider linked"
#: success direction (guard's "no other linked" half is false).
GITHUB_CANONICAL = 'github:42229769'

#: HS256 secret the conftest / ``fake_users_root`` install as ``OPENHANDS_JWT_SECRET``.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Auth-stub plumbing (mirrors test_delete_github_primary_only_refuses.py) ─


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only."""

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


def _mint_canonical_jwt(sub: str, secret: str) -> str:
    """Sign an HS256 JWT carrying ``sub=<canonical>`` for the unlink auth gate."""
    now = int(time.time())
    encoded = pyjwt.encode(
        {'sub': sub, 'iat': now, 'exp': now + 3600},
        secret,
        algorithm='HS256',
    )
    if isinstance(encoded, bytes):  # PyJWT 1.x compatibility
        encoded = encoded.decode('ascii')
    return encoded


def _build_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    """Mount the linked-providers router with the Bearer-decoder auth fake."""
    monkeypatch.setattr(
        linked_providers,
        'get_user_auth',
        _decoding_fake_get_user_auth(TEST_JWT_SECRET),
    )
    app = FastAPI()
    app.include_router(linked_providers.linked_providers_router)
    return TestClient(app)


def _github_payload(username: str) -> dict:
    """Minimal github provider-token block (the secondary being unlinked)."""
    return {
        'token': f'gh-token-for-{username}',
        'user_id': '42229769',
        'username': username,
        'host': 'github.com',
        'linked_at': '2026-05-28T00:00:00Z',
    }


def _gitlab_payload(username: str) -> dict:
    """Minimal gitlab provider-token block (the one that must survive)."""
    return {
        'token': f'glab-token-for-{username}',
        'refresh_token': f'glab-refresh-for-{username}',
        'user_id': '7891011',
        'username': username,
        'host': 'gitlab.com',
        'linked_at': '2026-05-28T00:00:00Z',
    }


def _delete_github(client: TestClient, jwt: str):
    """Issue the DELETE with a Bearer header (TestClient needs request() for a body-less verb)."""
    return client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/github',
        headers={'authorization': f'Bearer {jwt}'},
    )


# ─── GitHub is a SECONDARY provider (caller canonical is gitlab:<id>) ──────


def test_delete_github_secondary_returns_204_and_removes_block(
    monkeypatch, fake_users_root
):
    """GitLab-primary caller unlinks their linked GitHub → 204 and github block gone.

    PRD §0 Scenario D: the primary-only guard keys off the ``sub`` prefix
    (``gitlab:`` here), so it never fires — the unlink proceeds and removes only
    the ``github`` block. With no other key present, the file reads empty after.
    """
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'github', _github_payload('octocat')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 204, resp.text
    assert resp.content == b''
    assert provider_token_store.read(GITLAB_CANONICAL) == {}


def test_delete_github_secondary_preserves_gitlab_block(
    monkeypatch, fake_users_root
):
    """Unlinking the secondary GitHub leaves the primary GitLab block bit-for-bit intact.

    Never-clobber invariant (AGENTS.md rule 3 / PRD §2.3): the unlink deletes only
    the ``github`` key. The caller's own ``gitlab`` block — the primary identity's
    stored token — MUST survive unchanged so the user keeps signing in via GitLab.
    """
    gitlab_block = _gitlab_payload('octocat-gl')
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'gitlab', gitlab_block
    )
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'github', _github_payload('octocat')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 204, resp.text
    assert provider_token_store.read(GITLAB_CANONICAL) == {'gitlab': gitlab_block}


def test_delete_github_secondary_idempotent_second_call(
    monkeypatch, fake_users_root
):
    """A second DELETE (github already gone) is still 204 (symmetric to /gitlab).

    The store's ``delete_provider_token`` collapses "no key" and "no file" to
    "nothing removed"; the handler returns 204 either way (PRD §1.2 "204 either
    way" — the same idempotency the existing ``DELETE /gitlab`` documents).
    """
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'github', _github_payload('octocat')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)

    first = _delete_github(client, jwt)
    second = _delete_github(client, jwt)

    assert first.status_code == 204, first.text
    assert second.status_code == 204, second.text


# ─── GitHub IS primary, but another provider is linked (account stays reachable) ─


def test_delete_github_primary_with_gitlab_linked_succeeds_204(
    monkeypatch, fake_users_root
):
    """GitHub-primary caller WITH GitLab linked may unlink GitHub → 204.

    PRD §9 ("User links GitLab while signed in as GitHub-primary, then UNLINKs
    GitHub"): the guard refuses ONLY when no other provider is linked. Here a
    ``gitlab`` block is present, so ``_has_other_linked_provider`` reports "yes,
    another provider", the guard does NOT fire, and the unlink proceeds even
    though the caller's ``sub`` is ``github:``. The canonical stays ``github:<id>``
    (forever, PRD §1.1) — only the provider-token block is removed.
    """
    gitlab_block = _gitlab_payload('octocat-gl')
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'github', _github_payload('octocat')
    )
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'gitlab', gitlab_block
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 204, resp.text
    assert provider_token_store.read(GITHUB_CANONICAL) == {'gitlab': gitlab_block}


def test_delete_github_only_affects_calling_user(
    monkeypatch, fake_users_root
):
    """A caller's unlink leaves OTHER users' token files bit-for-bit identical.

    Per-user isolation (AGENTS.md rule 3 / AC-11): the unlink path is built
    server-side from the JWT-derived canonical, so a GitLab-primary caller
    removing their own GitHub block cannot reach into another canonical's
    ``provider_tokens.json``. Seeds a github block for BOTH the caller and an
    unrelated GitHub-primary user; only the caller's is removed.
    """
    other_block = _github_payload('unrelated-user')
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'github', _github_payload('octocat')
    )
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'github', other_block
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 204, resp.text
    assert provider_token_store.read(GITLAB_CANONICAL) == {}
    assert provider_token_store.read(GITHUB_CANONICAL) == {'github': other_block}
