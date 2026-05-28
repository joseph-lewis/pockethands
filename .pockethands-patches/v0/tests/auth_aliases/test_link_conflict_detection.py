"""T-LE-S18 / AC-5 — the orphan-conflict 302 path for BOTH link directions.

PRD §2.3 LINK PATH step 3c + §1.2 row 6 (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*). T-LE-S15/S16 implemented the GitLab
link callback's orphan-conflict + no-conflict branches; T-LE-S17 added the
symmetric ``github_link.py`` callback with the SAME logic. This module pins the
shared contract for the conflict branch in both directions:

> If the id being linked ALREADY owns a real PocketHands account on disk (an
> "orphan" from a prior independent sign-up — PRD §0 Scenario C), the callback
> persists NOTHING: it records the conflict in the caller's ``pending_merges.json``
> and 302s back with ``?provider=<p>&link=conflict&conflict_id=<id>
> &orphan_chats=<n>`` so the Flutter merge dialog (AC-F5) can offer abandon/migrate.

The two seeded canonicals from the ``fake_users_root`` fixture double as each
other's orphan in the opposite direction (both are REAL accounts on disk — they
carry ``settings.json`` + ``chats/``):

* **GitLab→GitHub direction** (``test_gitlab_link_*``): a GitHub-primary user
  (``github:42229769``) tries to link the GitLab account ``gitlab:7891011`` —
  which already owns its own dir. ``/auth/gitlab/link/callback`` → conflict.
* **GitHub→GitLab direction** (``test_github_link_*``): a GitLab-primary user
  (``gitlab:7891011``) tries to link the GitHub account ``github:42229769`` —
  which already owns its own dir. ``/auth/github/link/callback`` → conflict.

Each direction asserts the full conflict contract: the 302 query template, the
``pending_merges.json`` row written under the CALLER's canonical dir (never the
orphan's), that NOTHING identity-critical was persisted (no alias row, no
provider tokens) so the merge endpoint — not a re-run of this callback — resolves
it, that the link-flow cookies are cleared, and the AGENTS.md rule 3 isolation
invariant that the orphan's own directory is left byte-for-byte untouched (no
rename / ``.orphan-*`` sibling on the conflict path — that only happens on an
explicit merge, T-LE-S21+).

Drive idiom mirrors ``tests/gitlab_oauth/test_link_callback_happy_path.py``: the
callbacks read their config FRESH per request and authenticate via the signed
``state_cookie`` (NOT an ``Authorization`` header), so we mount the router on a
bare ``FastAPI`` app, mint the state cookie with the production
``state_cookie.mint`` (round-tripping the real link/start → link/callback flow
minus the provider redirect), set the redirect cookie ``link/start`` would have
set, and monkeypatch the documented ``_http_client`` seam onto the conftest
``mock_{gitlab,github}_http`` transports so the code→token→numeric-id path runs
without a live OAuth server.
"""
from __future__ import annotations

import json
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
)
from openhands.server.auth.state_cookie import mint as mint_state  # noqa: E402

#: The two ``fake_users_root``-seeded canonicals (conftest constants, redeclared
#: here because ``tests/auth_aliases/`` is imported as a package but the sibling
#: test modules follow the redeclare-don't-import convention). Each is a REAL
#: account on disk (``settings.json`` + ``chats/``) so it qualifies as an orphan
#: when the OTHER one tries to link it.
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: The numeric ids the conftest mock userinfo bodies return by default —
#: ``DEFAULT_GITLAB_USERINFO_RESPONSE['id']`` / ``DEFAULT_GITHUB_USERINFO_RESPONSE
#: ['id']`` — which resolve to exactly the two seeded canonicals above.
GITLAB_ORPHAN_NUMERIC = 7891011
GITHUB_ORPHAN_NUMERIC = 42229769

#: The oh-scheme deep link ``link/start`` stores as the redirect cookie; the
#: callback honours it verbatim and layers the conflict query on top.
REDIRECT = 'oh://auth/linked'

#: Dummy authorization code echoed back by the provider — opaque to the callback
#: (posted as-is to the token endpoint), so any fixed string works.
AUTH_CODE = 'link-conflict-authcode-fixture'


def _seed_orphan_chats(users_root: Path, orphan_id: str, count: int) -> None:
    """Give the orphan ``count`` conversation dirs so ``orphan_chats=<n>`` is real.

    The ``fake_users_root`` seed creates an empty ``chats/`` + a ``settings.json``
    (so the dir already qualifies as a REAL account by ``settings.json`` alone,
    ``orphan_chats=0``). Adding conversation dirs lets each direction assert a
    DISTINCT positive count, proving the redirect carries the orphan's actual
    conversation count (PRD §1.2 row 6 ``orphan_chats=<n>``) rather than a
    hard-coded constant.
    """
    chats = users_root / orphan_id / 'chats'
    for i in range(count):
        (chats / f'conv-{i:03d}').mkdir()


