"""T-LE-S14 / AC-12 (GitLab login-callback side) — a CORRUPT alias table is a
hard **503**, never a silent fall-through to ``canonical = auth-provider-id``.

PRD §1.3 failure-mode contract + §2.3 SIGN-IN PATH step 3 (``.ralph/prd.md`` —
*Login With Either (GitHub OR GitLab, with Identity Aliasing)*):

> **Alias table corrupted / unparseable** → JWT mint returns **503** with
> ``{"error": "identity_table_unavailable"}``. NEVER fall through to "treat the
> auth as canonical" — that's the silent-merge landmine. The user sees a
> sign-in error; ops on the server-side restore from
> ``identity_aliases.json.bak.<timestamp>``.

T-LE-S6 (``test_identity_alias_corruption.py``) already pins the STORAGE-layer
contract — ``IdentityAliasStore.lookup`` / ``resolve_canonical`` raise
``IdentityAliasCorruptedError`` on malformed content rather than returning an
empty table. This test pins the next layer up: the GitLab PRIMARY sign-in
CALLBACK (``gitlab_login_callback``, wired in T-LE-S10) must TRANSLATE that
exception into an HTTP 503 ``identity_table_unavailable`` JSONResponse and take
NEITHER the mint path NOR the create-folder branch — so no ``gitlab:<id>`` dir
is materialised, no JWT is minted under the auth-provider id (the PRD §1.3
silent-merge landmine is closed), and the (already-corrupt) alias file is left
exactly as it was on disk (the SIGN-IN path only READS it).

Structurally the corruption branch (``gitlab_oauth.py`` §2.3 step 3) returns
EVEN EARLIER than the dangling branch the T-LE-S13 sibling exercises: the
``resolve_canonical`` call is wrapped in a ``try/except
IdentityAliasCorruptedError`` that returns the 503 BEFORE the user-dir
verification AND BEFORE the lazy ``github_oauth_user_auth`` import + ``_mint_jwt``
call. So — like the dangling test — this path never touches the JWT signer: no
reload, no upstream ``default_user_auth`` / ``AuthType`` stub needed.

The drive idiom mirrors ``test_login_dangling_alias`` (the T-LE-S13 sibling):
the CSRF ``state`` is seeded directly through ``oauth_state_store.put``;
``gitlab_oauth._http_client`` is monkeypatched to the conftest ``mock_gitlab_http``
transport so the code→token→numeric-id path runs without a live GitLab. The
ONLY difference is the seed: instead of a well-formed dangling row written
through the real store, the global ``identity_aliases.json`` is written with
malformed bytes directly (the same ``write_text`` idiom the T-LE-S6 storage
tests use — the store has no API to PERSIST corruption, by design), so the
callback's ``resolve_canonical`` read raises ``IdentityAliasCorruptedError`` and
the 503 branch fires.

The two tests:

1. ``test_gitlab_login_corrupted_aliases_returns_503`` — the AC-12 core,
   parametrised over the malformed-file shapes the store guards (invalid JSON,
   a non-object root, an ``aliases`` value that is not an object): each drives
   ``gitlab_login_callback`` to a JSONResponse 503 whose body is exactly
   ``{"error": "identity_table_unavailable"}`` (NOT a 302 redirect with a
   token).
2. ``test_gitlab_login_corrupted_aliases_no_side_effects_and_isolates`` — the
   explicit "NEVER falls through to mint / create a user dir" assertion plus the
   AGENTS.md rule 3 / AC-11 isolation invariants: on the corruption error the
   callback materialises NO ``gitlab:<id>`` dir, the corrupt alias file is left
   byte-for-byte unchanged (the SIGN-IN path never writes — not even a
   "repair"), and the two seeded canonicals are untouched (no rename / merge
   side-effect on the error path).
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
    oauth_state_store,
)

#: The GitLab numeric id the user authenticates with THIS session. DELIBERATELY
#: not a fixture-seeded id (``github:42229769`` / ``gitlab:7891011``): on the
#: corruption path the candidate's identity is irrelevant — the table read fails
#: BEFORE the candidate is ever resolved to a canonical — and the headline
#: assertion is that this id never gets its own ``users/`` dir.
GITLAB_AUTH_NUMERIC = 5550000
GITLAB_AUTH_ID = f'gitlab:{GITLAB_AUTH_NUMERIC}'
GITLAB_USERNAME = 'gitlab-corrupt-signin'

#: The pre-seeded canonicals the corruption error path must NEVER mutate
#: (AGENTS.md rule 3 / AC-11 isolation) — mirrors the conftest ``fake_users_root``
#: seed.
SEEDED_CANONICALS = ('github:42229769', 'gitlab:7891011')

#: The oh-scheme deep-link the Flutter app passes as the OAuth redirect
#: (AC-F2 — the app opens ``/auth/gitlab/login?redirect=oh://auth/callback``).
REDIRECT = 'oh://auth/callback'

#: Malformed ``identity_aliases.json`` payloads — one per branch the store's
#: read path guards (``_read_fd`` in ``identity_aliases.py``): invalid JSON, a
#: non-object root, and an ``aliases`` value that is not an object. Each must
#: surface at the callback as the SAME 503 ``identity_table_unavailable`` (the
#: callback does not discriminate between corruption shapes — any unreadable
#: table is a hard sign-in failure, PRD §1.3).
MALFORMED_PAYLOADS = {
    'broken_json': '{not valid json',
    'non_object_root': '[1, 2, 3]',
    'aliases_not_object': '{"version": 1, "aliases": ["not", "an", "object"]}',
}


def _configure_gitlab_env(monkeypatch, oauth_state_dir):
    """Stamp the GitLab OAuth env so ``cfg.is_configured()`` passes.

    Identical to the T-LE-S13 sibling: ``gitlab_oauth`` reads its config FRESH
    per request, so it needs no reload — only the three credential vars (gating
    ``is_configured()``) plus ``OPENHANDS_PUBLIC_BASE_URL`` (so the callback URL
    is absolute) and a tmp ``OPENHANDS_OAUTH_STATE_DIR`` (the file-backed CSRF
    store). The JWT secret + HOME + OPENHANDS_USERS_DIR are already installed by
    the ``fake_users_root`` fixture chain. The corruption-503 branch returns
    BEFORE the lazy ``github_oauth_user_auth`` signer import, so — like the
    dangling test — no signer reload is needed.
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
    state = 'state-le-s14-fixture'
    oauth_state_store.put(state, REDIRECT, time.time() + 600)
    return asyncio.run(
        gitlab_oauth.gitlab_login_callback(
            _fake_request(), code='fake-code', state=state
        )
    )


