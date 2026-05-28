"""T-LE-S9 / AC-2 (GitHub side) — the GitHub login callback resolves the
canonical identity through the alias table before minting the JWT.

PRD §2.2 / §2.3 SIGN-IN PATH (``.ralph/prd.md`` — *Login With Either (GitHub
OR GitLab, with Identity Aliasing)*). T-LE-S8 widened ``_mint_jwt`` to take a
canonical ``sub`` verbatim; T-LE-S9 inserts
``identity_aliases.resolve_canonical(f"github:{numeric_id}")`` between the
GitHub ``/user`` lookup and the mint, so a user who linked GitHub as a
SECONDARY provider (alias row ``github:N → gitlab:M``) signs in and lands back
on their ORIGINAL canonical account — JWT ``sub == "gitlab:M"``, NOT
``github:N`` (the user-facing "login with either" promise, §0 Scenario A/B).

The three tests:

1. ``test_github_callback_resolves_alias_to_canonical_sub`` — with an alias row
   ``github:42229769 → gitlab:7891011`` seeded, the callback mints a JWT whose
   ``sub`` is the canonical ``gitlab:7891011`` while ``auth_provider`` /
   ``auth_provider_id`` still record the GitHub session (PRD §2.2 — the
   informational claims, NEVER used for path construction).
2. ``test_github_callback_self_alias_unchanged`` — with NO alias row, the
   callback mints ``sub == "github:42229769"`` (the implicit self-alias / first
   sign-in case; proves T-LE-S9 is a no-op for the ~all existing GitHub-primary
   users — PRD §2.3 step 3).
3. ``test_github_callback_corrupt_table_returns_503`` — a malformed alias file
   is a HARD 503, NEVER a silent fall-through to canonical = auth-provider-id
   (PRD §1.3 silent-merge landmine).

Drives the callback coroutine directly (the proven happy-path idiom from the
oauth_hardening ``test_state_ttl`` Test 6): env is stamped + the module
``importlib.reload``'d so its import-time constants pick up the test config; the
CSRF state is seeded directly through ``oauth_state_store.put``;
``httpx.AsyncClient`` is monkeypatched to the conftest ``mock_github_http``
transport so the code→token→numeric-id path runs without a live GitHub.
"""
from __future__ import annotations

import asyncio
import html
import re
import time
from urllib.parse import parse_qs, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import httpx  # noqa: E402
import jwt as jwt_lib  # noqa: E402
from starlette.requests import Request  # noqa: E402

