"""T-G5 route tests for the GitHub App connect endpoints (`github_app.py`).

Drives the router through a FastAPI `TestClient`, injecting the auth seam
(`get_user_auth`), the GitHub REST client + App-JWT signer (`configure_github_app`),
and a temp installation store (`_reset_github_app_state_for_tests`). FastAPI is
absent on the Mac dev box, so the whole module `importorskip`s cleanly and is
exercised for real only in CI / the image (mirrors `test_git_hook.py`).

Covers the PRD §3.2/§4 + §5.2 surface:
  * /install-url returns the App URL + a state that verifies back to the caller;
    401 unauthenticated; 503 when the App slug is unconfigured;
  * /setup binds installation->user from the signed state ONLY (no JWT); bad state
    → 400; setup_action=request → pending, not stored;
  * /installations is owner-scoped;
  * /installations/:id/repos lists the mocked repos for an OWNED installation,
    404 for a foreign/unknown one, 503 when the App can't mint tokens.
"""
from __future__ import annotations

import types

import pytest

pytest.importorskip('fastapi')

# The `openhands.app_server.user_auth.user_auth` stub (upstream-only module) is
# registered by tests/web_deploy/conftest.py so the route import below succeeds in
# a partial harness; in CI the real module imports first.

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import state_cookie  # noqa: E402
from openhands.server.routes import github_app as ga  # noqa: E402
from openhands.server.routes import web_deploy as wd  # noqa: E402
from openhands.server.routes.git_connection import (  # noqa: E402
    GitConnection,
    GitConnectionRegistry,
)
from openhands.server.routes.github_app_flow import (  # noqa: E402
    GithubInstallation,
    GithubInstallationRegistry,
)
from openhands.server.routes.web_registry import (  # noqa: E402
    WebRegistry,
    WebSiteRecord,
)


_JWT_SECRET = 'unit-test-jwt-secret'
_APP_SLUG = 'gocode-deploy'


class _FakeUserAuth:
    def __init__(self, user_id):
        self._user_id = user_id

    async def get_user_id(self):
        return self._user_id


class _FakeGithubClient:
    def __init__(self, repos=None):
        self._repos = repos if repos is not None else []
        self.token_calls = []
        self.repo_calls = []

    def create_installation_access_token(self, installation_id, app_jwt):
        self.token_calls.append((installation_id, app_jwt))
        return {'token': 'ghs_tok', 'expires_at': '2026-06-07T23:00:00Z'}

    def list_installation_repos(self, installation_id, installation_token):
        self.repo_calls.append((installation_id, installation_token))
        return self._repos


def _fake_signer(_config, *, now=None):
    return 'fake.app.jwt'


@pytest.fixture(autouse=True)
def _isolated(tmp_path, monkeypatch):
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _JWT_SECRET)
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_SLUG', _APP_SLUG)
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_ID', '4242')
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_PRIVATE_KEY', '-----PEM-----')
    reg = GithubInstallationRegistry(root=tmp_path / 'inst')
    conn_registry = GitConnectionRegistry(root=tmp_path / 'conn')
    ga._reset_github_app_state_for_tests(reg, conn_registry)
    site_registry = WebRegistry(root=tmp_path / 'sites')
    wd._reset_site_registry_for_tests(site_registry)
    client = _FakeGithubClient()
    ga.configure_github_app(client_factory=lambda: client, jwt_signer=_fake_signer)
    yield types.SimpleNamespace(
        reg=reg, conn=conn_registry, site=site_registry, client=client
    )


def _client(monkeypatch, *, user_id='github:1'):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ga, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(ga.github_app_router)
    return TestClient(app)


# --------------------------------------------------------------------------
# /install-url
# --------------------------------------------------------------------------


def test_install_url_returns_url_and_bound_state(monkeypatch):
    resp = _client(monkeypatch).get('/api/v1/web/git/github/install-url')
    assert resp.status_code == 200
    body = resp.json()
    assert f'/apps/{_APP_SLUG}/installations/new' in body['installUrl']
    # The state in the URL round-trips back to the caller's user id.
    assert state_cookie.verify(body['state']) == 'github:1'


def test_install_url_unauthenticated_is_401(monkeypatch):
    resp = _client(monkeypatch, user_id=None).get(
        '/api/v1/web/git/github/install-url'
    )
    assert resp.status_code == 401


def test_install_url_unconfigured_slug_is_503(monkeypatch):
    monkeypatch.delenv('POCKETHANDS_GITHUB_APP_SLUG', raising=False)
    resp = _client(monkeypatch).get('/api/v1/web/git/github/install-url')
    assert resp.status_code == 503


# --------------------------------------------------------------------------
# /setup callback
# --------------------------------------------------------------------------


