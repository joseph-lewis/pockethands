"""T-G6 route tests for the GitLab connect endpoints (`gitlab_connect.py`).

Drives the router through a FastAPI `TestClient`, injecting the auth seam
(`get_user_auth`), the GitLab REST client + the user-token resolver
(`configure_gitlab_connect`), a temp connection store
(`_reset_gitlab_connect_state_for_tests`), and a temp site registry on the shared
`web_deploy` module object. FastAPI is absent on the Mac dev box, so the whole module
`importorskip`s cleanly and runs for real only in CI / the image (mirrors
`test_github_app_routes.py`).

Covers the PRD §3.2 GitLab / §4 + §5.2 surface:
  * /projects lists the mocked projects via the user's token; 401 unauthenticated;
    503 when GitLab isn't linked;
  * /connect on an OWNED site registers a push hook (right url + per-connection
    token) and stores a gitlab connection whose secret is persisted HASHED (matches
    the token sent to GitLab); 404 for a foreign/missing site; 503 when the public
    origin is unset or GitLab isn't linked;
  * /connections is owner-scoped and gitlab-only;
  * DELETE tears down the GitLab hook AND drops the record; 404 for a foreign/unknown
    connection.
"""
from __future__ import annotations

import types

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import gitlab_connect as glc  # noqa: E402
from openhands.server.routes import web_deploy as wd  # noqa: E402
from openhands.server.routes.git_connection import (  # noqa: E402
    GitConnection,
    GitConnectionRegistry,
    hash_secret,
)
from openhands.server.routes.web_registry import (  # noqa: E402
    WebRegistry,
    WebSiteRecord,
)


class _FakeUserAuth:
    def __init__(self, user_id):
        self._user_id = user_id

    async def get_user_id(self):
        return self._user_id


class _FakeGitlabClient:
    def __init__(self, projects=None, hook_payload=None):
        self._projects = projects if projects is not None else []
        self._hook_payload = hook_payload if hook_payload is not None else {'id': 77}
        self.list_calls = []
        self.create_calls = []
        self.delete_calls = []

    def list_projects(self, access_token):
        self.list_calls.append(access_token)
        return self._projects

    def create_project_hook(self, project_id, *, url, token, push_events, access_token):
        self.create_calls.append(
            {'project_id': project_id, 'url': url, 'token': token,
             'push_events': push_events, 'access_token': access_token}
        )
        return self._hook_payload

    def delete_project_hook(self, project_id, hook_id, *, access_token):
        self.delete_calls.append((project_id, hook_id, access_token))


@pytest.fixture(autouse=True)
def _isolated(tmp_path, monkeypatch):
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.example.com')
    monkeypatch.delenv('POCKETHANDS_GITLAB_API_BASE', raising=False)

    site_registry = WebRegistry(root=tmp_path / 'sites')
    wd._reset_site_registry_for_tests(site_registry)

    conn_registry = GitConnectionRegistry(root=tmp_path / 'conn')
    glc._reset_gitlab_connect_state_for_tests(conn_registry)

    client = _FakeGitlabClient()
    # Default: every user has a linked GitLab token. Individual tests override.
    glc.configure_gitlab_connect(
        client_factory=lambda: client,
        token_resolver=lambda user_id: 'glpat-xyz',
    )
    yield types.SimpleNamespace(
        site=site_registry, conn=conn_registry, client=client
    )