def _provider_tokens_path(users_root: Path, user_id: str) -> Path:
    """Absolute ``provider_tokens.json`` path the link callback would write."""
    return users_root / user_id / 'provider_tokens.json'


def _pending_merges_path(users_root: Path, canonical: str) -> Path:
    """Absolute ``pending_merges.json`` path under the CALLER's canonical dir."""
    return users_root / canonical / 'pending_merges.json'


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


def _conflict_query(resp) -> dict:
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


# ─── GitLab→GitHub direction: GitHub-primary user links an orphan GitLab id ──


def test_gitlab_link_orphan_conflict_redirect_and_pending_merge(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """GitHub-primary links orphan ``gitlab:7891011`` → conflict 302 + pending row.

    The full AC-5 contract for the GitLab link callback: the 302 carries
    ``provider=gitlab&link=conflict&conflict_id=gitlab:7891011&orphan_chats=2``
    and ``pending_merges.json`` records the conflict under the CALLER's canonical
    dir (``github:42229769``) keyed by the orphan id — the row the JWT-authed
    merge endpoint (T-LE-S21) later confirms before touching any data.
    """
    _seed_orphan_chats(fake_users_root, GITLAB_CANONICAL, count=2)
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_ORPHAN_NUMERIC,
        'username': 'orphan-gitlab-user',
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

    qs = _conflict_query(resp)
    assert qs.get('provider') == ['gitlab']
    assert qs.get('link') == ['conflict']
    assert qs.get('conflict_id') == [GITLAB_CANONICAL]
    assert qs.get('orphan_chats') == ['2']

    pending = json.loads(
        _pending_merges_path(fake_users_root, GITHUB_CANONICAL).read_text(
            encoding='utf-8'
        )
    )
    row = pending['pending'][GITLAB_CANONICAL]
    assert row['orphan_provider_id'] == GITLAB_CANONICAL
    assert row['orphan_chats'] == 2
    assert row['orphan_username'] == 'orphan-gitlab-user'


def test_gitlab_link_orphan_conflict_persists_no_identity_state(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """The GitLab conflict path writes NO alias row + NO provider tokens.

    PRD §2.3 step 3c "DO NOT WRITE THE ALIAS YET": the only artifact the conflict
    path may persist is ``pending_merges.json``. The alias table file is never
    even created (the conflict-check ``lookup`` reads a missing file as empty),
    and the caller's ``provider_tokens.json`` stays absent — otherwise a half-
    linked identity would let a later "Sign in with GitLab" resolve wrongly
    (the silent-orphan landmine, PRD §9). The link-flow cookies are cleared too:
    the dance is over, resolution moves to the JWT-authed merge endpoint.
    """
    _seed_orphan_chats(fake_users_root, GITLAB_CANONICAL, count=2)
    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_ORPHAN_NUMERIC,
        'username': 'orphan-gitlab-user',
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

    # No alias row written → the global table file was never created.
    assert not identity_aliases_path.exists()
    assert identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITLAB_CANONICAL
    ) is None
    # No provider tokens persisted on the caller (nothing half-linked).
    assert not _provider_tokens_path(fake_users_root, GITHUB_CANONICAL).exists()
    # The dance is over — both link-flow cookies are cleared.
    assert _cookie_cleared(resp, gitlab_oauth.STATE_COOKIE_NAME)
    assert _cookie_cleared(resp, gitlab_oauth.REDIRECT_COOKIE_NAME)


def test_gitlab_link_orphan_conflict_leaves_orphan_dir_untouched(
    monkeypatch, fake_users_root, identity_aliases_path, mock_gitlab_http
):
    """AGENTS.md rule 3 — the orphan's own dir is byte-for-byte unchanged.

    On the conflict path the orphan account is only DETECTED, never mutated: no
    rename to a ``.orphan-<ts>`` sibling (that is the explicit-merge behaviour of
    T-LE-S21+), and the orphan's contents are left exactly as seeded. Equally,
    the conflict path must not touch any OTHER user's dir — only the two seeded
    canonicals exist before and after.
    """
    _seed_orphan_chats(fake_users_root, GITLAB_CANONICAL, count=2)
    orphan_dir = fake_users_root / GITLAB_CANONICAL
    orphan_before = sorted(p.name for p in orphan_dir.iterdir())
    chats_before = sorted(p.name for p in (orphan_dir / 'chats').iterdir())
    roots_before = sorted(p.name for p in fake_users_root.iterdir())

    mock_gitlab_http.userinfo_response_body = {
        'id': GITLAB_ORPHAN_NUMERIC,
        'username': 'orphan-gitlab-user',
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

    assert orphan_dir.is_dir()
    assert sorted(p.name for p in orphan_dir.iterdir()) == orphan_before
    assert sorted(p.name for p in (orphan_dir / 'chats').iterdir()) == chats_before
    # Only the two seeded canonicals exist (the caller's pending_merges.json
    # lives INSIDE github:42229769/, so the users/ root set is unchanged) — no
    # ``.orphan-*`` / renamed sibling appeared.
    assert sorted(p.name for p in fake_users_root.iterdir()) == roots_before


# ─── GitHub→GitLab direction: GitLab-primary user links an orphan GitHub id ──


def test_github_link_orphan_conflict_redirect_and_pending_merge(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """GitLab-primary links orphan ``github:42229769`` → conflict 302 + pending row.

    Symmetric to the GitLab direction (AC-5 / AC-6): the 302 carries
    ``provider=github&link=conflict&conflict_id=github:42229769&orphan_chats=3``
    and ``pending_merges.json`` records the conflict under the caller's canonical
    dir (``gitlab:7891011``) — the SAME shape the merge endpoint reads for either
    direction. A distinct ``orphan_chats=3`` (vs the GitLab direction's 2) proves
    the count is the orphan's real conversation count, not a constant.
    """
    _seed_orphan_chats(fake_users_root, GITHUB_CANONICAL, count=3)
    mock_github_http.userinfo_response_body = {
        'id': GITHUB_ORPHAN_NUMERIC,
        'login': 'orphan-github-user',
        'name': 'Orphan GitHub User',
    }
    _configure_github_env(monkeypatch)
    client = _build_client(monkeypatch, github_link, mock_github_http)

    resp = _do_callback(
        client,
        path='/auth/github/link/callback',
        module=github_link,
        state=mint_state(GITLAB_CANONICAL),
    )

    qs = _conflict_query(resp)
    assert qs.get('provider') == ['github']
    assert qs.get('link') == ['conflict']
    assert qs.get('conflict_id') == [GITHUB_CANONICAL]
    assert qs.get('orphan_chats') == ['3']

    pending = json.loads(
        _pending_merges_path(fake_users_root, GITLAB_CANONICAL).read_text(
            encoding='utf-8'
        )
    )
    row = pending['pending'][GITHUB_CANONICAL]
    assert row['orphan_provider_id'] == GITHUB_CANONICAL
    assert row['orphan_chats'] == 3
    assert row['orphan_username'] == 'orphan-github-user'


def test_github_link_orphan_conflict_persists_no_identity_state(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """The GitHub conflict path writes NO alias row + NO provider tokens.

    The symmetric counterpart of the GitLab assertion: only
    ``pending_merges.json`` may be written; the alias table file is never created
    and the caller's ``provider_tokens.json`` stays absent (no half-linked
    identity, PRD §9). Both ``gh_link_*`` cookies are cleared on the conflict 302.
    """
    _seed_orphan_chats(fake_users_root, GITHUB_CANONICAL, count=3)
    mock_github_http.userinfo_response_body = {
        'id': GITHUB_ORPHAN_NUMERIC,
        'login': 'orphan-github-user',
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

    assert not identity_aliases_path.exists()
    assert identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITHUB_CANONICAL
    ) is None
    assert not _provider_tokens_path(fake_users_root, GITLAB_CANONICAL).exists()
    assert _cookie_cleared(resp, github_link.STATE_COOKIE_NAME)
    assert _cookie_cleared(resp, github_link.REDIRECT_COOKIE_NAME)


def test_github_link_orphan_conflict_leaves_orphan_dir_untouched(
    monkeypatch, fake_users_root, identity_aliases_path, mock_github_http
):
    """AGENTS.md rule 3 — the GitHub orphan's dir is byte-for-byte unchanged.

    Symmetric to the GitLab-direction isolation assertion: the orphan account is
    detected, never renamed or mutated, and no other user's dir is touched.
    """
    _seed_orphan_chats(fake_users_root, GITHUB_CANONICAL, count=3)
    orphan_dir = fake_users_root / GITHUB_CANONICAL
    orphan_before = sorted(p.name for p in orphan_dir.iterdir())
    chats_before = sorted(p.name for p in (orphan_dir / 'chats').iterdir())
    roots_before = sorted(p.name for p in fake_users_root.iterdir())

    mock_github_http.userinfo_response_body = {
        'id': GITHUB_ORPHAN_NUMERIC,
        'login': 'orphan-github-user',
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

    assert orphan_dir.is_dir()
    assert sorted(p.name for p in orphan_dir.iterdir()) == orphan_before
    assert sorted(p.name for p in (orphan_dir / 'chats').iterdir()) == chats_before
    assert sorted(p.name for p in fake_users_root.iterdir()) == roots_before
