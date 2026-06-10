"""Endpoint tests for the six `/api/v1/git/*` routes (PRD §11.7).

Drives the router through a FastAPI `TestClient`, injecting the auth seam
(`get_user_auth`), the work-dir resolver (`configure_git_ops`), and a FAKE
`make_git_runner` so nothing here needs real git, a real sandbox, or the network.
The deployed image runs the same router against the real seams; a HUMAN triggers
the WSL rebuild (runbook §2.5). On the Mac host FastAPI may be absent, so this
module `importorskip`s cleanly and is exercised for real only in CI / the image.
"""
from __future__ import annotations

import tempfile
from pathlib import Path
from typing import Optional, Sequence

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import git_ops as g  # noqa: E402
from openhands.server.routes.git_ops import GitResult  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _FakeGit:
    def __init__(self, responses=None):
        self.responses = responses or {}
        self.calls: list[list[str]] = []

    def __call__(self, args: Sequence[str]) -> GitResult:
        argv = list(args)
        self.calls.append(argv)
        for prefix, result in self.responses.items():
            if tuple(argv[: len(prefix)]) == prefix:
                return result
        return GitResult(0)


_REPO_OK = {('rev-parse', '--is-inside-work-tree'): GitResult(0, stdout='true\n')}


@pytest.fixture()
def workdir(tmp_path) -> str:
    d = tmp_path / 'sandbox'
    d.mkdir()
    return str(d)


def _make_client(
    monkeypatch,
    *,
    user_id: Optional[str] = 'joseph-lewis',
    work_dir: str,
    git: Optional[_FakeGit] = None,
    resolver=None,
) -> TestClient:
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(g, 'get_user_auth', _fake_get_user_auth)

    if git is not None:
        monkeypatch.setattr(g, 'make_git_runner', lambda wd: git)

    g.configure_git_ops(
        work_dir_resolver=resolver or (lambda uid, cid: work_dir)
    )

    app = FastAPI()
    app.include_router(g.git_ops_router)
    return TestClient(app)


# --------------------------------------------------------------------------
# auth / resolver gating
# --------------------------------------------------------------------------


def test_unauthenticated_is_401(monkeypatch, workdir):
    client = _make_client(monkeypatch, user_id=None, work_dir=workdir)
    resp = client.post('/api/v1/git/pull', json={'conversation_id': 'c-1'})
    assert resp.status_code == 401


def test_missing_sandbox_is_404(monkeypatch, workdir):
    client = _make_client(
        monkeypatch, work_dir=workdir, resolver=lambda uid, cid: '/no/such/dir/xyz'
    )
    resp = client.post('/api/v1/git/pull', json={'conversation_id': 'c-1'})
    assert resp.status_code == 404
    assert resp.json()['detail']['reason'] == 'no_sandbox'


def test_empty_conversation_id_is_422(monkeypatch, workdir):
    client = _make_client(monkeypatch, work_dir=workdir)
    resp = client.post('/api/v1/git/pull', json={'conversation_id': '   '})
    assert resp.status_code == 422


def test_resolver_receives_user_and_conversation(monkeypatch, workdir):
    seen = {}

    def resolver(uid, cid):
        seen.update(uid=uid, cid=cid)
        return workdir

    git = _FakeGit({**_REPO_OK, ('pull',): GitResult(0, stdout='ok')})
    client = _make_client(monkeypatch, work_dir=workdir, git=git, resolver=resolver)
    client.post('/api/v1/git/pull', json={'conversation_id': 'conv-42'})
    assert seen == {'uid': 'joseph-lewis', 'cid': 'conv-42'}


# --------------------------------------------------------------------------
# happy paths
# --------------------------------------------------------------------------


def test_pull_ok(monkeypatch, workdir):
    git = _FakeGit({**_REPO_OK, ('pull',): GitResult(0, stdout='Already up to date.')})
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.post('/api/v1/git/pull', json={'conversation_id': 'c-1'})
    assert resp.status_code == 200 and resp.json()['ok'] is True