from openhands.server.auth import identity_aliases, oauth_state_store  # noqa: E402

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (via the
#: ``fake_openhands_home`` chain) and the value this test verifies the minted
#: JWT's signature against. Defined locally (matching the conftest constant
#: verbatim) rather than imported from conftest — the sibling tests reach
#: shared state through fixtures, not cross-module imports. Obvious non-secret
#: string so a credential grep never matches.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: The ``<provider>:<numeric-id>`` the GitHub session authenticates as — matches
#: the conftest ``mock_github_http`` default ``/user`` id (42229769).
GITHUB_AUTH_ID = 'github:42229769'
#: The canonical the alias row points at — a GitLab-primary user who linked
#: GitHub as a secondary provider (PRD §0 Scenario B).
GITLAB_CANONICAL = 'gitlab:7891011'
#: The oh-scheme deep-link the Flutter app passes as the OAuth redirect.
REDIRECT = 'oh://auth/callback'


def _reload_gh(monkeypatch, oauth_state_dir):
    """Stamp the GitHub OAuth env and reload the module.

    ``github_oauth_user_auth`` reads CLIENT_ID / CLIENT_SECRET / PUBLIC_BASE /
    ALLOWED_LOGINS / JWT_SECRET into module-level constants AT IMPORT, so the
    env must be set BEFORE the reload. JWT_SECRET + HOME + OPENHANDS_USERS_DIR
    are already installed by the ``fake_users_root`` fixture chain; the rest
    are stamped here. ``OPENHANDS_OAUTH_STATE_DIR`` points the file-backed CSRF
    state store at a tmp dir (read fresh on every ``put``/``pop``). Returns the
    reloaded module.
    """
    monkeypatch.setenv('GITHUB_OAUTH_CLIENT_ID', 'test-github-client-id')
    monkeypatch.setenv('GITHUB_OAUTH_CLIENT_SECRET', 'test-github-client-secret')
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.test.invalid')
    monkeypatch.setenv('OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES', 'oh,https')
    monkeypatch.setenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', '')
    monkeypatch.setenv('OPENHANDS_OAUTH_STATE_DIR', str(oauth_state_dir))

    import importlib

    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    return gh


def _install_mock_httpx(monkeypatch, mock_github_http):
    """Bind every ``httpx.AsyncClient(...)`` to the mock transport.

    ``github_callback`` builds its client inline as ``httpx.AsyncClient(
    timeout=10)`` (no injectable factory), so wrap the constructor to inject the
    conftest mock transport (the oauth_hardening ``install_into_httpx`` idiom,
    replicated here because the auth_aliases mock omits it). Isolated from
    Starlette's own sync ``httpx.Client`` — this test drives the coroutine
    directly, not through ``TestClient``.
    """
    real_client = httpx.AsyncClient
    transport = mock_github_http.transport

    def _factory(*args, **kwargs):
        kwargs.setdefault('transport', transport)
        return real_client(*args, **kwargs)

    monkeypatch.setattr(httpx, 'AsyncClient', _factory)


def _fake_request() -> Request:
    """Minimal ASGI ``Request`` for the ``request``-typed callback.

    Fix C (T-OH-S6) added ``request: Request`` to ``github_callback`` to record
    the caller's UA/IP on the minted refresh token; a direct (non-TestClient)
    call must supply one. Only ``.headers`` / ``.client`` are read on the happy
    path.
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


def _drive_callback(gh):
    """Seed a fresh CSRF state, run the callback, return the response."""
    state = 'state-le-s9-fixture'
    oauth_state_store.put(state, REDIRECT, time.time() + 600)
    return asyncio.run(
        gh.github_callback(_fake_request(), code='fake-code', state=state)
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


def test_github_callback_resolves_alias_to_canonical_sub(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_github_http
):
    """Alias ``github:42229769 → gitlab:7891011`` → JWT ``sub == gitlab:7891011``.

    The core "login with either" assertion: signing in via GitHub on a linked
    account resolves to the GitLab-primary canonical, so all the user's existing
    data (keyed on ``sub``) is restored (PRD §0 Scenario B / §2.2).
    """
    # Seed the alias row through the real store at the path the callback
    # resolves (sibling of OPENHANDS_USERS_DIR — PRD §2.4).
    identity_aliases.IdentityAliasStore(identity_aliases_path).link(
        GITHUB_AUTH_ID, GITLAB_CANONICAL
    )
    assert identity_aliases_path.exists()

    gh = _reload_gh(monkeypatch, tmp_path / 'oauth_state')
    _install_mock_httpx(monkeypatch, mock_github_http)

    payload = _decode_minted_jwt(_drive_callback(gh))

    assert payload['sub'] == GITLAB_CANONICAL  # canonical, NOT github:<id>
    # The informational session claims still record the GitHub auth (PRD §2.2).
    assert payload['auth_provider'] == 'github'
    assert payload['auth_provider_id'] == GITHUB_AUTH_ID


def test_github_callback_self_alias_unchanged(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_github_http
):
    """No alias row → JWT ``sub == github:42229769`` (T-LE-S9 is a no-op here).

    Proves the alias hook does not regress the ~all existing GitHub-primary
    users: with no row, ``resolve_canonical`` returns the candidate verbatim
    (the implicit self-alias — PRD §2.3 step 3).
    """
    assert not identity_aliases_path.exists()

    gh = _reload_gh(monkeypatch, tmp_path / 'oauth_state')
    _install_mock_httpx(monkeypatch, mock_github_http)

    payload = _decode_minted_jwt(_drive_callback(gh))

    assert payload['sub'] == GITHUB_AUTH_ID
    assert payload['auth_provider'] == 'github'
    assert payload['auth_provider_id'] == GITHUB_AUTH_ID


def test_github_callback_corrupt_table_returns_503(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_github_http
):
    """Malformed alias file → 503 ``identity_table_unavailable``, never silent.

    PRD §1.3: a corrupt table must HARD-fail rather than fall through to
    canonical = auth-provider-id (which would let a returning aliased user mint
    a fresh account under ``github:<id>`` — the silent-merge landmine).
    """
    identity_aliases_path.write_text('{not valid json', encoding='utf-8')

    gh = _reload_gh(monkeypatch, tmp_path / 'oauth_state')
    _install_mock_httpx(monkeypatch, mock_github_http)

    resp = _drive_callback(gh)

    assert resp.status_code == 503
    import json

    assert json.loads(bytes(resp.body)) == {'error': 'identity_table_unavailable'}
