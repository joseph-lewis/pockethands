"""T-LE-S12 / AC-2 (GitLab side) — an aliased GitLab sign-in lands back on the
ORIGINAL canonical account and never materialises a fresh candidate dir.

PRD §2.2 / §2.3 SIGN-IN PATH (``.ralph/prd.md`` — *Login With Either (GitHub OR
GitLab, with Identity Aliasing)*). T-LE-S10 added ``/auth/gitlab/login`` +
``/auth/gitlab/login/callback`` and wired ``identity_aliases.resolve_canonical``
into the callback; T-LE-S11 covered the brand-new-user (self-canonical) branch.
This is the COMPLEMENTARY aliased branch (PRD §0 Scenario A step 5 — the
user-facing "login with either" promise):

> Taps "Sign in with GitLab" → OAuth → server looks up ``gitlab:<id>`` in alias
> table → finds canonical ``github:<id>`` → mints JWT with ``sub = github:<id>``
> (the ORIGINAL canonical sub) → loads ALL their existing data. User is back in
> their account.

With an alias row ``gitlab:<id> → github:<canonical>`` seeded and the canonical
dir already on disk (the GitHub-primary user who linked GitLab as a SECONDARY
provider), ``resolve_canonical("gitlab:<id>")`` returns the GitHub canonical,
the callback's user-dir verification (PRD §2.3 step 4) sees the canonical dir
already exists (so it neither re-creates it nor takes the dangling-alias 500
branch), and ``_mint_jwt`` stamps ``sub == github:<canonical>`` with the GitLab
session recorded only in the informational ``auth_provider`` /
``auth_provider_id`` claims (PRD §2.2 — NEVER used for path construction).

The two tests:

1. ``test_gitlab_aliased_signin_resolves_to_canonical_sub`` — the AC-2 core:
   seed ``gitlab:5550000 → github:42229769``, drive the callback, assert
   ``sub == "github:42229769"`` while ``auth_provider == "gitlab"`` +
   ``auth_provider_id == "gitlab:5550000"`` still record the GitLab session.
2. ``test_gitlab_aliased_signin_creates_no_candidate_dir_and_isolates`` — the
   explicit "does NOT create ``~/.openhands/users/gitlab:<id>/``" assertion of
   T-LE-S12, plus the AGENTS.md rule 3 / AC-11 isolation invariants: no new dir
   appears for the candidate, the alias table is unchanged (the SIGN-IN path
   only READS — it never writes a row), and the canonical's PRE-EXISTING
   directory contents are untouched (no merge / rename side-effect). Since the
   2026-06-11 fix the sign-in DOES write a ``refresh_tokens.json`` (+ lock) under
   the canonical dir — the PocketHands refresh token that keeps GitLab users from
   being bounced to "session expired" — so the isolation assertion allows exactly
   those two new artifacts and nothing else.

Drive idiom mirrors ``test_gitlab_login_first_signin`` (the T-LE-S11 sibling):
the GitLab login callback reads its config FRESH per request so it needs no
reload; only ``github_oauth_user_auth`` is reloaded so the lazy-imported JWT
signer picks up the fixture's test secret. The CSRF ``state`` is seeded directly
through ``oauth_state_store.put``; ``gitlab_oauth._http_client`` is monkeypatched
to the conftest ``mock_gitlab_http`` transport so the code→token→numeric-id path
runs without a live GitLab. The alias row is seeded through the real
``IdentityAliasStore`` at the path the callback resolves (sibling of
``OPENHANDS_USERS_DIR`` — PRD §2.4), exactly as the T-LE-S9 GitHub-side test does.
"""
from __future__ import annotations

import asyncio
import html
import importlib
import re
import sys
import time
import types
from urllib.parse import parse_qs, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import jwt as jwt_lib  # noqa: E402