def test_setup_binds_installation_from_signed_state(monkeypatch, _isolated):
    state = state_cookie.mint('github:1')
    # No JWT on the callback — user comes from the state only.
    resp = _client(monkeypatch, user_id=None).get(
        '/api/v1/web/git/github/setup',
        params={'installation_id': '900', 'state': state, 'setup_action': 'install'},
    )
    assert resp.status_code == 200
    assert resp.json() == {'status': 'connected', 'installationId': '900'}
    stored = _isolated.reg.get('github:1', '900')
    assert stored is not None and stored.user_id == 'github:1'


def test_setup_bad_state_is_400(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id=None).get(
        '/api/v1/web/git/github/setup',
        params={'installation_id': '900', 'state': 'state.v1.tampered.sig'},
    )
    assert resp.status_code == 400
    assert _isolated.reg.owner_of('900') is None


def test_setup_request_action_is_pending_not_stored(monkeypatch, _isolated):
    state = state_cookie.mint('github:1')
    resp = _client(monkeypatch, user_id=None).get(
        '/api/v1/web/git/github/setup',
        params={'installation_id': '900', 'state': state, 'setup_action': 'request'},
    )
    assert resp.status_code == 200
    assert resp.json()['status'] == 'pending_approval'
    assert _isolated.reg.owner_of('900') is None


# --------------------------------------------------------------------------
# /installations (owner-scoped list)
# --------------------------------------------------------------------------


def test_installations_list_is_owner_scoped(monkeypatch, _isolated):
    _isolated.reg.put(GithubInstallation(installation_id='1', user_id='github:1'))
    _isolated.reg.put(GithubInstallation(installation_id='2', user_id='github:other'))
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/installations'
    )
    assert resp.status_code == 200
    ids = [i['installationId'] for i in resp.json()['installations']]
    assert ids == ['1']


# --------------------------------------------------------------------------
# /installations/:id/repos
# --------------------------------------------------------------------------


def test_repos_lists_mocked_repos_for_owned_installation(monkeypatch, _isolated):
    _isolated.client._repos = [
        {'id': 101, 'full_name': 'me/site', 'default_branch': 'main', 'private': True},
    ]
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:1'))
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/installations/900/repos'
    )
    assert resp.status_code == 200
    assert resp.json()['repos'] == [
        {'repoId': '101', 'repoFullName': 'me/site', 'defaultBranch': 'main',
         'private': True},
    ]
    # The mocked client minted a token (via the fake App JWT) then listed repos.
    assert _isolated.client.token_calls == [('900', 'fake.app.jwt')]
    assert _isolated.client.repo_calls == [('900', 'ghs_tok')]


def test_repos_foreign_installation_is_404(monkeypatch, _isolated):
    # Installation owned by another user — caller must not enumerate it.
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:other'))
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/installations/900/repos'
    )
    assert resp.status_code == 404
    assert not _isolated.client.token_calls


def test_repos_unknown_installation_is_404(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/installations/nope/repos'
    )
    assert resp.status_code == 404


def test_repos_unconfigured_app_is_503(monkeypatch, _isolated):
    monkeypatch.delenv('POCKETHANDS_GITHUB_APP_PRIVATE_KEY', raising=False)
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:1'))
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/installations/900/repos'
    )
    assert resp.status_code == 503
    assert not _isolated.client.token_calls


# --------------------------------------------------------------------------
# /connect (FOLLOW-UP T-G8: create a GitHub GitConnection)
# --------------------------------------------------------------------------


def _seed_site(env, *, user='github:1', slug='mysite', repo='me/site'):
    env.site.put(
        WebSiteRecord(
            slug=slug, user_id=user, repo=repo, git_provider='github',
            module_dir='', created_at=1.0,
        )
    )


