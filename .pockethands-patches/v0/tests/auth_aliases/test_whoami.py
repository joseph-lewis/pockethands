"""T-LE-S30 — GET /api/v1/auth/whoami identity-surface coverage.

PRD §1.2 (``GET /api/v1/auth/whoami`` row) + §2.2 (JWT claim shape) + AC-10
(``.ralph/prd.md`` — *Login With Either (GitHub OR GitLab, with Identity
Aliasing)*). Pins the wire contract of ``linked_providers.whoami`` (T-LE-S29)
across the three account shapes the tracker calls for:

* **GitHub-primary user with a linked GitLab** — ``sub`` prefix ``github:``;
  the ``gitlab`` token block is present. ``linked_providers`` lists the primary
  (GitHub) FIRST, then the linked GitLab (AC-F4 "Primary"-row ordering).
* **GitLab-primary user with a linked GitHub** — the symmetric direction:
  ``sub`` prefix ``gitlab:``; the GitLab row leads, the linked GitHub follows.
* **Primary-only user (no linked secondary)** — exactly one row, the primary;
  the other provider is absent because no token block exists for it.

Plus two contract guards that AC-10 implies:

* The ``auth_provider`` / ``auth_provider_id`` fields report the provider used
  THIS session (PRD §1.1), which may DIFFER from ``primary_provider`` — the
  whole point of "login with either" (a GitHub-primary user signing in via their
  linked GitLab still resolves to canonical ``github:<id>`` but reports
  ``auth_provider == "gitlab"``). The Flutter account UI (AC-F6) renders
  "Signed in via GitLab" from this field, NOT from the JWT ``sub``.
* The endpoint is Bearer-gated — no ``Authorization`` header ⇒ 401, never a
  canonical-less surface (``_require_user_id``, PRD §5 rule 11).

Auth idiom mirrors ``test_delete_github_secondary_succeeds.py``: a header-only
Bearer-decoder fake stands in for ``get_user_auth`` (the test trees are not
packages, so the fake is redeclared, not imported). The mint helper carries the
informational ``auth_provider*`` / ``login`` claims because ``whoami`` reads them
back via ``_jwt_claims_from_request`` (an unverified claims read — the token has
already been verified by ``_require_user_id`` when that runs).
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

#: Canonicals seeded by the ``fake_users_root`` conftest fixture.
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret the conftest / ``fake_users_root`` install as ``OPENHANDS_JWT_SECRET``.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Auth-stub plumbing (mirrors test_delete_github_secondary_succeeds.py) ───


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` returning a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that verifies + decodes the Bearer header.

    Mirrors the real chain closely enough for the whoami gate: the ``sub`` claim
    becomes the canonical user_id, and an absent/invalid token is a 401. The
    signature IS verified here (with ``secret``) so a tampered token is rejected
    exactly as upstream would — ``whoami``'s own claims read is the unverified
    one, deliberately, because this gate ran first.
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


def _mint_jwt(
    sub: str,
    secret: str,
    *,
    auth_provider: Optional[str] = None,
    auth_provider_id: Optional[str] = None,
    login: str = '',
) -> str:
    """Sign an HS256 JWT carrying the canonical-aware claim shape (PRD §2.2).

    ``sub`` is the CANONICAL user id verbatim; ``auth_provider`` /
    ``auth_provider_id`` (the provider used THIS session — informational only,
    PRD §1.1) and ``login`` are included when supplied so ``whoami`` can echo
    them back.
    """
    now = int(time.time())
    payload: dict = {'sub': sub, 'login': login, 'iat': now, 'exp': now + 3600}
    if auth_provider is not None:
        payload['auth_provider'] = auth_provider
    if auth_provider_id is not None:
        payload['auth_provider_id'] = auth_provider_id
    encoded = pyjwt.encode(payload, secret, algorithm='HS256')
    if isinstance(encoded, bytes):  # PyJWT 1.x compatibility
        encoded = encoded.decode('ascii')
    return encoded


def _build_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    """Mount the whoami router with the Bearer-decoder auth fake."""
    monkeypatch.setattr(
        linked_providers,
        'get_user_auth',
        _decoding_fake_get_user_auth(TEST_JWT_SECRET),
    )
    app = FastAPI()
    app.include_router(linked_providers.whoami_router)
    return TestClient(app)


def _github_payload(username: str) -> dict:
    """Minimal github provider-token block (carries username + linked_at)."""
    return {
        'token': f'gh-token-for-{username}',
        'user_id': '42229769',
        'username': username,
        'host': 'github.com',
        'linked_at': '2026-05-28T00:00:00Z',
    }


def _gitlab_payload(username: str) -> dict:
    """Minimal gitlab provider-token block (carries username + linked_at)."""
    return {
        'token': f'glab-token-for-{username}',
        'refresh_token': f'glab-refresh-for-{username}',
        'user_id': '7891011',
        'username': username,
        'host': 'gitlab.com',
        'linked_at': '2026-05-28T01:00:00Z',
    }


def _whoami(client: TestClient, jwt: str):
    return client.get(
        '/api/v1/auth/whoami', headers={'authorization': f'Bearer {jwt}'}
    )


# ─── Scenario 1: GitHub-primary user with a linked GitLab ──────────────────


def test_whoami_github_primary_with_linked_gitlab(monkeypatch, fake_users_root):
    """GitHub-primary + linked GitLab → canonical github, both rows, primary first.

    PRD §1.2 / AC-10: ``canonical_user_id`` is the JWT ``sub`` (``github:<id>``),
    ``primary_provider`` is its prefix, and ``linked_providers`` lists the primary
    GitHub row FIRST then the linked GitLab row (AC-F4 ordering). The GitLab row
    surfaces its block's ``username`` / ``linked_at`` but NEVER the token.
    """
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'github', _github_payload('octocat')
    )
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_jwt(
        GITHUB_CANONICAL,
        TEST_JWT_SECRET,
        auth_provider='github',
        auth_provider_id=GITHUB_CANONICAL,
        login='octocat',
    )

    resp = _whoami(client, jwt)

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITHUB_CANONICAL
    assert body['primary_provider'] == 'github'
    assert body['auth_provider'] == 'github'
    assert body['auth_provider_id'] == GITHUB_CANONICAL
    assert body['login'] == 'octocat'

    rows = body['linked_providers']
    assert [r['kind'] for r in rows] == ['github', 'gitlab']
    github_row, gitlab_row = rows
    assert github_row['username'] == 'octocat'
    assert gitlab_row['username'] == 'octocat-gl'
    assert gitlab_row['linked_at'] == '2026-05-28T01:00:00Z'
    # The wire contract NEVER leaks raw tokens (PRD §1.2).
    for row in rows:
        assert 'token' not in row
        assert 'refresh_token' not in row


# ─── Scenario 2: GitLab-primary user with a linked GitHub ──────────────────


def test_whoami_gitlab_primary_with_linked_github(monkeypatch, fake_users_root):
    """GitLab-primary + linked GitHub → symmetric: GitLab row leads, GitHub follows.

    The exact mirror of scenario 1 with the prefixes swapped — proves the surface
    is provider-symmetric (PRD §2.2 / AC-10) and not GitHub-special-cased.
    """
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'gitlab', _gitlab_payload('octocat-gl')
    )
    provider_token_store.set_provider_token(
        GITLAB_CANONICAL, 'github', _github_payload('octocat')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_jwt(
        GITLAB_CANONICAL,
        TEST_JWT_SECRET,
        auth_provider='gitlab',
        auth_provider_id=GITLAB_CANONICAL,
        login='octocat-gl',
    )

    resp = _whoami(client, jwt)

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITLAB_CANONICAL
    assert body['primary_provider'] == 'gitlab'
    assert body['auth_provider'] == 'gitlab'
    assert body['auth_provider_id'] == GITLAB_CANONICAL
    assert body['login'] == 'octocat-gl'

    rows = body['linked_providers']
    assert [r['kind'] for r in rows] == ['gitlab', 'github']
    gitlab_row, github_row = rows
    assert gitlab_row['username'] == 'octocat-gl'
    assert github_row['username'] == 'octocat'
    assert github_row['linked_at'] == '2026-05-28T00:00:00Z'


# ─── Scenario 3: primary-only user (no linked secondary) ───────────────────


def test_whoami_primary_only_no_linked_secondary(monkeypatch, fake_users_root):
    """Primary-only GitHub user → exactly one row (github); gitlab absent.

    No ``gitlab`` token block has been written (the user never linked a second
    provider — PRD §2.4 "a canonical with zero alias rows is FINE"). The primary
    row is synthesised even with NO provider-tokens file (a fresh primary sign-in
    mints a JWT without writing tokens — recon §"login callback"), so ``username``
    falls back to the canonical id tail.
    """
    # No provider tokens seeded at all: exercises the empty-store primary row.
    client = _build_client(monkeypatch)
    jwt = _mint_jwt(
        GITHUB_CANONICAL,
        TEST_JWT_SECRET,
        auth_provider='github',
        auth_provider_id=GITHUB_CANONICAL,
        login='octocat',
    )

    resp = _whoami(client, jwt)

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITHUB_CANONICAL
    assert body['primary_provider'] == 'github'
    rows = body['linked_providers']
    assert [r['kind'] for r in rows] == ['github']
    assert rows[0]['username'] == '42229769'
    assert rows[0]['linked_at'] is None


# ─── Contract guard: auth_provider reflects THIS session, not the primary ──


def test_whoami_auth_provider_reflects_this_session_not_primary(
    monkeypatch, fake_users_root
):
    """Login-with-either: GitHub-primary user signing in via their linked GitLab.

    The core PRD promise (§0 Scenario A step 5 / §2.2): the user authenticated
    THIS session with GitLab, so the JWT carries ``auth_provider == "gitlab"`` and
    ``auth_provider_id == "gitlab:<id>"`` — yet ``sub`` (canonical) stays
    ``github:<id>``. ``whoami`` must report ``primary_provider == "github"`` (from
    the canonical) while echoing ``auth_provider == "gitlab"`` (from the session
    claim), so the Flutter UI can show "Signed in via GitLab" (AC-F6) without
    confusing it for the primary identity.
    """
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'github', _github_payload('octocat')
    )
    provider_token_store.set_provider_token(
        GITHUB_CANONICAL, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch)
    jwt = _mint_jwt(
        GITHUB_CANONICAL,
        TEST_JWT_SECRET,
        auth_provider='gitlab',
        auth_provider_id=GITLAB_CANONICAL,
        login='octocat-gl',
    )

    resp = _whoami(client, jwt)

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITHUB_CANONICAL
    assert body['primary_provider'] == 'github'
    assert body['auth_provider'] == 'gitlab'
    assert body['auth_provider_id'] == GITLAB_CANONICAL
    # primary_provider (canonical-derived) and auth_provider (session) DIFFER.
    assert body['primary_provider'] != body['auth_provider']


# ─── Contract guard: Bearer-gated ──────────────────────────────────────────


def test_whoami_requires_bearer_auth(monkeypatch, fake_users_root):
    """No ``Authorization`` header ⇒ 401, never a canonical-less surface.

    ``_require_user_id`` (PRD §5 rule 11) short-circuits to 401 before any claims
    read — whoami is identity-bearing and must never serve an unauthenticated
    caller.
    """
    client = _build_client(monkeypatch)

    resp = client.get('/api/v1/auth/whoami')

    assert resp.status_code == 401, resp.text
