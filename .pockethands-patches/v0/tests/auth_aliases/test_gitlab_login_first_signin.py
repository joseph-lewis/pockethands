"""T-LE-S11 / AC-3 — first-ever GitLab sign-in materialises the user dir and
mints a self-canonical JWT.

PRD §2.3 SIGN-IN PATH (``.ralph/prd.md`` — *Login With Either (GitHub OR
GitLab, with Identity Aliasing)*). T-LE-S10 added ``/auth/gitlab/login`` +
``/auth/gitlab/login/callback`` to ``gitlab_oauth.py``; this is the first test
of the brand-new-user branch of that callback (PRD §0 Scenario B step 1, AC-3):

> First-ever sign-in via GitLab (no alias row exists) → JWT ``sub: "gitlab:<id>"``
> and ``~/.openhands/users/gitlab:<id>/`` folder is created. Symmetric to
> today's GitHub behaviour.

With NO alias row and NO pre-existing ``~/.openhands/users/gitlab:<id>/`` dir,
``identity_aliases.resolve_canonical("gitlab:<id>")`` returns the candidate
verbatim (the implicit self-alias — PRD §2.3 step 3, the table stores only
NON-identity mappings), the callback's user-dir verification (PRD §2.3 step 4)
takes the ``canonical == candidate`` branch and creates the folder, and
``_mint_jwt`` stamps ``sub == "gitlab:<id>"`` with the informational
``auth_provider`` / ``auth_provider_id`` GitLab session claims (PRD §2.2).

The two tests:

1. ``test_gitlab_first_signin_creates_dir_and_self_canonical_sub`` — the AC-3
   assertion: pre-condition the dir is absent, drive the callback, assert
   ``sub == "gitlab:<new-id>"`` + ``auth_provider == "gitlab"`` + the user dir
   now exists (mode 0700).
2. ``test_gitlab_first_signin_writes_no_alias_row_and_isolates_others`` — the
   implicit-self-alias invariant + AGENTS.md rule 3 isolation: first sign-in
   writes NO ``identity_aliases.json`` row and touches neither pre-seeded
   canonical's directory (``github:42229769`` / ``gitlab:7891011``).

Drive idiom (mirrors ``test_github_callback_with_alias._drive_callback``): the
GitLab login callback reads its config FRESH per request (no import-time
constants), so — unlike the GitHub module — ``gitlab_oauth`` needs no reload;
only ``github_oauth_user_auth`` is reloaded so its import-time ``JWT_SECRET``
constant (the lazy-imported signer ``gitlab_login_callback`` reuses) picks up
the fixture's test secret. The CSRF ``state`` is seeded directly through
``oauth_state_store.put``; ``gitlab_oauth._http_client`` is monkeypatched to the
conftest ``mock_gitlab_http`` transport so the code→token→numeric-id path runs
without a live GitLab.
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
    across the ``importlib.reload`` in :func:`_configure_gitlab_env` (which
    re-runs those imports each call). Scoped to this test module rather than the
    shared conftest to keep the T-LE-S11 change a single new file.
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

from openhands.server.auth import gitlab_oauth, oauth_state_store  # noqa: E402

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (via the
#: ``fake_users_root`` → ``fake_openhands_home`` chain) and the value the minted
#: JWT's signature is verified against. Matches the conftest constant verbatim;
#: an obvious non-secret string so a credential grep never matches.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: A GitLab numeric id with NO pre-seeded ``users/gitlab:<id>/`` dir in the
#: ``fake_users_root`` fixture (which seeds only ``github:42229769`` /
#: ``gitlab:7891011``). This is the brand-new user of PRD §0 Scenario B.
NEW_GITLAB_ID = 9999999
NEW_GITLAB_CANDIDATE = f'gitlab:{NEW_GITLAB_ID}'
NEW_GITLAB_USERNAME = 'brand-new-gitlab-user'

#: The pre-seeded canonicals the first-signin path must NEVER touch (AGENTS.md
#: rule 3 / AC-11 isolation) — mirrors the conftest ``fake_users_root`` seed.
SEEDED_CANONICALS = ('github:42229769', 'gitlab:7891011')

#: The oh-scheme deep-link the Flutter app passes as the OAuth redirect
#: (AC-F2 — the app opens ``/auth/gitlab/login?redirect=oh://auth/callback``).
REDIRECT = 'oh://auth/callback'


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

    2026-06-11 fix: ``gitlab_login_callback`` now takes a ``request`` arg (to
    record the user-agent / IP on the PocketHands refresh token it mints, just
    like the GitHub callback). A bare ASGI ``http`` scope with an empty client
    + headers is enough — the callback only reads ``request.headers`` and
    ``request.client``.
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
    """Seed a fresh CSRF state, run the login callback, return the 200 response.

    ``gitlab_oauth._http_client`` is the documented monkeypatch seam (its
    docstring points tests at it); binding it to the conftest mock's ``.client``
    factory injects the ``httpx.MockTransport`` so the token-exchange + /user
    calls hit canned responses.
    """
    monkeypatch.setattr(gitlab_oauth, '_http_client', mock_gitlab_http.client)
    state = 'state-le-s11-fixture'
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


def _deeplink_params(resp):
    """Return the parsed query params of the success-interstitial deeplink."""
    assert resp.status_code == 200, getattr(resp, 'body', resp)
    body = bytes(resp.body).decode()
    match = _META_REFRESH_RE.search(body)
    assert match, f'meta-refresh deeplink missing in interstitial:\n{body[:500]}'
    deeplink = html.unescape(match.group(1))
    return parse_qs(urlparse(deeplink).query)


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


def test_gitlab_first_signin_creates_dir_and_self_canonical_sub(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """No alias row + no user dir → dir created, JWT ``sub == gitlab:<new-id>``.

    The AC-3 / PRD §0 Scenario B step 1 core: a brand-new GitLab user signs in,
    the callback materialises ``~/.openhands/users/gitlab:<id>/`` and mints a
    JWT whose ``sub`` is the self-canonical ``gitlab:<id>`` (NOT remapped — no
    alias row exists), with the GitLab session recorded in the informational
    ``auth_provider`` / ``auth_provider_id`` claims (PRD §2.2).
    """
    # The new GitLab user has no alias table at all (first sign-in, no link).
    assert not identity_aliases_path.exists()
    new_user_dir = fake_users_root / NEW_GITLAB_CANDIDATE
    assert not new_user_dir.exists()  # pre-condition: brand-new user

    # Point the mock /api/v4/user at the brand-new numeric id.
    mock_gitlab_http.userinfo_response_body = {
        'id': NEW_GITLAB_ID,
        'username': NEW_GITLAB_USERNAME,
        'name': 'Brand New GitLab User',
        'state': 'active',
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    payload = _decode_minted_jwt(_drive_login_callback(monkeypatch, mock_gitlab_http))

    assert payload['sub'] == NEW_GITLAB_CANDIDATE  # self-canonical, no remap
    assert payload['auth_provider'] == 'gitlab'
    assert payload['auth_provider_id'] == NEW_GITLAB_CANDIDATE
    assert payload['login'] == NEW_GITLAB_USERNAME

    # The callback materialised the user dir (PRD §2.3 step 4 "create the folder").
    assert new_user_dir.is_dir()
    # Created 0o700 (the callback's ``mkdir(..., mode=0o700)``); mask the type
    # bits and compare the perm bits to stay umask-independent.
    assert (new_user_dir.stat().st_mode & 0o777) == 0o700


def test_gitlab_first_signin_mints_refresh_token(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """2026-06-11 fix — the GitLab primary sign-in now mints a refresh token.

    Regression guard for the "GitLab users get signed out every 30 days" bug:
    the login deeplink MUST carry ``&refresh=<rt>`` (it previously carried only
    ``?token=``), and that refresh token MUST be a real, rotatable PocketHands
    refresh token keyed to the CANONICAL user id — i.e. it verifies AND it can
    drive ``/auth/github/refresh`` (provider-agnostic since the same fix). This
    is what lets the Flutter background ``RefreshService`` renew silently so the
    user never sees the sign-in screen again.
    """
    from openhands.server.auth import refresh_tokens

    mock_gitlab_http.userinfo_response_body = {
        'id': NEW_GITLAB_ID,
        'username': NEW_GITLAB_USERNAME,
        'state': 'active',
    }
    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    params = _deeplink_params(_drive_login_callback(monkeypatch, mock_gitlab_http))

    # The deeplink carries BOTH the access JWT and a refresh token now.
    assert params.get('token'), 'access JWT missing from deeplink'
    refresh_values = params.get('refresh')
    assert refresh_values and refresh_values[0], (
        'GitLab sign-in did not mint a refresh token — this is the exact bug '
        'that bounced GitLab users to "session expired" every 30 days'
    )
    refresh_wire = refresh_values[0]

    # It is a real refresh token, keyed to the canonical (self) user id.
    verified = refresh_tokens.verify(refresh_wire)
    assert verified is not None, 'minted refresh token does not verify'
    user_id, _entry = verified
    assert user_id == NEW_GITLAB_CANDIDATE  # canonical == candidate (first sign-in)


def test_gitlab_first_signin_writes_no_alias_row_and_isolates_others(
    monkeypatch, tmp_path, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """First sign-in writes NO alias row + leaves the seeded canonicals untouched.

    PRD §2.3 step 3: the alias table stores ONLY non-identity mappings — a first
    sign-in is an *implicit* self-alias, never a persisted row. AGENTS.md rule 3
    / AC-11: the new ``gitlab:<id>`` user's sign-in must not create, rename, or
    otherwise touch either pre-seeded canonical's directory.
    """
    mock_gitlab_http.userinfo_response_body = {
        'id': NEW_GITLAB_ID,
        'username': NEW_GITLAB_USERNAME,
        'state': 'active',
    }
    # Snapshot the seeded dirs' identities so we can prove non-interference.
    seeded_before = {
        canonical: sorted(
            p.name for p in (fake_users_root / canonical).iterdir()
        )
        for canonical in SEEDED_CANONICALS
    }

    _configure_gitlab_env(monkeypatch, tmp_path / 'oauth_state')

    resp = _drive_login_callback(monkeypatch, mock_gitlab_http)
    assert resp.status_code == 200  # 200 OAuth-success interstitial (commit 6f7a275)

    # No alias file was created — a self-alias is implicit, never persisted.
    assert not identity_aliases_path.exists()

    # The seeded canonicals are byte-for-byte the same set of entries, and no
    # ``.orphan-*`` / renamed sibling appeared for either (isolation invariant).
    for canonical in SEEDED_CANONICALS:
        user_dir = fake_users_root / canonical
        assert user_dir.is_dir()
        assert (
            sorted(p.name for p in user_dir.iterdir())
            == seeded_before[canonical]
        )
    # Exactly the three dirs exist now: the two seeded + the one new sign-in.
    assert sorted(p.name for p in fake_users_root.iterdir()) == sorted(
        [*SEEDED_CANONICALS, NEW_GITLAB_CANDIDATE]
    )
