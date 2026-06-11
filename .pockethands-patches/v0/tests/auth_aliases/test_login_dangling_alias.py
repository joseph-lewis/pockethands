"""T-LE-S13 / AC-13 (GitLab side) — a DANGLING alias is a hard 500, never a
silent fall-through to a fresh account under the auth-provider id.

PRD §1.3 failure-mode contract + §2.3 SIGN-IN PATH step 4 (``.ralph/prd.md`` —
*Login With Either (GitHub OR GitLab, with Identity Aliasing)*):

> **Alias points to a canonical user whose folder no longer exists** → JWT mint
> returns **500** with ``{"error": "identity_alias_dangling"}``. This is a
> server-side data integrity bug; do NOT auto-recover by signing the user up
> fresh under the auth-provider id (that would let an attacker who knows the
> alias shape force themselves into a new account with the old alias name).

T-LE-S10 wired the SIGN-IN PATH into ``gitlab_login_callback`` (the
``resolve_canonical`` → user-dir-verification → mint chain); T-LE-S11 covered
the brand-new-user create-folder branch and T-LE-S12 the aliased-to-existing
branch. This is the THIRD, error-path branch of PRD §2.3 step 4: the alias
resolves to a canonical (``canonical != candidate``) whose ``users/`` dir is
GONE. The callback must return JSONResponse 500 ``identity_alias_dangling`` and
take NEITHER the create-folder branch (which is reserved for the
self-canonical first-sign-in case) NOR any mint path — so no ``gitlab:<id>``
dir is materialised, the attacker-forces-new-account vector (PRD §1.3 /
§9 "force-yourself-into-a-new-account") is closed, and the alias table is left
exactly as seeded (the SIGN-IN path only READS it).

The two tests:

1. ``test_gitlab_login_dangling_alias_returns_500`` — the AC-13 core: seed
   ``gitlab:5550000 → github:99999`` with NO ``users/github:99999/`` on disk,
   drive the callback, assert it is a JSONResponse 500 whose body is exactly
   ``{"error": "identity_alias_dangling"}`` (NOT a 302 redirect with a token).
2. ``test_gitlab_login_dangling_alias_creates_no_user_dir_and_isolates`` — the
   explicit "NEVER falls through to creating a new user as ``gitlab:N``"
   assertion of T-LE-S13, plus the AGENTS.md rule 3 / AC-11 isolation
   invariants: neither the candidate (``gitlab:5550000``) nor the dangling
   target (``github:99999``) dir appears, the alias table is unchanged (the
   SIGN-IN path never writes a row), and the two seeded canonicals are
   byte-for-byte untouched (no rename / merge side-effect on the error path).

Drive idiom mirrors ``test_gitlab_login_aliased`` (the T-LE-S12 sibling) MINUS
the JWT-signer reload: the dangling branch (``gitlab_oauth.py`` §2.3 step 4)
returns BEFORE the lazy ``github_oauth_user_auth`` import + ``_mint_jwt`` call,
so this path never touches the signer — no reload, no upstream
``default_user_auth`` / ``AuthType`` stub needed. The CSRF ``state`` is seeded
directly through ``oauth_state_store.put``; ``gitlab_oauth._http_client`` is
monkeypatched to the conftest ``mock_gitlab_http`` transport so the
code→token→numeric-id path runs without a live GitLab. The dangling alias row
is seeded through the real ``IdentityAliasStore`` at the path the callback
resolves (sibling of ``OPENHANDS_USERS_DIR`` — PRD §2.4), exactly as the
T-LE-S12 sibling does.
"""
from __future__ import annotations

import asyncio
import json
import time

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

from openhands.server.auth import (  # noqa: E402
    gitlab_oauth,
    identity_aliases,
    oauth_state_store,
)

#: The dangling canonical the alias points at — a ``github:`` id that is
#: DELIBERATELY NOT one of the ``fake_users_root`` seeds
#: (``github:42229769`` / ``gitlab:7891011``), so ``users/github:99999/`` is
#: absent on disk. The exact value the T-LE-S13 tracker line names. The
#: SIGN-IN PATH user-dir verification (PRD §2.3 step 4) finds no dir for it and
#: — because ``canonical != candidate`` — takes the dangling-500 branch rather
#: than the self-canonical create-folder branch.
DANGLING_CANONICAL = 'github:99999'

