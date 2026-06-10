"""Unit tests for the pure git-ops flow (PRD §11.7) with a FAKE git runner.

Every flow function (`do_pull` / `do_push` / `do_diff` / `do_merge` /
`do_pull_request` / `do_branches_search`) is driven through an injected
`GitRunner`, so these tests script the `git` responses with `FakeGit` and assert
the structured result / `GitOpError` contract — zero real subprocesses, zero
network. The deployed OpenHands server image runs the SAME code against the real
`make_git_runner`; a HUMAN triggers the WSL rebuild (runbook §2.5) for it to go
live. On the Mac host FastAPI is absent but this module needs only the pure
overlay, so it runs for real here too.
"""
from __future__ import annotations

from typing import Sequence

import pytest

from openhands.server.routes.git_ops_flow import (
    CreatedRemote,
    GitOpError,
    GitResult,
    RemoteInfo,
    do_branches_search,
    do_create_remote,
    do_diff,
    do_local_init,
    do_local_status,
    do_merge,
    do_pull,
    do_pull_request,
    do_push,
    parse_numstat,
    parse_remote,
    unconfigured_repo_creator,
)


class FakeGit:
    """A scripted `GitRunner`. `responses` maps a matched-prefix tuple of argv
    tokens to a `GitResult`; unmatched calls return `GitResult(0)`. Records every
    invocation in `calls` for assertions."""

    def __init__(self, responses: dict[tuple[str, ...], GitResult] | None = None):
        self.responses = responses or {}
        self.calls: list[list[str]] = []

    def __call__(self, args: Sequence[str]) -> GitResult:
        argv = list(args)
        self.calls.append(argv)
        for prefix, result in self.responses.items():
            if tuple(argv[: len(prefix)]) == prefix:
                return result
        return GitResult(0, stdout='', stderr='')

    def ran(self, *prefix: str) -> bool:
        return any(tuple(c[: len(prefix)]) == prefix for c in self.calls)


_REPO_OK = {('rev-parse', '--is-inside-work-tree'): GitResult(0, stdout='true\n')}


# --------------------------------------------------------------------------
# numstat + remote parsing
# --------------------------------------------------------------------------


def test_parse_numstat_handles_text_and_binary_and_junk():
    out = parse_numstat('3\t1\tlib/a.dart\n-\t-\timg/logo.png\n\ngarbage line\n')
    assert [f.path for f in out] == ['lib/a.dart', 'img/logo.png']
    assert out[0].added == 3 and out[0].deleted == 1 and out[0].binary is False
    assert out[1].binary is True and out[1].added == 0 and out[1].deleted == 0


@pytest.mark.parametrize(
    'url,provider,path',
    [
        ('https://github.com/joseph/openhand.git', 'github', 'joseph/openhand'),
        ('git@github.com:joseph/openhand.git', 'github', 'joseph/openhand'),
        ('https://gitlab.com/group/sub/repo.git', 'gitlab', 'group/sub/repo'),
        ('git@gitlab.example.com:team/app.git', 'gitlab', 'team/app'),
        ('https://git.acme.io/o/r', 'git.acme.io', 'o/r'),
    ],
)
def test_parse_remote(url, provider, path):
    info = parse_remote(url)
    assert info.provider == provider
    assert info.path == path


def test_parse_remote_rejects_garbage():
    with pytest.raises(GitOpError) as ei:
        parse_remote('not-a-url')
    assert ei.value.reason == 'unsupported_remote'


# --------------------------------------------------------------------------
# do_pull
# --------------------------------------------------------------------------


def test_pull_clean_returns_ok():
    git = FakeGit({**_REPO_OK, ('pull',): GitResult(0, stdout='Already up to date.\n')})
    assert do_pull(git)['ok'] is True
    assert git.ran('pull', '--rebase', '--autostash')


def test_pull_conflict_raises_pull_conflict():
    git = FakeGit({**_REPO_OK, ('pull',): GitResult(1, stderr='CONFLICT (content): merge conflict in a')})
    with pytest.raises(GitOpError) as ei:
        do_pull(git)
    assert ei.value.reason == 'pull_conflict'


