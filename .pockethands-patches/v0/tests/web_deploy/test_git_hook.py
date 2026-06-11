"""T-G4 tests for the inbound git-push auto-deploy webhook (`web_git_hook.py`).

Exercises the endpoint wiring the PRD §3.3 / T-G4 acceptance row demands:

  * a valid GitHub push enqueues a `git_push` deploy (202);
  * a bad GitHub signature → 401 (no deploy);
  * a non-push event → 200 no-op (so the provider doesn't disable the hook);
  * an unknown repo/branch → 200 no-op;
  * a replayed delivery id is deduped (second call → 200 duplicate, one deploy);
  * a cross-user forge (connection owned by A pointing at B's slug) → 403;
  * GitLab: a valid `X-Gitlab-Token` push enqueues; a bad token → 401.

The real build pipeline is already covered by `test_run_deploy.py`; here we
monkeypatch `web_deploy.run_deploy` with a recorder so each case asserts the
ENDPOINT's verify/filter/resolve/idempotency/ownership/enqueue behaviour without
scheduling real async builds. FastAPI is absent on the Mac dev box, so the whole
module skips locally (mirrors the other route-level tests) and runs in CI.
"""
from __future__ import annotations

import hashlib
import hmac
import json
from types import SimpleNamespace

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import web_deploy as wd  # noqa: E402
from openhands.server.routes import web_git_hook as gh  # noqa: E402
from openhands.server.routes.git_connection import (  # noqa: E402
    GitConnection,
    GitConnectionRegistry,
    hash_secret,
)
from openhands.server.routes.web_registry import (  # noqa: E402
    WebRegistry,
    WebSiteRecord,
)


_GH_SECRET = 'gh-app-secret'


@pytest.fixture
def recorder():
    """A stand-in for `run_deploy` that records its kwargs (no async build)."""

    class _Recorder:
        def __init__(self) -> None:
            self.calls: list[dict] = []

        def __call__(self, **kwargs):
            self.calls.append(kwargs)
            return SimpleNamespace(
                deploy_id=f'dep_{len(self.calls)}',
                slug=kwargs['site_slug'],
                status='queued',
                trigger=kwargs['trigger'],
                actor=kwargs['actor'],
                ref=kwargs['ref'],
            )

    return _Recorder()


@pytest.fixture(autouse=True)
def _isolated(tmp_path, monkeypatch, recorder):
    """Fresh roots + registries + a recording run_deploy for every case."""
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET', _GH_SECRET)
    wd._reset_deploy_registry_for_tests()
    site_registry = WebRegistry(root=tmp_path / 'sites')
    wd._reset_site_registry_for_tests(site_registry)
    monkeypatch.setattr(wd, 'run_deploy', recorder)

    conn_registry = GitConnectionRegistry(root=tmp_path / 'conn')
    gh._reset_git_hook_state_for_tests(conn_registry)

    yield SimpleNamespace(
        site=site_registry, conn=conn_registry, recorder=recorder
    )


def _client() -> TestClient:
    app = FastAPI()
    app.include_router(gh.web_git_hook_router)
    return TestClient(app)


# --------------------------------------------------------------------------
# Seed + payload helpers
# --------------------------------------------------------------------------


def _seed(
    env,
    *,
    user='github:1',
    provider='github',
    repo_id='12345',
    branch='main',
    slug='mysite',
    repo='owner/site',
    secret='conn-secret',
    site_user=None,
):
    """Create an owned site + a connection that points at it.

    ``site_user`` defaults to ``user`` (the happy path); set it to a DIFFERENT
    user to model the cross-user forge (connection owned by ``user`` pointing at
    a slug owned by ``site_user``).
    """
    env.site.put(
        WebSiteRecord(
            slug=slug,
            user_id=(site_user or user),
            repo=repo,
            git_provider=provider,
            ref=branch,
            module_dir='web',
        )
    )
    conn = GitConnection(
        connection_id='gc_1',
        user_id=user,
        provider=provider,
        repo_full_name=repo,
        repo_id=repo_id,
        branch=branch,
        site_slug=slug,
        webhook_secret_hash=hash_secret(secret),
        created_at=1000.0,
    )
    env.conn.put(conn)
    return conn


def _gh_body(*, repo_id='12345', branch='main', commit='abc123def', repo='owner/site',
             pusher='alice') -> bytes:
    return json.dumps({
        'ref': f'refs/heads/{branch}',
        'after': commit,
        'repository': {'id': int(repo_id), 'full_name': repo},
        'pusher': {'name': pusher},
    }).encode('utf-8')