def test_push_ok(monkeypatch, workdir):
    git = _FakeGit(
        {
            **_REPO_OK,
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='ralph/9\n'),
            ('push',): GitResult(0),
        }
    )
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.post('/api/v1/git/push', json={'conversation_id': 'c-1'})
    assert resp.status_code == 200 and resp.json()['branch'] == 'ralph/9'


def test_diff_ok(monkeypatch, workdir):
    git = _FakeGit(
        {
            **_REPO_OK,
            ('diff', '--numstat'): GitResult(0, stdout='4\t1\tlib/a.dart\n'),
            ('rev-list', '--count'): GitResult(0, stdout='2\n'),
        }
    )
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.get(
        '/api/v1/git/diff',
        params={'conversation_id': 'c-1', 'source_branch': 'ralph/9', 'target_branch': 'main'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['commit_count'] == 2 and body['insertions'] == 4


def test_branches_search_ok(monkeypatch, workdir):
    git = _FakeGit(
        {**_REPO_OK, ('for-each-ref',): GitResult(0, stdout='main\nralph/9\n')}
    )
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.get('/api/v1/git/branches/search', params={'conversation_id': 'c-1'})
    assert resp.status_code == 200
    assert resp.json()['branches'] == ['main', 'ralph/9']


# --------------------------------------------------------------------------
# structured {reason, detail} errors (NEVER a bare 5xx for a git failure)
# --------------------------------------------------------------------------


def test_push_non_ff_returns_structured_409(monkeypatch, workdir):
    git = _FakeGit(
        {
            **_REPO_OK,
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='ralph/9\n'),
            ('push',): GitResult(1, stderr='! [rejected] (non-fast-forward)'),
        }
    )
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.post('/api/v1/git/push', json={'conversation_id': 'c-1'})
    assert resp.status_code == 409
    body = resp.json()
    assert body['reason'] == 'non_fast_forward'
    assert 'detail' in body


def test_merge_into_protected_returns_409(monkeypatch, workdir):
    monkeypatch.delenv('POCKETHANDS_GIT_OPS_ALLOW_PROTECTED', raising=False)
    git = _FakeGit(_REPO_OK)
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    resp = client.post(
        '/api/v1/git/merge',
        json={'conversation_id': 'c-1', 'source_branch': 'ralph/9', 'target_branch': 'main'},
    )
    assert resp.status_code == 409
    assert resp.json()['reason'] == 'protected_branch'


def test_pull_request_unconfigured_opener_returns_503(monkeypatch, workdir):
    # The default PR opener is unconfigured → structured 503, never a crash.
    git = _FakeGit(
        {
            **_REPO_OK,
            ('push',): GitResult(0),
            ('remote', 'get-url'): GitResult(0, stdout='git@github.com:o/r.git\n'),
        }
    )
    client = _make_client(monkeypatch, work_dir=workdir, git=git)
    # ensure the module default opener is the unconfigured one
    monkeypatch.setattr(g, '_pr_opener', g._unconfigured_pr_opener)
    resp = client.post(
        '/api/v1/git/pull-request',
        json={'conversation_id': 'c-1', 'source_branch': 'ralph/9', 'target_branch': 'develop'},
    )
    assert resp.status_code == 503
    assert resp.json()['reason'] == 'pr_opener_unconfigured'


# --------------------------------------------------------------------------
# per-user isolation: no cross-user repo / token leakage (PRD §2.6 final AC)
# --------------------------------------------------------------------------


def test_create_remote_passes_authenticated_user_to_creator(monkeypatch, workdir):
    # The create-remote endpoint must hand the AUTHENTICATED user's id to the
    # repo creator so the creator resolves THAT user's own provider token —
    # never a shared/other user's (no cross-user token leakage).
    from openhands.server.routes.git_ops import CreatedRemote

    seen = {}

    def fake_create(user_id, provider, name):
        seen.update(user_id=user_id, provider=provider, name=name)
        return CreatedRemote(provider=provider, full_name=f'{user_id}/{name}',
                             clone_url=f'https://github.com/{user_id}/{name}.git')

    git = _FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('status', '--porcelain'): GitResult(0, stdout=''),
            ('remote',): GitResult(0, stdout=''),
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='J\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@x\n'),
            ('push',): GitResult(0),
        }
    )

    async def _fake_get_user_auth(request):
        return _FakeUserAuth('user-A')

    monkeypatch.setattr(g, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(g, 'make_git_runner', lambda wd: git)
    g.configure_git_ops(work_dir_resolver=lambda uid, cid: workdir, repo_creator=fake_create)

    app = FastAPI()
    app.include_router(g.git_ops_router)
    client = TestClient(app)
    resp = client.post(
        '/api/v1/git/create-remote',
        json={'conversation_id': 'c-1', 'name': 'my-app', 'provider': 'github'},
    )
    assert resp.status_code == 200
    # The creator saw the JWT-authenticated caller's id, not anything from the body.
    assert seen['user_id'] == 'user-A'
    assert resp.json()['repo_full_name'] == 'user-A/my-app'


def test_resolver_is_user_scoped_no_cross_user_sandbox(monkeypatch, workdir):
    # A user can only ever reach a sandbox keyed on (their own user_id, cid).
    # Simulate a per-user store: user-A owns conv-1; user-B does NOT. When user-B
    # asks for conv-1 the resolver finds nothing for (user-B, conv-1) → 404
    # no_sandbox. There is no path by which user-B touches user-A's repo.
    owned = {('user-A', 'conv-1'): workdir}

    def resolver(uid, cid):
        try:
            return owned[(uid, cid)]
        except KeyError:
            raise FileNotFoundError(cid)

    # user-B tries to reach user-A's conversation → blocked.
    async def _auth_b(request):
        return _FakeUserAuth('user-B')

    monkeypatch.setattr(g, 'get_user_auth', _auth_b)
    g.configure_git_ops(work_dir_resolver=resolver)
    app = FastAPI()
    app.include_router(g.git_ops_router)
    resp = TestClient(app).post('/api/v1/git/pull', json={'conversation_id': 'conv-1'})
    assert resp.status_code == 404
    assert resp.json()['detail']['reason'] == 'no_sandbox'

    # The legitimate owner (user-A) resolves fine for the same conversation id.
    git = _FakeGit({**_REPO_OK, ('pull',): GitResult(0, stdout='ok')})

    async def _auth_a(request):
        return _FakeUserAuth('user-A')

    monkeypatch.setattr(g, 'get_user_auth', _auth_a)
    monkeypatch.setattr(g, 'make_git_runner', lambda wd: git)
    g.configure_git_ops(work_dir_resolver=resolver)
    app2 = FastAPI()
    app2.include_router(g.git_ops_router)
    resp2 = TestClient(app2).post('/api/v1/git/pull', json={'conversation_id': 'conv-1'})
    assert resp2.status_code == 200


def test_pull_request_wired_opener_returns_url(monkeypatch, workdir):
    git = _FakeGit(
        {
            **_REPO_OK,
            ('push',): GitResult(0),
            ('remote', 'get-url'): GitResult(0, stdout='git@github.com:o/r.git\n'),
        }
    )

    def fake_open(info, src, tgt, title, body):
        return 'https://github.com/o/r/pull/3'

    async def _fake_get_user_auth(request):
        return _FakeUserAuth('joseph-lewis')

    monkeypatch.setattr(g, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(g, 'make_git_runner', lambda wd: git)
    g.configure_git_ops(work_dir_resolver=lambda uid, cid: workdir, pr_opener=fake_open)

    app = FastAPI()
    app.include_router(g.git_ops_router)
    client = TestClient(app)
    resp = client.post(
        '/api/v1/git/pull-request',
        json={'conversation_id': 'c-1', 'source_branch': 'ralph/9', 'target_branch': 'develop'},
    )
    assert resp.status_code == 200
    assert resp.json()['url'].endswith('/pull/3')