def test_pull_other_failure_raises_pull_failed():
    git = FakeGit({**_REPO_OK, ('pull',): GitResult(1, stderr='fatal: no upstream configured')})
    with pytest.raises(GitOpError) as ei:
        do_pull(git)
    assert ei.value.reason == 'pull_failed'


def test_not_a_repo_raises():
    git = FakeGit({('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo')})
    with pytest.raises(GitOpError) as ei:
        do_pull(git)
    assert ei.value.reason == 'not_a_repo'


# --------------------------------------------------------------------------
# do_push (FF-only, protected guard)
# --------------------------------------------------------------------------


def test_push_current_branch_ff_ok(monkeypatch):
    git = FakeGit(
        {
            **_REPO_OK,
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='ralph/123\n'),
            ('push',): GitResult(0),
        }
    )
    res = do_push(git)
    assert res == {'ok': True, 'branch': 'ralph/123', 'remote': 'origin'}
    # NEVER --force
    assert not any('--force' in c or '-f' in c for c in git.calls)


def test_push_non_fast_forward_raises():
    git = FakeGit(
        {
            **_REPO_OK,
            ('push',): GitResult(1, stderr='! [rejected] main -> main (non-fast-forward)'),
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_push(git, 'ralph/123')
    assert ei.value.reason == 'non_fast_forward'


def test_push_protected_branch_guarded(monkeypatch):
    monkeypatch.delenv('POCKETHANDS_GIT_OPS_ALLOW_PROTECTED', raising=False)
    git = FakeGit(_REPO_OK)
    with pytest.raises(GitOpError) as ei:
        do_push(git, 'main')
    assert ei.value.reason == 'protected_branch'
    assert not git.ran('push')  # guard fires BEFORE any push


def test_push_protected_allowed_via_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_GIT_OPS_ALLOW_PROTECTED', '1')
    git = FakeGit({**_REPO_OK, ('push',): GitResult(0)})
    assert do_push(git, 'main')['ok'] is True


def test_push_invalid_branch_rejected():
    git = FakeGit(_REPO_OK)
    with pytest.raises(GitOpError) as ei:
        do_push(git, '--force')
    assert ei.value.reason == 'invalid_request'


# --------------------------------------------------------------------------
# do_diff
# --------------------------------------------------------------------------


def test_diff_with_branches_summarises_and_counts():
    git = FakeGit(
        {
            **_REPO_OK,
            ('diff', '--numstat'): GitResult(0, stdout='5\t2\tlib/a.dart\n1\t0\tREADME.md\n'),
            ('rev-list', '--count'): GitResult(0, stdout='3\n'),
        }
    )
    out = do_diff(git, 'ralph/123', 'main')
    assert out['commit_count'] == 3
    assert out['insertions'] == 6 and out['deletions'] == 2
    assert len(out['files']) == 2
    assert git.ran('diff', '--numstat', 'main...ralph/123')


def test_diff_working_tree_when_no_branches():
    git = FakeGit({**_REPO_OK, ('diff', '--numstat'): GitResult(0, stdout='2\t2\tx\n')})
    out = do_diff(git)
    assert out['commit_count'] == 0 and out['insertions'] == 2
    assert git.ran('diff', '--numstat', 'HEAD')


# --------------------------------------------------------------------------
# do_merge
# --------------------------------------------------------------------------


def test_merge_success_pushes_target():
    git = FakeGit(
        {
            **_REPO_OK,
            ('checkout',): GitResult(0),
            ('merge',): GitResult(0, stdout='Merge made by the recursive strategy.'),
            ('rev-parse', '--short', 'HEAD'): GitResult(0, stdout='abc1234\n'),
            ('push',): GitResult(0),
        }
    )
    out = do_merge(git, 'ralph/123', 'develop')
    assert out['ok'] is True and out['sha'] == 'abc1234'
    assert git.ran('merge', '--no-ff')
    assert git.ran('push', 'origin', 'develop')


def test_merge_conflict_aborts_and_raises():
    git = FakeGit(
        {
            **_REPO_OK,
            ('checkout',): GitResult(0),
            ('merge', '--no-ff'): GitResult(1, stdout='CONFLICT (content): Merge conflict in a'),
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_merge(git, 'ralph/123', 'develop')
    assert ei.value.reason == 'merge_conflict'
    assert git.ran('merge', '--abort')


def test_merge_into_protected_guarded(monkeypatch):
    monkeypatch.delenv('POCKETHANDS_GIT_OPS_ALLOW_PROTECTED', raising=False)
    git = FakeGit(_REPO_OK)
    with pytest.raises(GitOpError) as ei:
        do_merge(git, 'ralph/123', 'main')
    assert ei.value.reason == 'protected_branch'
    assert not git.ran('checkout')


# --------------------------------------------------------------------------
# do_pull_request (push source + open_pr seam)
# --------------------------------------------------------------------------


def test_pull_request_pushes_and_opens_pr():
    git = FakeGit(
        {
            **_REPO_OK,
            ('push',): GitResult(0),
            ('remote', 'get-url'): GitResult(0, stdout='git@github.com:joseph/app.git\n'),
        }
    )
    seen = {}

    def fake_open(info: RemoteInfo, src, tgt, title, body):
        seen.update(provider=info.provider, src=src, tgt=tgt, title=title)
        return 'https://github.com/joseph/app/pull/7'

    out = do_pull_request(git, 'ralph/123', 'main', open_pr=fake_open)
    assert out['url'].endswith('/pull/7')
    assert out['provider'] == 'github'
    assert seen['src'] == 'ralph/123' and seen['tgt'] == 'main'
    assert git.ran('push', 'origin', 'ralph/123')


def test_pull_request_push_rejected_does_not_open_pr():
    git = FakeGit({**_REPO_OK, ('push',): GitResult(1, stderr='! [rejected] (non-fast-forward)')})

    def boom(*a, **k):  # pragma: no cover - must NOT be called
        raise AssertionError('open_pr called after a failed push')

    with pytest.raises(GitOpError) as ei:
        do_pull_request(git, 'ralph/123', 'main', open_pr=boom)
    assert ei.value.reason == 'non_fast_forward'


def test_pull_request_opener_unconfigured_surfaces_503():
    git = FakeGit(
        {
            **_REPO_OK,
            ('push',): GitResult(0),
            ('remote', 'get-url'): GitResult(0, stdout='git@github.com:o/r.git\n'),
        }
    )

    def unconfigured(*a, **k):
        raise GitOpError('pr_opener_unconfigured', 'not configured', status=503)

    with pytest.raises(GitOpError) as ei:
        do_pull_request(git, 'ralph/1', 'main', open_pr=unconfigured)
    assert ei.value.status == 503


# --------------------------------------------------------------------------
# do_branches_search
# --------------------------------------------------------------------------


def test_branches_search_dedupes_collapses_remote_and_filters():
    git = FakeGit(
        {
            **_REPO_OK,
            ('for-each-ref',): GitResult(
                0,
                stdout='main\nralph/123\norigin/ralph/123\norigin/feature-x\norigin/HEAD\n',
            ),
        }
    )
    out = do_branches_search(git)['branches']
    assert out == ['feature-x', 'main', 'ralph/123']  # sorted, deduped, HEAD dropped

    filtered = do_branches_search(git, 'ralph')['branches']
    assert filtered == ['ralph/123']


# --------------------------------------------------------------------------
# do_local_init (local-first new project — PRD §2.6 / deliverable 6)
# --------------------------------------------------------------------------


def test_local_init_fresh_dir_inits_on_main_and_seeds_identity():
    # Not yet a repo → `rev-parse --is-inside-work-tree` fails.
    git = FakeGit(
        {
            ('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo'),
            ('config', 'user.name'): GitResult(1, stdout=''),
            ('config', 'user.email'): GitResult(1, stdout=''),
        }
    )
    out = do_local_init(git)
    assert out == {
        'ok': True,
        'initialized': True,
        'branch': 'main',
        'has_remote': False,
    }
    assert git.ran('init', '-b', 'main')
    # A fresh sandbox has no identity → we seed a repo-local one so the agent's
    # first commit doesn't fail.
    assert git.ran('config', 'user.name', 'PocketHands')
    assert git.ran('config', 'user.email', 'pockethands@localhost')


def test_local_init_is_idempotent_when_already_a_repo():
    # Already a repo → leave it completely untouched (no init, no config write).
    git = FakeGit(
        {
            **_REPO_OK,
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='feature-x\n'),
            ('remote',): GitResult(0, stdout=''),
        }
    )
    out = do_local_init(git)
    assert out == {
        'ok': True,
        'initialized': False,
        'branch': 'feature-x',
        'has_remote': False,
    }
    assert not git.ran('init')
    assert not git.ran('config', 'user.name', 'PocketHands')


def test_local_init_reports_existing_remote():
    git = FakeGit(
        {
            **_REPO_OK,
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('remote',): GitResult(0, stdout='origin\n'),
        }
    )
    out = do_local_init(git)
    assert out['initialized'] is False
    assert out['has_remote'] is True


def test_local_init_does_not_seed_identity_when_already_set():
    git = FakeGit(
        {
            ('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo'),
            ('config', 'user.name'): GitResult(0, stdout='Joseph\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@example.com\n'),
        }
    )
    do_local_init(git)
    # Existing identity is honoured — we never overwrite it.
    assert not git.ran('config', 'user.name', 'PocketHands')
    assert not git.ran('config', 'user.email', 'pockethands@localhost')


def test_local_init_falls_back_to_symbolic_ref_when_init_b_unsupported():
    # Older git: `init -b main` fails; plain `init` succeeds; HEAD is pointed at
    # the desired initial branch before the first commit.
    git = FakeGit(
        {
            ('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo'),
            ('init', '-b'): GitResult(129, stderr="unknown switch `b'"),
            ('init',): GitResult(0, stdout='Initialized empty repository'),
            ('config', 'user.name'): GitResult(1, stdout=''),
            ('config', 'user.email'): GitResult(1, stdout=''),
        }
    )
    out = do_local_init(git)
    assert out['initialized'] is True
    assert out['branch'] == 'main'
    assert git.ran('symbolic-ref', 'HEAD', 'refs/heads/main')


def test_local_init_raises_init_failed_when_init_cannot_run():
    git = FakeGit(
        {
            ('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo'),
            ('init', '-b'): GitResult(127, stderr='git: command not found'),
            ('init',): GitResult(127, stderr='git: command not found'),
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_local_init(git)
    assert ei.value.reason == 'init_failed'


# --------------------------------------------------------------------------
# do_local_status (local-first Push/Pull visibility probe — PRD §2.6)
# --------------------------------------------------------------------------


def test_local_status_not_a_repo_reports_is_repo_false():
    git = FakeGit(
        {('rev-parse', '--is-inside-work-tree'): GitResult(128, stderr='not a git repo')}
    )
    out = do_local_status(git)
    assert out['is_repo'] is False
    assert out['has_files'] is False
    assert out['has_remote'] is False
    assert out['branch'] == ''


def test_local_status_fresh_repo_no_files():
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout=''),
            ('status', '--porcelain'): GitResult(0, stdout=''),
            ('remote',): GitResult(0, stdout=''),
            ('rev-parse', '--abbrev-ref'): GitResult(0, stdout='main\n'),
        }
    )
    out = do_local_status(git)
    assert out['is_repo'] is True
    assert out['has_files'] is False
    assert out['has_remote'] is False
    assert out['branch'] == 'main'


def test_local_status_untracked_file_counts_as_files():
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout=''),
            ('status', '--porcelain'): GitResult(0, stdout='?? notes.txt\n'),
        }
    )
    assert do_local_status(git)['has_files'] is True