def _gh_headers(raw: bytes, *, secret=_GH_SECRET, event='push', delivery='d-1'):
    sig = 'sha256=' + hmac.new(secret.encode(), raw, hashlib.sha256).hexdigest()
    return {
        'X-GitHub-Event': event,
        'X-Hub-Signature-256': sig,
        'X-GitHub-Delivery': delivery,
        'Content-Type': 'application/json',
    }


def _gl_body(*, repo_id='777', branch='main', commit='deadbeefcafe',
             repo='owner/proj', user='bob') -> bytes:
    return json.dumps({
        'object_kind': 'push',
        'ref': f'refs/heads/{branch}',
        'checkout_sha': commit,
        'project': {'id': int(repo_id), 'path_with_namespace': repo},
        'user_username': user,
    }).encode('utf-8')


def _gl_headers(*, token='conn-secret', event='Push Hook', uuid='u-1'):
    return {
        'X-Gitlab-Event': event,
        'X-Gitlab-Token': token,
        'X-Gitlab-Event-UUID': uuid,
        'Content-Type': 'application/json',
    }


# --------------------------------------------------------------------------
# GitHub
# --------------------------------------------------------------------------


def test_github_valid_push_enqueues_git_push_deploy(_isolated):
    env = _isolated
    _seed(env)
    raw = _gh_body(commit='abc123def', pusher='alice')

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 202
    body = resp.json()
    assert body['status'] == 'accepted'
    assert body['slug'] == 'mysite'
    assert body['connectionId'] == 'gc_1'
    # The endpoint reused the shared run_deploy with the pushed commit as ref,
    # the owner from the connection ROW, and trigger=git_push.
    assert len(env.recorder.calls) == 1
    call = env.recorder.calls[0]
    assert call['trigger'] == 'git_push'
    assert call['user_id'] == 'github:1'
    assert call['provider'] == 'github'
    assert call['site_slug'] == 'mysite'
    assert call['ref'] == 'abc123def'
    assert call['actor'] == 'alice'
    assert call['repo'] == 'owner/site'
    assert call['module_dir'] == 'web'


def test_github_bad_signature_is_401_and_no_deploy(_isolated):
    env = _isolated
    _seed(env)
    raw = _gh_body()
    headers = _gh_headers(raw)
    headers['X-Hub-Signature-256'] = 'sha256=' + '0' * 64  # forged

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=headers
    )

    assert resp.status_code == 401
    assert not env.recorder.calls


def test_github_missing_app_secret_is_503(_isolated, monkeypatch):
    env = _isolated
    _seed(env)
    monkeypatch.delenv('POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET', raising=False)
    raw = _gh_body()

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 503
    assert not env.recorder.calls


def test_github_non_push_event_is_noop(_isolated):
    env = _isolated
    _seed(env)
    raw = _gh_body()

    resp = _client().post(
        '/api/v1/web/git-hook/github',
        content=raw,
        headers=_gh_headers(raw, event='pull_request'),
    )

    assert resp.status_code == 200
    assert resp.json()['status'] == 'ignored'
    assert not env.recorder.calls


def test_github_unknown_repo_is_noop(_isolated):
    env = _isolated
    _seed(env)  # connection for repo_id 12345
    raw = _gh_body(repo_id='99999')  # different repo → no connection

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 200
    assert resp.json()['reason'] == 'no_matching_connection'
    assert not env.recorder.calls


def test_github_unknown_branch_is_noop(_isolated):
    env = _isolated
    _seed(env, branch='main')
    raw = _gh_body(branch='feature-x')  # connection listens on main only

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 200
    assert not env.recorder.calls


def test_github_replayed_delivery_is_deduped(_isolated):
    env = _isolated
    _seed(env)
    raw = _gh_body()
    client = _client()
    headers = _gh_headers(raw, delivery='same-delivery')

    first = client.post('/api/v1/web/git-hook/github', content=raw, headers=headers)
    second = client.post('/api/v1/web/git-hook/github', content=raw, headers=headers)

    assert first.status_code == 202
    assert second.status_code == 200
    assert second.json()['status'] == 'duplicate'
    # Only the first delivery enqueued a deploy.
    assert len(env.recorder.calls) == 1


def test_cross_user_forge_is_403_and_no_deploy(_isolated):
    env = _isolated
    # Connection owned by user A, but its slug is owned by user B (forge).
    _seed(env, user='github:A', site_user='github:B')
    raw = _gh_body()

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 403
    assert not env.recorder.calls


def test_github_disabled_connection_is_noop(_isolated):
    env = _isolated
    conn = _seed(env)
    conn.auto_deploy_enabled = False
    env.conn.put(conn)
    raw = _gh_body()

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 200
    assert resp.json()['reason'] == 'no_matching_connection'
    assert not env.recorder.calls


