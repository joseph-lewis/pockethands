"""T-LE-S28 (half 1) — DELETE /api/v1/auth/linked-providers/github REFUSES the primary-only case.

PRD §0 Scenario E + §1.2 (``DELETE /github`` row) + §1.3 + §9 (``.ralph/prd.md`` —
*Login With Either (GitHub OR GitLab, with Identity Aliasing)*). AC-9 second half.

The endpoint (``linked_providers.unlink_github``, T-LE-S27) is symmetric to the
existing ``DELETE /gitlab`` with ONE extra guard:

> When GitHub is the caller's CURRENT canonical primary (the JWT ``sub`` is a
> ``github:<id>``) AND no other provider is linked, the unlink is REFUSED with
> 400 ``cannot_unlink_primary_provider`` — removing it would leave the account
> with no linked provider surface (PRD §0 Scenario E / §9).

This module pins the REFUSE side: a GitHub-primary caller with no other linked
provider gets a 400 carrying ``{reason: "cannot_unlink_primary_provider", hint:
...}`` and — critically — the refusal short-circuits BEFORE the token store is
touched, so a refused unlink never mutates the user's ``provider_tokens.json``
(the sibling success cases live in ``test_delete_github_secondary_succeeds.py``).

"Primary" is decided server-side from the JWT ``sub`` prefix only (PRD §1.1 —
the canonical id is ``<provider>:<numeric-id>``); "no other linked provider" is
decided from the caller's ``provider_tokens.json`` (the SAME notion the GET
listing renders), so the two cover the two on-disk shapes that both mean
"GitHub is the only thing keeping this account reachable": no token file at all,
and a token file that carries ONLY a ``github`` block.

Auth idiom mirrors ``test_merge_abandon.py`` / ``tests/gitlab_oauth/
test_linked_providers_delete.py``: the endpoint reads the canonical from the JWT
``sub`` only, so we monkeypatch ``linked_providers.get_user_auth`` with a
header-only Bearer-decoder fake and call DELETE with ``Authorization: Bearer
<jwt>``. The two trees are not packages, so the fake is redeclared (not imported)
per the sibling convention.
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

#: GitHub-primary canonical (its ``sub`` prefix ``github:`` makes GitHub the
#: primary provider — the guarded case). Matches the conftest constant.
GITHUB_CANONICAL = 'github:42229769'

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (and that the
#: ``fake_users_root`` fixture re-installs). The unlink endpoint itself does not
#: verify the JWT — the upstream ``get_user_auth`` does (here stubbed by
#: ``_decoding_fake_get_user_auth``); we sign with this so the fake accepts it.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Auth-stub plumbing (mirrors tests/gitlab_oauth/test_linked_providers_delete.py) ─


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only.

    ``_require_user_id`` short-circuits to 401 when the ``Authorization`` header
    is missing (PRD §5 rule 11 — the ``?jwt=`` query fallback is strictly scoped
    to ``/auth/gitlab/link/start``), so this fake refuses anything else too.
    Duplicated from the sibling suites (the test trees are not packages).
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
    """Minimal github provider-token block (matches the callback wire shape)."""
    return {
        'token': 'gh-token-primary-only',
        'user_id': '42229769',
        'username': username,
        'host': 'github.com',
        'linked_at': '2026-05-28T00:00:00Z',
    }


def _delete_github(client: TestClient, jwt: str):
    """Issue the DELETE with a Bearer header (TestClient needs request() for a body-less verb)."""
    return client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/github',
        headers={'authorization': f'Bearer {jwt}'},
    )


# ─── Refuse: GitHub-primary, no other linked provider ─────────────────────


def test_delete_github_primary_no_token_file_refuses_400(
    monkeypatch, fake_users_root
):
    """No ``provider_tokens.json`` at all → GitHub is the only reachable surface → 400.

    PRD §0 Scenario E: a GitHub-primary caller (``sub=github:42229769``) with
    nothing else linked is refused with 400 ``cannot_unlink_primary_provider`` —
    unlinking would orphan the account. With no token file, ``_has_other_linked_provider``
    sees an empty dict and reports "no other provider", so the guard fires.
    """
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 400, resp.text
    body = resp.json()
    assert body['reason'] == 'cannot_unlink_primary_provider'
    assert 'hint' in body and body['hint']


def test_delete_github_primary_only_github_block_refuses_400(
    monkeypatch, fake_users_root
):
    """Token file carries ONLY a github block → still no OTHER provider → 400.

    Sharper than the no-file case: the file EXISTS but holds nothing except the
    ``github`` block, so ``_has_other_linked_provider`` still reports "no other
    provider" and the guard refuses. This is the common real-world shape — a
    GitHub-primary user who has never linked GitLab.
    """
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'github', _github_payload('octocat')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 400, resp.text
    assert resp.json()['reason'] == 'cannot_unlink_primary_provider'


def test_delete_github_primary_refuse_does_not_delete_github_block(
    monkeypatch, fake_users_root
):
    """A refused unlink leaves ``provider_tokens.json`` byte-for-byte intact.

    The guard returns the 400 BEFORE calling ``provider_token_store.delete_provider_token``
    (linked_providers.unlink_github), so the github block the caller still depends
    on for sign-in MUST survive the refused request unchanged — a refusal that
    deleted the token anyway would defeat its own purpose (the account would be
    left both un-unlinkable AND token-less).
    """
    block = _github_payload('octocat')
    provider_token_store.set_provider_token(GITHUB_CANONICAL, 'github', block)
    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)

    resp = _delete_github(client, jwt)

    assert resp.status_code == 400, resp.text
    assert provider_token_store.read(GITHUB_CANONICAL) == {'github': block}


# ─── Auth gate runs ahead of the primary guard ───────────────────────────


def test_delete_github_no_jwt_returns_401_not_400(
    monkeypatch, fake_users_root
):
    """No ``Authorization`` header → 401 (auth gate) BEFORE the primary-only guard.

    ``_require_user_id`` rejects a missing header up front (PRD §5 rule 11), so an
    unauthenticated DELETE never reaches the ``cannot_unlink_primary_provider``
    branch — it is a 401, not a 400. The github block is also left untouched.
    """
    block = _github_payload('octocat')
    provider_token_store.set_provider_token(GITHUB_CANONICAL, 'github', block)
    client = _build_client(monkeypatch)

    resp = client.request('DELETE', '/api/v1/auth/linked-providers/github')

    assert resp.status_code == 401
    assert provider_token_store.read(GITHUB_CANONICAL) == {'github': block}


def test_delete_github_invalid_jwt_returns_401(
    monkeypatch, fake_users_root
):
    """A garbage Bearer token → 401; the github block is left intact."""
    block = _github_payload('octocat')
    provider_token_store.set_provider_token(GITHUB_CANONICAL, 'github', block)
    client = _build_client(monkeypatch)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/github',
        headers={'authorization': 'Bearer not-a-real-jwt'},
    )

    assert resp.status_code == 401
    assert provider_token_store.read(GITHUB_CANONICAL) == {'github': block}
