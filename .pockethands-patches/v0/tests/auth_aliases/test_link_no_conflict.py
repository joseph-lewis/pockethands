"""T-LE-S19 — the no-conflict (happy-path) link flow for BOTH directions.

PRD §2.3 LINK PATH step 3d + §1.2 row 6 (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*). T-LE-S16/S17 implemented the
no-conflict branch of the GitLab + GitHub link callbacks; T-LE-S18 pinned the
ORPHAN-conflict branch (``test_link_conflict_detection.py``). This module is its
mirror image — the path the user lands on when the provider id they are linking
does NOT already own a PocketHands account on disk:

> If the id being linked is brand-new (no ``~/.openhands/users/<id>/`` dir, no
> existing alias row), the callback persists the link as one all-or-nothing
> unit: it writes the alias row ``<target> → <caller-canonical>`` FIRST (the
> identity-critical artifact — PRD §9 silent-orphan landmine) THEN the provider
> tokens under the CALLER's canonical dir, and 302s back with
> ``?provider=<p>&link=ok&username=<u>`` with the link-flow cookies cleared.

The fresh target ids (``gitlab:5550000`` / ``github:9991111``) are deliberately
distinct from the two ``fake_users_root``-seeded canonicals so they have neither
a dir nor an alias row — the "no conflict, proceed with the link" sentinel of
``_orphan_chat_count`` (PRD §2.3 step 3c returns ``None``):

* **GitLab→ direction** (``test_gitlab_link_*``): the GitHub-primary user
  ``github:42229769`` links a fresh GitLab account ``gitlab:5550000``.
  ``/auth/gitlab/link/callback`` → ``link=ok``.
* **GitHub→ direction** (``test_github_link_*``): the GitLab-primary user
  ``gitlab:7891011`` links a fresh GitHub account ``github:9991111``.
  ``/auth/github/link/callback`` → ``link=ok``.

Each direction asserts the full happy-path contract: the ``link=ok&username=``
302, the alias row written under the global table pointing at the CALLER's
canonical, the provider tokens persisted under the CALLER's per-user dir, the
link-flow cookies cleared, and the AGENTS.md rule 3 isolation invariant that the
fresh target id is NEVER materialised as its own ``users/<target>/`` dir (the
linked provider lives under the caller's canonical, never under its own id).

Drive idiom mirrors ``test_link_conflict_detection.py``: the callbacks read
config FRESH per request and authenticate via the signed ``state_cookie`` (NOT an
``Authorization`` header), so we mount the router on a bare ``FastAPI`` app, mint
the state cookie with the production ``state_cookie.mint``, set the redirect
cookie ``link/start`` would have set, and monkeypatch the documented
``_http_client`` seam onto the conftest ``mock_{gitlab,github}_http`` transports
so the code→token→numeric-id path runs without a live OAuth server.
"""
from __future__ import annotations

from pathlib import Path
from urllib.parse import parse_qs, quote, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import (  # noqa: E402
    github_link,
    gitlab_oauth,
    identity_aliases,
    provider_token_store,
)
from openhands.server.auth.state_cookie import mint as mint_state  # noqa: E402

#: The two ``fake_users_root``-seeded canonicals (conftest constants, redeclared
#: per the sibling-module redeclare-don't-import convention). Each is a REAL
#: account on disk; here they play the CALLER (the signed-in user doing the
#: linking), never the orphan.
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: Fresh numeric ids with NO seeded dir + NO alias row → ``_orphan_chat_count``
#: returns ``None`` (the no-conflict sentinel) so the callback takes step 3d.
#: Distinct from both seeded canonicals' numeric ids (7891011 / 42229769).
GITLAB_FRESH_NUMERIC = 5550000
GITLAB_FRESH_ID = f'gitlab:{GITLAB_FRESH_NUMERIC}'
GITHUB_FRESH_NUMERIC = 9991111
GITHUB_FRESH_ID = f'github:{GITHUB_FRESH_NUMERIC}'

#: The oh-scheme deep link ``link/start`` stores as the redirect cookie; the
#: callback honours it verbatim and layers the success query on top.
REDIRECT = 'oh://auth/linked'

#: Dummy authorization code echoed back by the provider — opaque to the callback
#: (posted as-is to the token endpoint), so any fixed string works.
AUTH_CODE = 'link-no-conflict-authcode-fixture'


def _provider_tokens_path(users_root: Path, user_id: str) -> Path:
    """Absolute ``provider_tokens.json`` path the link callback would write."""
    return users_root / user_id / 'provider_tokens.json'


def _build_client(monkeypatch: pytest.MonkeyPatch, module, mock_http) -> TestClient:
    """Mount ``module``'s router and bind the mocked HTTP transport.

    ``module`` is ``gitlab_oauth`` or ``github_link``; both expose a
    ``_http_client`` factory the callback calls inside ``async with`` blocks, so
    we hand it the mock's per-call ``.client`` factory (a fresh
    ``httpx.AsyncClient`` each call — a shared one would be closed after the
    first ``__aexit__``).
    """
    monkeypatch.setattr(module, '_http_client', mock_http.client)
    router = (
        gitlab_oauth.gitlab_oauth_router
        if module is gitlab_oauth
        else github_link.github_link_router
    )
    app = FastAPI()
    app.include_router(router)
    return TestClient(app)