def test_connect_stores_connection_for_owned_install_and_site(monkeypatch, _isolated):
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:1'))
    _seed_site(_isolated, user='github:1', slug='mysite')
    resp = _client(monkeypatch, user_id='github:1').post(
        '/api/v1/web/git/github/connect',
        json={'installationId': '900', 'repoId': '101', 'repoFullName': 'me/site',
              'branch': 'main', 'siteSlug': 'mysite'},
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body['status'] == 'connected'
    conn_pub = body['connection']
    assert conn_pub['provider'] == 'github'
    assert conn_pub['installationId'] == '900'
    assert conn_pub['repoId'] == '101'
    assert conn_pub['branch'] == 'main'
    assert conn_pub['siteSlug'] == 'mysite'
    assert conn_pub['autoDeployEnabled'] is True
    # The secret is never returned — only its hash is persisted.
    assert 'webhookSecret' not in conn_pub
    stored = _isolated.conn.get('github:1', conn_pub['connectionId'])
    assert stored is not None
    assert stored.provider == 'github'
    assert stored.webhook_secret_hash  # a hash was stored


def test_connect_foreign_installation_is_404(monkeypatch, _isolated):
    # Installation owned by another user — caller can't bind it.
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:other'))
    _seed_site(_isolated, user='github:1', slug='mysite')
    resp = _client(monkeypatch, user_id='github:1').post(
        '/api/v1/web/git/github/connect',
        json={'installationId': '900', 'repoId': '101', 'repoFullName': 'me/site',
              'branch': 'main', 'siteSlug': 'mysite'},
    )
    assert resp.status_code == 404
    assert resp.json()['reason'] == 'no_installation'
    assert _isolated.conn.list_for_user('github:1') == []


def test_connect_foreign_site_is_404(monkeypatch, _isolated):
    _isolated.reg.put(GithubInstallation(installation_id='900', user_id='github:1'))
    _seed_site(_isolated, user='github:other', slug='mysite')
    resp = _client(monkeypatch, user_id='github:1').post(
        '/api/v1/web/git/github/connect',
        json={'installationId': '900', 'repoId': '101', 'repoFullName': 'me/site',
              'branch': 'main', 'siteSlug': 'mysite'},
    )
    assert resp.status_code == 404
    assert resp.json()['reason'] == 'site_not_found'
    assert _isolated.conn.list_for_user('github:1') == []


def test_connect_unauthenticated_is_401(monkeypatch):
    resp = _client(monkeypatch, user_id=None).post(
        '/api/v1/web/git/github/connect',
        json={'installationId': '900', 'repoId': '101', 'repoFullName': 'me/site',
              'branch': 'main', 'siteSlug': 'mysite'},
    )
    assert resp.status_code == 401


# --------------------------------------------------------------------------
# /connections (owner-scoped, github-only)
# --------------------------------------------------------------------------


def test_connections_list_is_owner_scoped_and_github_only(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='github:1', provider='github',
        repo_full_name='me/site', repo_id='101', branch='main', site_slug='mysite',
        webhook_secret_hash='h', installation_id='900',
    ))
    # A gitlab connection owned by the same user must NOT appear in the github list.
    _isolated.conn.put(GitConnection(
        connection_id='gc_gl', user_id='github:1', provider='gitlab',
        repo_full_name='me/gl', repo_id='22', branch='main', site_slug='glsite',
        webhook_secret_hash='h',
    ))
    # Another user's github connection must NOT leak.
    _isolated.conn.put(GitConnection(
        connection_id='gc_b', user_id='github:other', provider='github',
        repo_full_name='o/site', repo_id='55', branch='main', site_slug='osite',
        webhook_secret_hash='h', installation_id='901',
    ))
    resp = _client(monkeypatch, user_id='github:1').get(
        '/api/v1/web/git/github/connections'
    )
    assert resp.status_code == 200
    ids = [c['connectionId'] for c in resp.json()['connections']]
    assert ids == ['gc_a']


# --------------------------------------------------------------------------
# PATCH /connections/{id} (toggle auto_deploy)
# --------------------------------------------------------------------------


def test_toggle_flips_auto_deploy(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='github:1', provider='github',
        repo_full_name='me/site', repo_id='101', branch='main', site_slug='mysite',
        webhook_secret_hash='h', installation_id='900', auto_deploy_enabled=True,
    ))
    resp = _client(monkeypatch, user_id='github:1').patch(
        '/api/v1/web/git/github/connections/gc_a',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 200
    assert resp.json()['connection']['autoDeployEnabled'] is False
    assert _isolated.conn.get('github:1', 'gc_a').auto_deploy_enabled is False
    # Flip it back on.
    resp = _client(monkeypatch, user_id='github:1').patch(
        '/api/v1/web/git/github/connections/gc_a',
        json={'autoDeployEnabled': True},
    )
    assert resp.status_code == 200
    assert _isolated.conn.get('github:1', 'gc_a').auto_deploy_enabled is True


def test_toggle_foreign_connection_is_404(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='github:other', provider='github',
        repo_full_name='o/site', repo_id='55', branch='main', site_slug='osite',
        webhook_secret_hash='h', installation_id='901', auto_deploy_enabled=True,
    ))
    resp = _client(monkeypatch, user_id='github:1').patch(
        '/api/v1/web/git/github/connections/gc_a',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404
    # The other user's connection is untouched.
    assert _isolated.conn.get('github:other', 'gc_a').auto_deploy_enabled is True


def test_toggle_unknown_connection_is_404(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id='github:1').patch(
        '/api/v1/web/git/github/connections/nope',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404


def test_toggle_non_github_connection_is_404(monkeypatch, _isolated):
    # A gitlab connection must not be togglable via the github route.
    _isolated.conn.put(GitConnection(
        connection_id='gc_gl', user_id='github:1', provider='gitlab',
        repo_full_name='me/gl', repo_id='22', branch='main', site_slug='glsite',
        webhook_secret_hash='h',
    ))
    resp = _client(monkeypatch, user_id='github:1').patch(
        '/api/v1/web/git/github/connections/gc_gl',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404