#: The GitLab numeric id the user authenticates with THIS session — the alias
#: KEY ``gitlab:<id>``. Also NOT a fixture-seeded id: T-LE-S13's headline is
#: that this id never gets its own ``users/`` dir on the dangling-alias error.
GITLAB_AUTH_NUMERIC = 5550000
GITLAB_AUTH_ID = f'gitlab:{GITLAB_AUTH_NUMERIC}'
GITLAB_USERNAME = 'gitlab-dangling-signin'

#: The pre-seeded canonicals the dangling-alias error path must NEVER mutate
#: (AGENTS.md rule 3 / AC-11 isolation) — mirrors the conftest ``fake_users_root``
#: seed.
SEEDED_CANONICALS = ('github:42229769', 'gitlab:7891011')

#: The oh-scheme deep-link the Flutter app passes as the OAuth redirect
#: (AC-F2 — the app opens ``/auth/gitlab/login?redirect=oh://auth/callback``).
REDIRECT = 'oh://auth/callback'


def _seed_dangling_alias_row(identity_aliases_path):
    """Seed ``gitlab:<id> → github:99999`` (a canonical with NO dir) via the store.

    Writes at the path the callback resolves (sibling of ``OPENHANDS_USERS_DIR``
    — PRD §2.4), exactly as the T-LE-S12 sibling does, so
    ``identity_aliases.resolve_canonical`` (the lazy-singleton, rebuilt for this
    test's tmp path) reads the row on lookup and returns the dangling canonical.
    """
    identity_aliases.IdentityAliasStore(identity_aliases_path).link(
        GITLAB_AUTH_ID, DANGLING_CANONICAL
    )


def _configure_gitlab_env(monkeypatch, oauth_state_dir):
    """Stamp the GitLab OAuth env so ``cfg.is_configured()`` passes.

    ``gitlab_oauth`` reads all of its config FRESH per request, so it needs no
    reload — only the three credential vars (gating ``is_configured()``) plus
    ``OPENHANDS_PUBLIC_BASE_URL`` (so ``_login_callback_url`` is absolute) and a
    tmp ``OPENHANDS_OAUTH_STATE_DIR`` (the file-backed CSRF store). The JWT
    secret + HOME + OPENHANDS_USERS_DIR are already installed by the
    ``fake_users_root`` fixture chain. Unlike the T-LE-S12 sibling, this test
    does NOT reload ``github_oauth_user_auth``: the dangling-500 branch (PRD
    §2.3 step 4) returns BEFORE the lazy signer import, so the JWT signer is
    never reached on this path.
    """
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_ID', 'test-gitlab-client-id')
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_SECRET', 'test-gitlab-client-secret')
    monkeypatch.setenv(
        'GITLAB_OAUTH_REDIRECT_URI',
        'https://oh.test.invalid/auth/gitlab/link/callback',
    )
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.test.invalid')
    monkeypatch.setenv('OPENHANDS_OAUTH_STATE_DIR', str(oauth_state_dir))


def _fake_request():
    """Minimal Starlette ``Request`` for the callback's refresh-token minting.

    2026-06-11 fix: ``gitlab_login_callback`` now takes a leading ``request``
    arg (to stamp user-agent / IP on the PocketHands refresh token it mints).
    The callback only reads ``request.headers`` / ``request.client``.
    """
    from starlette.requests import Request

    return Request(
        {
            'type': 'http',
            'method': 'GET',
            'path': '/auth/gitlab/login/callback',
            'headers': [(b'user-agent', b'pytest')],
            'query_string': b'',
            'client': ('127.0.0.1', 12345),
        }
    )


def _drive_login_callback(monkeypatch, mock_gitlab_http):
    """Seed a fresh CSRF state, run the login callback, return the response.

    ``gitlab_oauth._http_client`` is the documented monkeypatch seam; binding it
    to the conftest mock's ``.client`` factory injects the ``httpx.MockTransport``
    so the token-exchange + /user calls hit canned responses. The callback
    signature is ``(code, state)`` — no ``request`` arg.
    """
    monkeypatch.setattr(gitlab_oauth, '_http_client', mock_gitlab_http.client)
    state = 'state-le-s13-fixture'
    oauth_state_store.put(state, REDIRECT, time.time() + 600)
    return asyncio.run(
        gitlab_oauth.gitlab_login_callback(
            _fake_request(), code='fake-code', state=state
        )
    )