def _do_callback(
    client: TestClient,
    *,
    path: str,
    module,
    state: str,
    redirect: str = REDIRECT,
):
    """Issue ``GET <path>`` with the link-flow cookies + ``code``/``state`` query.

    Cookies are set on the client (Starlette deprecates the per-request
    ``cookies=`` kwarg). The redirect cookie is ``quote(safe='')``-encoded to
    match what ``link/start`` writes, so the callback's ``unquote`` round-trips.
    """
    client.cookies.clear()
    client.cookies.set(module.STATE_COOKIE_NAME, state)
    client.cookies.set(module.REDIRECT_COOKIE_NAME, quote(redirect, safe=''))
    return client.get(
        path,
        params={'code': AUTH_CODE, 'state': state},
        follow_redirects=False,
    )


def _configure_gitlab_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Stamp the three vars that gate ``gitlab_oauth_config.is_configured()``."""
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_ID', 'test-gitlab-client-id')
    monkeypatch.setenv('GITLAB_OAUTH_CLIENT_SECRET', 'test-gitlab-client-secret')
    monkeypatch.setenv(
        'GITLAB_OAUTH_REDIRECT_URI',
        'https://oh.test.invalid/auth/gitlab/link/callback',
    )


def _configure_github_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Stamp the vars that gate ``github_link._is_configured()`` (creds + origin)."""
    monkeypatch.setenv('GITHUB_OAUTH_CLIENT_ID', 'test-github-client-id')
    monkeypatch.setenv('GITHUB_OAUTH_CLIENT_SECRET', 'test-github-client-secret')
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.test.invalid')


def _ok_query(resp) -> dict:
    """Assert a 302 and return the parsed Location query dict."""
    assert resp.status_code == 302, getattr(resp, 'body', resp)
    return parse_qs(urlparse(resp.headers['location']).query)


def _cookie_cleared(resp, name: str) -> bool:
    """True iff the response emits a ``Set-Cookie`` that deletes ``name``."""
    return any(
        h.startswith(f'{name}=')
        and ('max-age=0' in h.lower() or 'expires=' in h.lower())
        for h in resp.headers.get_list('set-cookie')
    )


# ─── GitLab→ direction: GitHub-primary user links a fresh GitLab id ──────────


def test_gitlab_link_no_conflict_success_redirect_and_cookies(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """GitHub-primary links fresh ``gitlab:5550000`` → ``link=ok`` 302 + cookies cleared.

    The happy-path 302 carries ``provider=gitlab&link=ok&username=<u>`` (PRD §2.3
    step 3d / the ``_success_redirect`` shape) where ``username`` is the GitLab
    handle from this session's ``/api/v4/user`` body, and both link-flow cookies
    are cleared because the dance completed.
    """
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_FRESH_NUMERIC,
        'username': 'fresh-gitlab-user',
        'state': 'active',
    }
    _configure_gitlab_env(monkeypatch)
    client = _build_client(monkeypatch, gitlab_oauth, mock_gitlab_http)

    resp = _do_callback(
        client,
        path='/auth/gitlab/link/callback',
        module=gitlab_oauth,
        state=mint_state(GITHUB_CANONICAL),
    )

    qs = _ok_query(resp)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['ok']
    assert qs.get('username') == ['fresh-gitlab-user']
    assert 'conflict_id' not in qs

    assert _cookie_cleared(resp, gitlab_oauth.STATE_COOKIE_NAME)
    assert _cookie_cleared(resp, gitlab_oauth.REDIRECT_COOKIE_NAME)


def test_gitlab_link_no_conflict_writes_alias_row(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """The GitLab no-conflict path writes ``gitlab:5550000 → github:42229769``.

    PRD §2.3 step 3d: the alias row is the identity-critical artifact — without
    it a later "Sign in with GitLab" via ``gitlab:5550000`` would resolve to a
    FRESH orphan instead of the caller's account (PRD §9). The row points at the
    CALLER's canonical (the state-cookie ``user_id``), never the fresh id itself.
    """
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_FRESH_NUMERIC,
        'username': 'fresh-gitlab-user',
        'state': 'active',
    }
    _configure_gitlab_env(monkeypatch)
    client = _build_client(monkeypatch, gitlab_oauth, mock_gitlab_http)

    resp = _do_callback(
        client,
        path='/auth/gitlab/link/callback',
        module=gitlab_oauth,
        state=mint_state(GITHUB_CANONICAL),
    )
    assert resp.status_code == 302

    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITLAB_FRESH_ID
    )
    assert row is not None
    assert row.provider_id == GITLAB_FRESH_ID
    assert row.canonical == GITHUB_CANONICAL