def test_local_status_tracked_file_counts_as_files_without_status():
    git = FakeGit({**_REPO_OK, ('ls-files',): GitResult(0, stdout='lib/main.dart\n')})
    out = do_local_status(git)
    assert out['has_files'] is True
    # Tracked files short-circuit — no need to fall back to `git status`.
    assert not git.ran('status', '--porcelain')


def test_local_status_reports_configured_remote():
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('remote',): GitResult(0, stdout='origin\n'),
        }
    )
    assert do_local_status(git)['has_remote'] is True


# --------------------------------------------------------------------------
# do_create_remote (auto-create remote + push — PRD §2.6 / deliverable 6)
# --------------------------------------------------------------------------


def _creator(provider='github', full_name='joseph/my-app', clone_url='https://github.com/joseph/my-app.git'):
    seen: dict = {}

    def create_repo(user_id, prov, name):
        seen.update(user_id=user_id, provider=prov, name=name)
        return CreatedRemote(provider=provider, full_name=full_name, clone_url=clone_url)

    create_repo.seen = seen  # type: ignore[attr-defined]
    return create_repo


def test_create_remote_commits_adds_origin_and_pushes_with_upstream():
    create_repo = _creator()
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout=''),
            # Uncommitted working files exist (fresh init) → committed before push.
            ('status', '--porcelain'): GitResult(0, stdout='?? main.py\n'),
            ('remote',): GitResult(0, stdout=''),  # no remote yet
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='Joseph\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@example.com\n'),
            ('push',): GitResult(0),
        }
    )
    out = do_create_remote(git, 'my-app', 'github', create_repo=create_repo, user_id='u-joseph')
    assert out['ok'] is True
    assert out['provider'] == 'github'
    assert out['repo_full_name'] == 'joseph/my-app'
    assert out['branch'] == 'main'
    # Working tree was committed, origin added at the created URL, pushed -u.
    assert git.ran('add', '-A')
    assert git.ran('commit', '-m', 'Initial commit')
    assert git.ran('remote', 'add', 'origin', 'https://github.com/joseph/my-app.git')
    assert git.ran('push', '-u', 'origin', 'main')
    # NEVER --force on the initial push.
    assert not any('--force' in c or '-f' in c for c in git.calls)
    # The seam was asked to create the repo with the validated name + provider,
    # scoped to the REQUESTING user's id (so it uses that user's own token).
    assert create_repo.seen == {'user_id': 'u-joseph', 'provider': 'github', 'name': 'my-app'}