def test_gitlab_login_dangling_alias_returns_500(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """Alias ``gitlab:5550000 → github:99999`` (no dir) → 500 identity_alias_dangling.

    The AC-13 core (PRD §1.3): the alias resolves to a canonical whose ``users/``
    dir is gone, so the SIGN-IN PATH user-dir verification (PRD §2.3 step 4)
    returns a JSONResponse 500 with body ``{"error": "identity_alias_dangling"}``
    — NOT a 302 redirect carrying a freshly minted token.
    """
    _seed_dangling_alias_row(identity_aliases_path)
    assert identity_aliases_path.exists()
    # Pre-condition: the dangling target genuinely has no dir on disk.
    assert not (fake_users_root / DANGLING_CANONICAL).exists()

    # Point the mock /api/v4/user at the GitLab id that aliases to the missing
    # canonical.
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'name': 'Dangling GitLab Signin',
        'state': 'active',
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)

    assert resp.status_code == 500
    assert json.loads(resp.body) == {'error': 'identity_alias_dangling'}

    # Explicitly NOT a redirect-with-token: a dangling alias must never mint a
    # JWT (the silent fall-through PRD §1.3 forbids). A JSONResponse carries no
    # ``location`` header at all.
    assert 'location' not in {k.lower() for k in resp.headers}


def test_gitlab_login_dangling_alias_creates_no_user_dir_and_isolates(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """No new dir is created; alias table + seeded canonicals untouched.

    The explicit T-LE-S13 assertion ("NEVER falls through to creating a new
    user as ``gitlab:N``") plus AGENTS.md rule 3 / AC-11 isolation: on the
    dangling-alias error the callback materialises NEITHER the candidate
    (``gitlab:5550000``) NOR the missing target (``github:99999``) dir, the
    SIGN-IN path only READS the alias table (no row written), and the two
    seeded canonicals are byte-for-byte unchanged (no rename / merge
    side-effect on the error path).
    """
    _seed_dangling_alias_row(identity_aliases_path)
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'state': 'active',
    }

    candidate_dir = fake_users_root / GITLAB_AUTH_ID
    dangling_dir = fake_users_root / DANGLING_CANONICAL
    assert not candidate_dir.exists()  # pre-conditions
    assert not dangling_dir.exists()

    # Snapshot every seeded canonical's entries to prove non-interference.
    canonical_before = {
        c: sorted(p.name for p in (fake_users_root / c).iterdir())
        for c in SEEDED_CANONICALS
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)
    assert resp.status_code == 500

    # T-LE-S13 headline: the auth-provider id never gets its own dir — the
    # callback refuses rather than forging a fresh account under ``gitlab:N``
    # (PRD §1.3 / §9 force-yourself-into-a-new-account vector).
    assert not candidate_dir.exists()
    # …and the dangling target is NOT auto-created either (the create-folder
    # branch is reserved for the self-canonical first-sign-in case).
    assert not dangling_dir.exists()

    # The SIGN-IN path is read-only on the alias table — the seeded dangling row
    # is the ONLY row, unchanged (no self-alias / cleanup written on the error).
    store = identity_aliases.IdentityAliasStore(identity_aliases_path)
    row = store.lookup(GITLAB_AUTH_ID)
    assert row is not None
    assert row.provider_id == GITLAB_AUTH_ID
    assert row.canonical == DANGLING_CANONICAL

    # Each seeded canonical's dir contents are byte-for-byte the same set of
    # entries — the dangling-alias error mutates nothing under any user tree.
    for canonical, before in canonical_before.items():
        assert sorted(
            p.name for p in (fake_users_root / canonical).iterdir()
        ) == before

    # Exactly the two seeded dirs exist now — no candidate dir, no dangling-
    # target dir, no ``.orphan-*`` / renamed sibling appeared (AGENTS.md rule 3).
    assert sorted(p.name for p in fake_users_root.iterdir()) == sorted(
        SEEDED_CANONICALS
    )
