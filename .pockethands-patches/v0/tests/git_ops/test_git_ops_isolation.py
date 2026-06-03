"""Temp-repo + per-conversation isolation tests for the git-ops flow (PRD §11.7).

These exercise the REAL default `make_git_runner` (real `git` subprocesses) over
throwaway temp repos to prove two things:

1. the default runner actually works against a real repo (the FakeGit tests in
   `test_git_ops_flow.py` cover behaviour; this covers the wiring), and
2. PER-CONVERSATION ISOLATION: each conversation's sandbox is a distinct
   `work_dir`, and a git command in one conversation's repo can NEVER observe
   the other's branches — the only thing that selects the repo is the resolved
   `work_dir`, so there is no cross-conversation bleed (PRD §11.7 "each operates
   inside the caller's JWT-isolated sandbox for conversation_id").

Skipped automatically where `git` is not on PATH.
"""
from __future__ import annotations

import shutil
import subprocess

import pytest

from openhands.server.routes.git_ops_flow import (
    do_branches_search,
    do_diff,
    make_git_runner,
)

pytestmark = pytest.mark.skipif(
    shutil.which('git') is None, reason='git not available on PATH'
)


def _git(work_dir, *args):
    subprocess.run(
        ['git', *args],
        cwd=work_dir,
        check=True,
        capture_output=True,
        text=True,
    )


def _init_repo(path, branches):
    path.mkdir(parents=True, exist_ok=True)
    _git(path, 'init', '-q')
    _git(path, 'config', 'user.email', 'ralph@example.com')
    _git(path, 'config', 'user.name', 'Ralph')
    _git(path, 'checkout', '-q', '-b', 'main')
    (path / 'README.md').write_text('seed\n', encoding='utf-8')
    _git(path, 'add', '-A')
    _git(path, 'commit', '-q', '-m', 'seed')
    for b in branches:
        _git(path, 'branch', b)


def test_default_runner_lists_real_branches(tmp_path):
    repo = tmp_path / 'repo'
    _init_repo(repo, ['ralph/123', 'feature-x'])
    out = do_branches_search(make_git_runner(str(repo)))['branches']
    assert out == ['feature-x', 'main', 'ralph/123']


def test_default_runner_diff_counts_real_commits(tmp_path):
    repo = tmp_path / 'repo'
    _init_repo(repo, [])
    _git(repo, 'checkout', '-q', '-b', 'ralph/work')
    (repo / 'a.txt').write_text('hello\nworld\n', encoding='utf-8')
    _git(repo, 'add', '-A')
    _git(repo, 'commit', '-q', '-m', 'work')
    out = do_diff(make_git_runner(str(repo)), 'ralph/work', 'main')
    assert out['commit_count'] == 1
    assert out['insertions'] == 2
    assert [f['path'] for f in out['files']] == ['a.txt']


def test_per_conversation_isolation_no_branch_bleed(tmp_path):
    # Two conversations → two distinct sandboxes. A branch created in one is
    # invisible to a git-ops call routed to the other.
    repo_a = tmp_path / 'conv-a'
    repo_b = tmp_path / 'conv-b'
    _init_repo(repo_a, ['ralph/aaa'])
    _init_repo(repo_b, ['ralph/bbb'])

    # The only thing selecting the repo is the resolved work_dir per conversation.
    resolver = {'conv-a': str(repo_a), 'conv-b': str(repo_b)}

    a_branches = do_branches_search(make_git_runner(resolver['conv-a']))['branches']
    b_branches = do_branches_search(make_git_runner(resolver['conv-b']))['branches']

    assert 'ralph/aaa' in a_branches and 'ralph/aaa' not in b_branches
    assert 'ralph/bbb' in b_branches and 'ralph/bbb' not in a_branches