def _ensure_upstream_user_auth_stubs() -> None:
    """Complete the upstream ``user_auth`` stubs the GitHub signer needs at import.

    The conftest's ``_install_user_auth_stub`` provides
    ``openhands.app_server.user_auth.user_auth.{UserAuth, get_user_auth}`` — enough
    for ``gitlab_oauth`` to import — but ``github_oauth_user_auth`` (lazy-imported
    by ``gitlab_login_callback`` as the single JWT signer, and reloaded here for a
    fresh ``JWT_SECRET``) ALSO needs ``user_auth.AuthType`` (its
    ``GitHubOAuthUserAuth.get_auth_type`` returns ``AuthType.BEARER``) and the
    ``default_user_auth.DefaultUserAuth`` base class. The real modules ship in the
    OpenHands container; under the isolated unit-test tree we inject minimal,
    subclass-able stand-ins so the signer module body executes. Idempotent — safe
    across the ``importlib.reload`` in :func:`_configure_gitlab_env`. Scoped to
    this test module rather than the shared conftest to keep the change a single
    new file (mirrors the T-LE-S11 sibling).
    """
    ua_name = 'openhands.app_server.user_auth.user_auth'
    ua_mod = sys.modules.get(ua_name)
    if ua_mod is not None and not hasattr(ua_mod, 'AuthType'):
        class AuthType:  # minimal stand-in — only ``.BEARER`` is referenced.
            BEARER = 'bearer'

        ua_mod.AuthType = AuthType  # type: ignore[attr-defined]

    dua_name = 'openhands.app_server.user_auth.default_user_auth'
    if dua_name not in sys.modules:
        dua_mod = types.ModuleType(dua_name)

        class DefaultUserAuth:  # subclassed by GitHubOAuthUserAuth; never built.
            pass

        dua_mod.DefaultUserAuth = DefaultUserAuth  # type: ignore[attr-defined]
        sys.modules[dua_name] = dua_mod
        parent = sys.modules.get('openhands.app_server.user_auth')
        if parent is not None:
            parent.default_user_auth = dua_mod  # type: ignore[attr-defined]


_ensure_upstream_user_auth_stubs()

from openhands.server.auth import (  # noqa: E402
    gitlab_oauth,
    identity_aliases,
    oauth_state_store,
)

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (via the
#: ``fake_users_root`` → ``fake_openhands_home`` chain) and the value the minted
#: JWT's signature is verified against. Matches the conftest constant verbatim;
#: an obvious non-secret string so a credential grep never matches.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: The GitHub-primary canonical the alias points at — pre-seeded by the
#: ``fake_users_root`` fixture (so the callback's user-dir verification finds it
#: already on disk and takes NEITHER the create-folder nor the dangling-500
#: branch). PRD §0 Scenario A: the user signed up with GitHub first, then linked
#: GitLab as a secondary provider.
GITHUB_CANONICAL = 'github:42229769'

#: The GitLab numeric id the user authenticates with THIS session — the alias
#: KEY ``gitlab:<id>``. Deliberately NOT one of the fixture-seeded ids
#: (``github:42229769`` / ``gitlab:7891011``): this id has no ``users/`` dir of
#: its own, which is precisely what T-LE-S12 asserts stays true after sign-in.
GITLAB_AUTH_NUMERIC = 5550000
GITLAB_AUTH_ID = f'gitlab:{GITLAB_AUTH_NUMERIC}'
GITLAB_USERNAME = 'gitlab-linked-secondary'

#: The pre-seeded canonicals the aliased-signin path must NEVER mutate (AGENTS.md
#: rule 3 / AC-11 isolation) — mirrors the conftest ``fake_users_root`` seed.
SEEDED_CANONICALS = ('github:42229769', 'gitlab:7891011')

#: The oh-scheme deep-link the Flutter app passes as the OAuth redirect
#: (AC-F2 — the app opens ``/auth/gitlab/login?redirect=oh://auth/callback``).
REDIRECT = 'oh://auth/callback'


def _seed_alias_row(identity_aliases_path):
    """Seed ``gitlab:<id> → github:<canonical>`` through the real store.

    Writes at the path the callback resolves (sibling of ``OPENHANDS_USERS_DIR``
    — PRD §2.4), exactly as the T-LE-S9 GitHub-side test does, so
    ``identity_aliases.resolve_canonical`` (the lazy-singleton, rebuilt for this
    test's tmp path) reads the row on lookup.
    """
    identity_aliases.IdentityAliasStore(identity_aliases_path).link(
        GITLAB_AUTH_ID, GITHUB_CANONICAL
    )


def _configure_gitlab_env(monkeypatch, oauth_state_dir):
    """Stamp the GitLab OAuth env so ``cfg.is_configured()`` passes + reload signer.

    ``gitlab_oauth`` reads all of its config FRESH per request, so it needs no
    reload — only the three credential vars (gating ``is_configured()``) plus
    ``OPENHANDS_PUBLIC_BASE_URL`` (so ``_login_callback_url`` is absolute) and a
    tmp ``OPENHANDS_OAUTH_STATE_DIR`` (the file-backed CSRF store). The JWT
    secret + HOME + OPENHANDS_USERS_DIR are already installed by the
    ``fake_users_root`` fixture chain. ``github_oauth_user_auth`` IS reloaded:
    its ``JWT_SECRET`` is an import-time constant and ``gitlab_login_callback``
    lazy-imports that module as the single JWT signer, so the reload guarantees
    it minted with the fixture secret regardless of suite import order.
    """
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_ID', 'test-gitlab-client-id')
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_SECRET', 'test-gitlab-client-secret')
    monkeypatch.setenv(
        'GITLAB_OAUTH_REDIRECT_URI',
        'https://oh.test.invalid/auth/gitlab/link/callback',
    )
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.test.invalid')
    monkeypatch.setenv('OPENHANDS_OAUTH_STATE_DIR', str(oauth_state_dir))

    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)