def test_github_coalesces_when_owner_has_inflight(_isolated, monkeypatch):
    """A push that lands while a deploy is running is coalesced, not dropped (T-G7).

    The per-user in-flight cap holds back an immediate deploy (so no two run for
    the same slug), but the LATEST commit is queued on the deploy registry's
    coalesce queue to be re-fired when the in-flight deploy finishes.
    """
    env = _isolated
    _seed(env)
    monkeypatch.setattr(
        wd._deploy_registry, 'user_has_inflight', lambda uid: True
    )
    raw = _gh_body(commit='abc123def', pusher='alice')

    resp = _client().post(
        '/api/v1/web/git-hook/github', content=raw, headers=_gh_headers(raw)
    )

    assert resp.status_code == 202
    assert resp.json()['status'] == 'coalesced'
    # No immediate deploy (capped); the pushed commit is queued for re-fire.
    assert not env.recorder.calls
    pending = wd._deploy_registry.pop_coalesced_for_user('github:1')
    assert len(pending) == 1
    queued = pending[0]
    assert queued['ref'] == 'abc123def'
    assert queued['site_slug'] == 'mysite'
    assert queued['repo'] == 'owner/site'
    assert queued['module_dir'] == 'web'
    assert queued['trigger'] == 'git_push'
    assert queued['actor'] == 'alice'


def test_github_coalesce_keeps_only_latest_commit(_isolated, monkeypatch):
    """A rapid burst during an in-flight deploy collapses to the LATEST commit (T-G7)."""
    env = _isolated
    _seed(env)
    monkeypatch.setattr(
        wd._deploy_registry, 'user_has_inflight', lambda uid: True
    )
    client = _client()

    raw1 = _gh_body(commit='aaa111')
    raw2 = _gh_body(commit='bbb222')  # newer push to the same branch/slug
    r1 = client.post('/api/v1/web/git-hook/github', content=raw1,
                     headers=_gh_headers(raw1, delivery='d-a'))
    r2 = client.post('/api/v1/web/git-hook/github', content=raw2,
                     headers=_gh_headers(raw2, delivery='d-b'))

    assert r1.json()['status'] == 'coalesced'
    assert r2.json()['status'] == 'coalesced'
    assert not env.recorder.calls
    # Both pushes targeted the same slug → one queued entry, the latest commit.
    pending = wd._deploy_registry.pop_coalesced_for_user('github:1')
    assert len(pending) == 1
    assert pending[0]['ref'] == 'bbb222'


# --------------------------------------------------------------------------
# GitLab
# --------------------------------------------------------------------------


def test_gitlab_valid_push_enqueues_git_push_deploy(_isolated):
    env = _isolated
    _seed(env, user='gitlab:9', provider='gitlab', repo_id='777',
          slug='glsite', repo='owner/proj', secret='conn-secret')
    raw = _gl_body(repo_id='777', commit='deadbeefcafe', user='bob')

    resp = _client().post(
        '/api/v1/web/git-hook/gitlab', content=raw, headers=_gl_headers()
    )

    assert resp.status_code == 202
    assert resp.json()['status'] == 'accepted'
    assert len(env.recorder.calls) == 1
    call = env.recorder.calls[0]
    assert call['trigger'] == 'git_push'
    assert call['provider'] == 'gitlab'
    assert call['user_id'] == 'gitlab:9'
    assert call['ref'] == 'deadbeefcafe'
    assert call['actor'] == 'bob'


def test_gitlab_bad_token_is_401_and_no_deploy(_isolated):
    env = _isolated
    _seed(env, user='gitlab:9', provider='gitlab', repo_id='777',
          slug='glsite', repo='owner/proj', secret='conn-secret')
    raw = _gl_body(repo_id='777')

    resp = _client().post(
        '/api/v1/web/git-hook/gitlab',
        content=raw,
        headers=_gl_headers(token='wrong-token'),
    )

    assert resp.status_code == 401
    assert not env.recorder.calls


def test_gitlab_non_push_event_is_noop(_isolated):
    env = _isolated
    _seed(env, user='gitlab:9', provider='gitlab', repo_id='777', slug='glsite')
    body = json.dumps({'object_kind': 'tag_push', 'ref': 'refs/tags/v1',
                       'project': {'id': 777}}).encode()

    resp = _client().post(
        '/api/v1/web/git-hook/gitlab',
        content=body,
        headers=_gl_headers(event='Tag Push Hook'),
    )

    assert resp.status_code == 200
    assert resp.json()['status'] == 'ignored'
    assert not env.recorder.calls


# --------------------------------------------------------------------------
# Provider routing
# --------------------------------------------------------------------------


def test_unknown_provider_is_404(_isolated):
    resp = _client().post(
        '/api/v1/web/git-hook/bitbucket', content=b'{}',
        headers={'Content-Type': 'application/json'},
    )
    assert resp.status_code == 404