def test_gitlab_link_no_conflict_stores_provider_tokens_and_no_orphan_dir(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """Tokens land under the CALLER's dir; the fresh id gets NO ``users/`` dir.

    The GitLab access token is persisted as the caller's ``gitlab`` provider
    entry (``provider_tokens.json`` under ``github:42229769/``, PRD §2.3 step 3d
    / §4.1 "tokens for the orphan's provider get written under canonical"). The
    AGENTS.md rule 3 invariant: linking a provider NEVER materialises a
    ``users/gitlab:5550000/`` dir — the linked identity lives entirely under the
    caller's canonical, so the linked id can never accrete a competing account.
    """
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_FRESH_NUMERIC,
        'username': 'fresh-gitlab-user',
        'state': 'active',
    }
    _configure_gitlab_env(monkeypatch)
    client = _build_client(monkeypatch, gitlab_oauth, mock_gitlab_http)

    resp = _do_callback(
        client,
        path='/auth/gitlab/link/callback',
        module=gitlab_oauth,
        state=mint_state(GITHUB_CANONICAL),
    )
    assert resp.status_code == 302

    tokens = provider_token_store.read(GITHUB_CANONICAL)
    assert 'gitlab' in tokens
    entry = tokens['gitlab']
    assert entry['token'] == 'glab-access-token-fixture'
    assert entry['user_id'] == str(GITLAB_FRESH_NUMERIC)
    assert entry['username'] == 'fresh-gitlab-user'

    # The linked provider lives under the caller; the fresh id never gets a dir.
    assert not (fake_users_root / GITLAB_FRESH_ID).exists()
    assert not _provider_tokens_path(fake_users_root, GITLAB_FRESH_ID).exists()


# ─── GitHub→ direction: GitLab-primary user links a fresh GitHub id ──────────


def test_github_link_no_conflict_success_redirect_and_cookies(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """GitLab-primary links fresh ``github:9991111`` → ``link=ok`` 302 + cookies cleared.

    Symmetric to the GitLab direction (AC-6): the 302 carries
    ``provider=github&link=ok&username=<login>`` and both ``gh_link_*`` cookies
    are cleared on completion.
    """
    mock_github_http.userinfo_response_body = {
        'id': GITHUB_FRESH_NUMERIC,
        'login': 'fresh-github-user',
        'name': 'Fresh GitHub User',
    }
    _configure_github_env(monkeypatch)
    client = _build_client(monkeypatch, github_link, mock_github_http)

    resp = _do_callback(
        client,
        path='/auth/github/link/callback',
        module=github_link,
        state=mint_state(GITLAB_CANONICAL),
    )

    qs = _ok_query(resp)
    assert qs.get('provider') == ['github']
    assert qs.get('link') == ['ok']
    assert qs.get('username') == ['fresh-github-user']
    assert 'conflict_id' not in qs

    assert _cookie_cleared(resp, github_link.STATE_COOKIE_NAME)
    assert _cookie_cleared(resp, github_link.REDIRECT_COOKIE_NAME)


def test_github_link_no_conflict_writes_alias_row(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """The GitHub no-conflict path writes ``github:9991111 → gitlab:7891011``.

    Symmetric to the GitLab assertion: the alias row points at the CALLER's
    canonical (the state-cookie ``user_id``), so a later "Sign in with GitHub"
    via ``github:9991111`` resolves back to ``gitlab:7891011`` rather than a
    fresh orphan (PRD §9).
    """
    mock_github_http.userinfo_response_body = {
        'id': GITHUB_FRESH_NUMERIC,
        'login': 'fresh-github-user',
    }
    _configure_github_env(monkeypatch)
    client = _build_client(monkeypatch, github_link, mock_github_http)

    resp = _do_callback(
        client,
        path='/auth/github/link/callback',
        module=github_link,
        state=mint_state(GITLAB_CANONICAL),
    )
    assert resp.status_code == 302

    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITHUB_FRESH_ID
    )
    assert row is not None
    assert row.provider_id == GITHUB_FRESH_ID
    assert row.canonical == GITLAB_CANONICAL


def test_github_link_no_conflict_stores_provider_tokens_and_no_orphan_dir(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """Tokens land under the CALLER's dir; the fresh GitHub id gets NO dir.

    Symmetric to the GitLab assertion: the GitHub access token is persisted as
    the caller's ``github`` provider entry (under ``gitlab:7891011/``), and
    linking the provider never materialises a ``users/github:9991111/`` dir
    (AGENTS.md rule 3).
    """
    mock_github_http.userinfo_response_body = {
        'id': GITHUB_FRESH_NUMERIC,
        'login': 'fresh-github-user',
    }
    _configure_github_env(monkeypatch)
    client = _build_client(monkeypatch, github_link, mock_github_http)

    resp = _do_callback(
        client,
        path='/auth/github/link/callback',
        module=github_link,
        state=mint_state(GITLAB_CANONICAL),
    )
    assert resp.status_code == 302

    tokens = provider_token_store.read(GITLAB_CANONICAL)
    assert 'github' in tokens
    entry = tokens['github']
    assert entry['token'] == 'gh-access-token-fixture'
    assert entry['user_id'] == str(GITHUB_FRESH_NUMERIC)
    assert entry['username'] == 'fresh-github-user'

    assert not (fake_users_root / GITHUB_FRESH_ID).exists()
    assert not _provider_tokens_path(fake_users_root, GITHUB_FRESH_ID).exists()