def _fake_request():
    """Build a minimal Starlette ``Request`` for the callback's RT minting.

    2026-06-11 fix: ``gitlab_login_callback`` now takes a ``request`` arg so it
    can record the user-agent / IP on the PocketHands refresh token it mints
    (mirroring the GitHub callback). A bare ASGI ``http`` scope suffices — the
    callback only reads ``request.headers`` and ``request.client``.
    """
    from starlette.requests import Request

    scope = {
        'type': 'http',
        'method': 'GET',
        'path': '/auth/gitlab/login/callback',
        'headers': [(b'user-agent', b'pytest')],
        'query_string': b'',
        'client': ('127.0.0.1', 12345),
    }
    return Request(scope)


def _drive_login_callback(monkeypatch, mock_gitlab_http):
    """Seed a fresh CSRF state, run the login callback, return the response.

    ``gitlab_oauth._http_client`` is the documented monkeypatch seam; binding it
    to the conftest mock's ``.client`` factory injects the ``httpx.MockTransport``
    so the token-exchange + /user calls hit canned responses. The callback
    signature is ``(code, state)`` — no ``request`` arg.
    """
    monkeypatch.setattr(gitlab_oauth, '_http_client', mock_gitlab_http.client)
    state = 'state-le-s12-fixture'
    oauth_state_store.put(state, REDIRECT, time.time() + 600)
    return asyncio.run(
        gitlab_oauth.gitlab_login_callback(
            _fake_request(), code='fake-code', state=state
        )
    )


#: Match the ``<meta http-equiv="refresh" content="0;url=…">`` deeplink in the
#: OAuth-success interstitial body (the source-of-truth deeplink trigger).
_META_REFRESH_RE = re.compile(
    r'<meta\s+http-equiv="refresh"\s+content="0;url=([^"]+)"'
)


def _decode_minted_jwt(resp):
    """Extract + decode the ``token=`` JWT from the 200 OAuth-success interstitial.

    The login callbacks render a **200 HTML interstitial** (the 2026-05-28
    orphaned-tab fix, commit 6f7a275) instead of the old ``302 → oh://…`` — the
    deeplink that used to be the ``Location`` header now lives in the page's
    ``<meta http-equiv="refresh">`` (HTML-attr-escaped, so ``&`` → ``&amp;``; a
    browser decodes it before navigating). Parse it exactly as the shipped
    ``oauth_hardening/test_success_interstitial`` suite does.
    """
    assert resp.status_code == 200, getattr(resp, 'body', resp)
    body = bytes(resp.body).decode()
    match = _META_REFRESH_RE.search(body)
    assert match, f'meta-refresh deeplink missing in interstitial:\n{body[:500]}'
    deeplink = html.unescape(match.group(1))
    token = parse_qs(urlparse(deeplink).query)['token'][0]
    return jwt_lib.decode(token, TEST_JWT_SECRET, algorithms=['HS256'])