def test_create_remote_rejects_empty_project():
    create_repo = _creator()
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout=''),
            ('status', '--porcelain'): GitResult(0, stdout=''),  # no files at all
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_create_remote(git, 'app', 'github', create_repo=create_repo, user_id='u-joseph')
    assert ei.value.reason == 'empty_project'
    # Never created the repo / pushed an empty project.
    assert not git.ran('remote', 'add')
    assert not git.ran('push')


def test_create_remote_rejects_when_remote_already_exists():
    create_repo = _creator()
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('remote',): GitResult(0, stdout='origin\n'),  # already published
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_create_remote(git, 'app', 'github', create_repo=create_repo, user_id='u-joseph')
    assert ei.value.reason == 'remote_exists'
    assert not git.ran('remote', 'add')


def test_create_remote_rejects_invalid_name():
    create_repo = _creator()
    git = FakeGit({**_REPO_OK, ('ls-files',): GitResult(0, stdout='a.txt\n')})
    with pytest.raises(GitOpError) as ei:
        do_create_remote(git, '-bad name', 'github', create_repo=create_repo, user_id='u-joseph')
    assert ei.value.reason == 'invalid_request'
    assert ei.value.status == 422


def test_create_remote_rejects_unsupported_provider():
    create_repo = _creator()
    git = FakeGit({**_REPO_OK, ('ls-files',): GitResult(0, stdout='a.txt\n')})
    with pytest.raises(GitOpError) as ei:
        do_create_remote(git, 'app', 'bitbucket', create_repo=create_repo, user_id='u-joseph')
    assert ei.value.reason == 'invalid_request'


