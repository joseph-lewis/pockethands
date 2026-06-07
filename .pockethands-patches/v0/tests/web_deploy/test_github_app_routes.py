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
from openhands.server.routes.github_app_flow import (  # noqa: E402
    GithubInstallation,
    GithubInstallationRegistry,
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
    ga._reset_github_app_state_for_tests(reg)
    client = _FakeGithubClient()
    ga.configure_github_app(client_factory=lambda: client, jwt_signer=_fake_signer)
    yield types.SimpleNamespace(reg=reg, client=client)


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