def _client(monkeypatch, *, user_id='gitlab:1'):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(glc, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(glc.gitlab_connect_router)
    return TestClient(app)


def _seed_site(env, *, user='gitlab:1', slug='mysite', repo='me/site'):
    env.site.put(
        WebSiteRecord(
            slug=slug, user_id=user, repo=repo, git_provider='gitlab',
            module_dir='', created_at=1.0,
        )
    )


# --------------------------------------------------------------------------
# /projects
# --------------------------------------------------------------------------


def test_projects_lists_mocked_projects(monkeypatch, _isolated):
    _isolated.client._projects = [
        {'id': 11, 'path_with_namespace': 'me/site', 'default_branch': 'main'},
    ]
    resp = _client(monkeypatch).get('/api/v1/web/git/gitlab/projects')
    assert resp.status_code == 200
    assert resp.json()['projects'] == [
        {'repoId': '11', 'repoFullName': 'me/site', 'defaultBranch': 'main'},
    ]
    assert _isolated.client.list_calls == ['glpat-xyz']


def test_projects_unauthenticated_is_401(monkeypatch):
    resp = _client(monkeypatch, user_id=None).get('/api/v1/web/git/gitlab/projects')
    assert resp.status_code == 401


def test_projects_not_linked_is_503(monkeypatch, _isolated):
    glc.configure_gitlab_connect(token_resolver=lambda user_id: None)
    resp = _client(monkeypatch).get('/api/v1/web/git/gitlab/projects')
    assert resp.status_code == 503
    assert resp.json()['reason'] == 'gitlab_not_linked'


# --------------------------------------------------------------------------
# /connect
# --------------------------------------------------------------------------


def test_connect_creates_hook_and_stores_connection(monkeypatch, _isolated):
    _seed_site(_isolated, user='gitlab:1', slug='mysite')
    resp = _client(monkeypatch, user_id='gitlab:1').post(
        '/api/v1/web/git/gitlab/connect',
        json={'repoId': '11', 'repoFullName': 'me/site', 'branch': 'main',
              'siteSlug': 'mysite'},
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body['status'] == 'connected'
    conn_pub = body['connection']
    assert conn_pub['provider'] == 'gitlab'
    assert conn_pub['branch'] == 'main'
    assert conn_pub['siteSlug'] == 'mysite'
    assert conn_pub['gitlabProjectHookId'] == '77'
    # The hook was registered at the inbound endpoint with push events on.
    assert len(_isolated.client.create_calls) == 1
    call = _isolated.client.create_calls[0]
    assert call['project_id'] == '11'
    assert call['url'] == 'https://oh.example.com/api/v1/web/git-hook/gitlab'
    assert call['push_events'] is True
    assert call['access_token'] == 'glpat-xyz'
    # The secret sent to GitLab is persisted HASHED only, and verifies inbound.
    stored = _isolated.conn.get('gitlab:1', conn_pub['connectionId'])
    assert stored is not None
    sent_token = call['token']
    assert stored.webhook_secret_hash == hash_secret(sent_token)
    assert stored.webhook_secret_hash != sent_token  # never stored plaintext
    assert GitConnectionRegistry.secret_matches(stored, sent_token)


def test_connect_foreign_site_is_404(monkeypatch, _isolated):
    # Site owned by another user — caller can't connect it.
    _seed_site(_isolated, user='gitlab:other', slug='mysite')
    resp = _client(monkeypatch, user_id='gitlab:1').post(
        '/api/v1/web/git/gitlab/connect',
        json={'repoId': '11', 'repoFullName': 'me/site', 'branch': 'main',
              'siteSlug': 'mysite'},
    )
    assert resp.status_code == 404
    assert not _isolated.client.create_calls


def test_connect_missing_site_is_404(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id='gitlab:1').post(
        '/api/v1/web/git/gitlab/connect',
        json={'repoId': '11', 'repoFullName': 'me/site', 'branch': 'main',
              'siteSlug': 'nope'},
    )
    assert resp.status_code == 404
    assert not _isolated.client.create_calls


def test_connect_unconfigured_origin_is_503(monkeypatch, _isolated):
    monkeypatch.delenv('OPENHANDS_PUBLIC_BASE_URL', raising=False)
    _seed_site(_isolated, user='gitlab:1', slug='mysite')
    resp = _client(monkeypatch, user_id='gitlab:1').post(
        '/api/v1/web/git/gitlab/connect',
        json={'repoId': '11', 'repoFullName': 'me/site', 'branch': 'main',
              'siteSlug': 'mysite'},
    )
    assert resp.status_code == 503
    assert resp.json()['reason'] == 'public_origin_unconfigured'
    assert not _isolated.client.create_calls


def test_connect_not_linked_is_503(monkeypatch, _isolated):
    glc.configure_gitlab_connect(token_resolver=lambda user_id: None)
    _seed_site(_isolated, user='gitlab:1', slug='mysite')
    resp = _client(monkeypatch, user_id='gitlab:1').post(
        '/api/v1/web/git/gitlab/connect',
        json={'repoId': '11', 'repoFullName': 'me/site', 'branch': 'main',
              'siteSlug': 'mysite'},
    )
    assert resp.status_code == 503
    assert resp.json()['reason'] == 'gitlab_not_linked'
    assert not _isolated.client.create_calls


# --------------------------------------------------------------------------
# /connections (owner-scoped, gitlab-only)
# --------------------------------------------------------------------------


def test_connections_list_is_owner_scoped_and_gitlab_only(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='gitlab:1', provider='gitlab',
        repo_full_name='me/site', repo_id='11', branch='main', site_slug='mysite',
        webhook_secret_hash='h',
    ))
    # A github connection owned by the same user must NOT appear in the gitlab list.
    _isolated.conn.put(GitConnection(
        connection_id='gc_gh', user_id='gitlab:1', provider='github',
        repo_full_name='me/gh', repo_id='99', branch='main', site_slug='ghsite',
        webhook_secret_hash='h',
    ))
    # Another user's gitlab connection must NOT leak.
    _isolated.conn.put(GitConnection(
        connection_id='gc_b', user_id='gitlab:other', provider='gitlab',
        repo_full_name='o/site', repo_id='22', branch='main', site_slug='osite',
        webhook_secret_hash='h',
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').get(
        '/api/v1/web/git/gitlab/connections'
    )
    assert resp.status_code == 200
    ids = [c['connectionId'] for c in resp.json()['connections']]
    assert ids == ['gc_a']


# --------------------------------------------------------------------------
# DELETE /connections/{id}
# --------------------------------------------------------------------------


def test_disconnect_tears_down_hook_and_drops_record(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='gitlab:1', provider='gitlab',
        repo_full_name='me/site', repo_id='11', branch='main', site_slug='mysite',
        webhook_secret_hash='h', gitlab_project_hook_id='77',
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').delete(
        '/api/v1/web/git/gitlab/connections/gc_a'
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'disconnected'
    assert body['hookRemoved'] is True
    # The GitLab project hook was deleted with the user's token...
    assert _isolated.client.delete_calls == [('11', '77', 'glpat-xyz')]
    # ...and the local record is gone (so no further deploys can resolve it).
    assert _isolated.conn.get('gitlab:1', 'gc_a') is None


def test_disconnect_foreign_connection_is_404(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='gitlab:other', provider='gitlab',
        repo_full_name='o/site', repo_id='22', branch='main', site_slug='osite',
        webhook_secret_hash='h', gitlab_project_hook_id='5',
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').delete(
        '/api/v1/web/git/gitlab/connections/gc_a'
    )
    assert resp.status_code == 404
    assert not _isolated.client.delete_calls
    # The other user's connection is untouched.
    assert _isolated.conn.get('gitlab:other', 'gc_a') is not None


def test_disconnect_unknown_connection_is_404(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id='gitlab:1').delete(
        '/api/v1/web/git/gitlab/connections/nope'
    )
    assert resp.status_code == 404


# --------------------------------------------------------------------------
# PATCH /connections/{id} (toggle auto_deploy)
# --------------------------------------------------------------------------


def test_toggle_flips_auto_deploy(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='gitlab:1', provider='gitlab',
        repo_full_name='me/site', repo_id='11', branch='main', site_slug='mysite',
        webhook_secret_hash='h', gitlab_project_hook_id='77',
        auto_deploy_enabled=True,
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').patch(
        '/api/v1/web/git/gitlab/connections/gc_a',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'updated'
    assert body['connection']['autoDeployEnabled'] is False
    assert _isolated.conn.get('gitlab:1', 'gc_a').auto_deploy_enabled is False
    # Flip back on.
    resp = _client(monkeypatch, user_id='gitlab:1').patch(
        '/api/v1/web/git/gitlab/connections/gc_a',
        json={'autoDeployEnabled': True},
    )
    assert resp.status_code == 200
    assert _isolated.conn.get('gitlab:1', 'gc_a').auto_deploy_enabled is True


def test_toggle_foreign_connection_is_404(monkeypatch, _isolated):
    _isolated.conn.put(GitConnection(
        connection_id='gc_a', user_id='gitlab:other', provider='gitlab',
        repo_full_name='o/site', repo_id='22', branch='main', site_slug='osite',
        webhook_secret_hash='h', auto_deploy_enabled=True,
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').patch(
        '/api/v1/web/git/gitlab/connections/gc_a',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404
    assert _isolated.conn.get('gitlab:other', 'gc_a').auto_deploy_enabled is True


def test_toggle_non_gitlab_connection_is_404(monkeypatch, _isolated):
    # A github connection must not be togglable via the gitlab route.
    _isolated.conn.put(GitConnection(
        connection_id='gc_gh', user_id='gitlab:1', provider='github',
        repo_full_name='me/gh', repo_id='99', branch='main', site_slug='ghsite',
        webhook_secret_hash='h', installation_id='900',
    ))
    resp = _client(monkeypatch, user_id='gitlab:1').patch(
        '/api/v1/web/git/gitlab/connections/gc_gh',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404


def test_toggle_unknown_connection_is_404(monkeypatch, _isolated):
    resp = _client(monkeypatch, user_id='gitlab:1').patch(
        '/api/v1/web/git/gitlab/connections/nope',
        json={'autoDeployEnabled': False},
    )
    assert resp.status_code == 404