def test_create_remote_skips_commit_when_tree_clean():
    create_repo = _creator()
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),  # tracked file already committed
            ('status', '--porcelain'): GitResult(0, stdout=''),  # clean tree
            ('remote',): GitResult(0, stdout=''),
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='Joseph\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@example.com\n'),
            ('push',): GitResult(0),
        }
    )
    out = do_create_remote(git, 'app', 'gitlab', create_repo=create_repo, user_id='u-joseph')
    assert out['ok'] is True
    # A clean tree → no new commit, just add origin + push.
    assert not git.ran('add', '-A')
    assert not git.ran('commit')
    assert git.ran('push', '-u', 'origin', 'main')


def test_create_remote_maps_non_fast_forward_push():
    create_repo = _creator()
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('status', '--porcelain'): GitResult(0, stdout=''),
            ('remote',): GitResult(0, stdout=''),
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='J\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@x\n'),
            ('push',): GitResult(1, stderr='! [rejected] main -> main (non-fast-forward)'),
        }
    )
    with pytest.raises(GitOpError) as ei:
        do_create_remote(git, 'app', 'github', create_repo=create_repo, user_id='u-joseph')
    assert ei.value.reason == 'non_fast_forward'


def test_create_remote_set_url_when_remote_add_fails():
    # A partial earlier attempt left `origin` set; `remote add` fails, so the
    # flow falls back to `remote set-url` and still pushes.
    create_repo = _creator()
    # `('remote', 'add')` is listed BEFORE `('remote',)` so FakeGit's
    # first-matching-prefix lookup returns the 128 for the add (the bare
    # `('remote',)` probe still matches the `git remote` _has_remote call).
    git = FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('status', '--porcelain'): GitResult(0, stdout=''),
            ('remote', 'add'): GitResult(128, stderr='error: remote origin already exists.'),
            ('remote',): GitResult(0, stdout=''),  # _has_remote check sees none
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='J\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@x\n'),
            ('push',): GitResult(0),
        }
    )
    out = do_create_remote(git, 'app', 'github', create_repo=create_repo, user_id='u-joseph')
    assert out['ok'] is True
    assert git.ran('remote', 'set-url', 'origin', 'https://github.com/joseph/my-app.git')