@pytest.mark.parametrize(
    'malformed', MALFORMED_PAYLOADS.values(), ids=list(MALFORMED_PAYLOADS)
)
def test_gitlab_login_corrupted_aliases_returns_503(
    malformed,
    monkeypatch,
    tmp_path,
    fake_users_root,
    identity_aliases_path,
    mock_gitlab_http,
):
    """A malformed ``identity_aliases.json`` → 503 identity_table_unavailable.

    The AC-12 core (PRD §1.3): the alias table read raises
    ``IdentityAliasCorruptedError``, which the callback translates into a
    JSONResponse 503 with body ``{"error": "identity_table_unavailable"}`` — NOT
    a 302 redirect carrying a freshly minted token (the silent fall-through to
    ``canonical = auth-provider-id`` PRD §1.3 forbids). Parametrised over the
    malformed shapes the store's read path guards so the callback boundary is
    proven to reject ALL of them identically.
    """
    identity_aliases_path.write_text(malformed, encoding='utf-8')

    # The candidate id is irrelevant on the corruption path (the read fails
    # before resolution) — point the mock /api/v4/user at a non-seeded id so the
    # token→numeric-id path runs to the point the alias read fires.
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'name': 'Corrupt GitLab Signin',
        'state': 'active',
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)

    assert resp.status_code == 503
    assert json.loads(resp.body) == {'error': 'identity_table_unavailable'}

    # Explicitly NOT a redirect-with-token: a corrupt table must never mint a
    # JWT (the silent fall-through PRD §1.3 forbids). A JSONResponse carries no
    # ``location`` header at all.
    assert 'location' not in {k.lower() for k in resp.headers}


def test_gitlab_login_corrupted_aliases_no_side_effects_and_isolates(
    monkeypatch,
    tmp_path,
    fake_users_root,
    identity_aliases_path,
    mock_gitlab_http,
):
    """No dir created; corrupt file + seeded canonicals left byte-for-byte.

    The explicit T-LE-S14 assertion ("NEVER falls through to mint / create a
    user as ``gitlab:N``") plus AGENTS.md rule 3 / AC-11 isolation: on the
    corruption error the callback materialises NO ``gitlab:5550000`` dir, the
    SIGN-IN path only READS the alias table (the already-corrupt file is left
    EXACTLY as written — not even a defensive "repair" to an empty table), and
    the two seeded canonicals are byte-for-byte unchanged (no rename / merge
    side-effect on the error path).
    """
    malformed = MALFORMED_PAYLOADS['broken_json']
    identity_aliases_path.write_text(malformed, encoding='utf-8')
    corrupt_bytes_before = identity_aliases_path.read_bytes()

    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'state': 'active',
    }

    candidate_dir = fake_users_root / GITLAB_AUTH_ID
    assert not candidate_dir.exists()  # pre-condition

    # Snapshot every seeded canonical's entries to prove non-interference.
    canonical_before = {
        c: sorted(p.name for p in (fake_users_root / c).iterdir())
        for c in SEEDED_CANONICALS
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)
    assert resp.status_code == 503

    # T-LE-S14 headline: the auth-provider id never gets its own dir — the
    # callback refuses rather than forging a fresh account under ``gitlab:N``
    # (PRD §1.3 silent-merge landmine).
    assert not candidate_dir.exists()

    # The SIGN-IN path is read-only on the alias table — the corrupt file is
    # left exactly as written (no "repair" to an empty table, which WOULD be the
    # silent fall-through PRD §1.3 forbids).
    assert identity_aliases_path.read_bytes() == corrupt_bytes_before

    # Each seeded canonical's dir contents are byte-for-byte the same set of
    # entries — the corruption error mutates nothing under any user tree.
    for canonical, before in canonical_before.items():
        assert sorted(
            p.name for p in (fake_users_root / canonical).iterdir()
        ) == before

    # Exactly the two seeded dirs exist now — no candidate dir, no ``.orphan-*``
    # / renamed sibling appeared (AGENTS.md rule 3).
    assert sorted(p.name for p in fake_users_root.iterdir()) == sorted(
        SEEDED_CANONICALS
    )