def test_gitlab_aliased_signin_resolves_to_canonical_sub(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """Alias ``gitlab:5550000 → github:42229769`` → JWT ``sub == github:42229769``.

    The core "login with either" assertion (PRD §0 Scenario A step 5 / §2.2):
    signing in via GitLab on a linked account resolves to the GitHub-primary
    canonical, so all the user's existing data (keyed on ``sub``) is restored,
    while the informational session claims still record the GitLab auth.
    """
    _seed_alias_row(identity_aliases_path)
    assert identity_aliases_path.exists()

    # Point the mock /api/v4/user at the secondary GitLab id.
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'name': 'Linked GitLab Secondary',
        'state': 'active',
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    payload = _decode_minted_jwt(_drive_login_callback(monkeypatch, mock_gitlab_http))

    assert payload['sub'] == GITHUB_CANONICAL  # canonical, NOT gitlab:<id>
    # The informational session claims still record THIS session's GitLab auth
    # (PRD §2.2 — never used for path construction / authorization).
    assert payload['auth_provider'] == 'gitlab'
    assert payload['auth_provider_id'] == GITLAB_AUTH_ID
    assert payload['login'] == GITLAB_USERNAME


def test_gitlab_aliased_signin_creates_no_candidate_dir_and_isolates(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """No ``users/gitlab:<id>/`` is created; alias table + canonical untouched.

    The explicit T-LE-S12 assertion ("does NOT create
    ``~/.openhands/users/gitlab:N/``") plus AGENTS.md rule 3 / AC-11 isolation:
    the SIGN-IN path only READS the alias table (it never writes a row), no new
    candidate dir appears, and the canonical's directory contents are byte-for-
    byte unchanged (no merge / rename side-effect on a plain sign-in).
    """
    _seed_alias_row(identity_aliases_path)
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_AUTH_NUMERIC,
        'username': GITLAB_USERNAME,
        'state': 'active',
    }

    candidate_dir = fake_users_root / GITLAB_AUTH_ID
    assert not candidate_dir.exists()  # pre-condition

    # Snapshot the seeded canonical's entries so we can prove non-interference.
    canonical_dir = fake_users_root / GITHUB_CANONICAL
    canonical_before = sorted(p.name for p in canonical_dir.iterdir())

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)
    assert resp.status_code == 200  # 200 OAuth-success interstitial (commit 6f7a275)

    # T-LE-S12 headline: the candidate id never gets its own user dir — the
    # aliased user lives entirely under the canonical (PRD §2.3 step 4: the
    # canonical dir already exists, so the create-folder branch is NOT taken).
    assert not candidate_dir.exists()

    # The SIGN-IN path is read-only on the alias table — the seeded row is the
    # ONLY row, unchanged (no self-alias / duplicate written on sign-in).
    store = identity_aliases.IdentityAliasStore(identity_aliases_path)
    row = store.lookup(GITLAB_AUTH_ID)
    assert row is not None
    assert row.provider_id == GITLAB_AUTH_ID
    assert row.canonical == GITHUB_CANONICAL
    assert [r.provider_id for r in store.all_for_canonical(GITHUB_CANONICAL)] == [
        GITLAB_AUTH_ID
    ]

    # The canonical's PRE-EXISTING entries are byte-for-byte untouched — a plain
    # sign-in performs no merge / rename / data side-effect (isolation invariant).
    # The ONLY new artifacts allowed are the refresh-token store + its lock
    # sidecar: since the 2026-06-11 fix the GitLab sign-in mints a PocketHands
    # refresh token under the CANONICAL user dir (so the Flutter RefreshService
    # can renew silently and the user is never bounced to "session expired"),
    # exactly as the GitHub sign-in already did. Subtract those, then assert the
    # rest is identical to the seeded snapshot.
    canonical_after = sorted(p.name for p in canonical_dir.iterdir())
    refresh_artifacts = {'refresh_tokens.json', 'refresh_tokens.json.lock'}
    assert [n for n in canonical_after if n not in refresh_artifacts] == (
        canonical_before
    )
    # And the new artifacts that DID appear are only the refresh-token ones.
    assert set(canonical_after) - set(canonical_before) <= refresh_artifacts

    # Exactly the two seeded dirs exist now — no candidate dir, no ``.orphan-*``
    # / renamed sibling appeared (AGENTS.md rule 3).
    assert sorted(p.name for p in fake_users_root.iterdir()) == sorted(
        SEEDED_CANONICALS
    )