# --------------------------------------------------------------------------
# Per-user isolation: the creator is handed the REQUESTING user's id so it
# uses THAT user's own provider token — no cross-user token leakage (PRD §2.6
# final acceptance criterion).
# --------------------------------------------------------------------------


def _ready_git():
    """A FakeGit whose probes let do_create_remote reach the create_repo seam."""
    return FakeGit(
        {
            **_REPO_OK,
            ('ls-files',): GitResult(0, stdout='a.txt\n'),
            ('status', '--porcelain'): GitResult(0, stdout=''),  # clean → skip commit
            ('remote',): GitResult(0, stdout=''),  # no remote yet
            ('rev-parse', '--abbrev-ref', 'HEAD'): GitResult(0, stdout='main\n'),
            ('config', 'user.name'): GitResult(0, stdout='J\n'),
            ('config', 'user.email'): GitResult(0, stdout='j@x\n'),
            ('push',): GitResult(0),
        }
    )


def test_create_remote_passes_requesting_user_id_to_creator():
    create_repo = _creator()
    do_create_remote(_ready_git(), 'app', 'github', create_repo=create_repo, user_id='user-A')
    # The creator received the caller's id → it resolves THAT user's own token.
    assert create_repo.seen['user_id'] == 'user-A'


def test_create_remote_no_cross_user_token_leak():
    # Two different callers → the creator is handed each caller's OWN id, never a
    # shared/other user's. This is the seam that prevents user B's repo being
    # created with user A's provider token (cross-user token leakage).
    calls: list[tuple[str, str, str]] = []

    def create_repo(user_id, prov, name):
        calls.append((user_id, prov, name))
        return CreatedRemote(
            provider=prov,
            full_name=f'{user_id}/{name}',
            clone_url=f'https://github.com/{user_id}/{name}.git',
        )

    out_a = do_create_remote(_ready_git(), 'app', 'github', create_repo=create_repo, user_id='user-A')
    out_b = do_create_remote(_ready_git(), 'app', 'github', create_repo=create_repo, user_id='user-B')

    assert [c[0] for c in calls] == ['user-A', 'user-B']
    # Each user's repo identity is derived from their OWN id — no bleed.
    assert out_a['repo_full_name'] == 'user-A/app'
    assert out_b['repo_full_name'] == 'user-B/app'


def test_unconfigured_repo_creator_raises_with_user_id_signature():
    # The default seam is unconfigured → structured 503, and its signature now
    # carries user_id so the wiring can't silently drop the isolation argument.
    with pytest.raises(GitOpError) as ei:
        unconfigured_repo_creator('user-A', 'github', 'app')
    assert ei.value.reason == 'repo_creator_unconfigured'
    assert ei.value.status == 503
