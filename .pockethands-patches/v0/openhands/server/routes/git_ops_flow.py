"""Pure git-ops flow for the `/api/v1/git/*` endpoints (PRD §11.7).

This module holds ZERO web-framework imports so it is unit-testable on any host
(the Mac dev box has no FastAPI), mirroring how `ralph_synthesis.py` holds the
classify/synthesis logic that `routes/ralph.py` exposes. The FastAPI surface
lives in `routes/git_ops.py`, which imports everything here.

Design (mirrors `openhands.server.push.sandbox_push`):

* The git work is driven entirely through an INJECTED :data:`GitRunner` seam so
  the flow is unit-testable with a fake ``git`` + a temp repo (zero real
  subprocesses required). The default runner shells out with a fixed argv list
  (never a shell) inside the conversation's sandbox working copy.
* Each flow function is PURE w.r.t. its ``git`` argument and raises a single
  structured :class:`GitOpError` (``reason`` + ``detail`` + ``status``) on any
  failure; the router maps that to the PRD §11.7 ``{reason, detail}`` JSON the
  app maps to a clear user message. NEVER a bare 5xx for a git-level failure.
* Every write flow enforces the branch guard (refuse a protected-branch direct
  merge/push unless explicitly allowed) and NEVER force-pushes.
"""
from __future__ import annotations

import logging
import os
import re
import subprocess  # noqa: S404 — git is invoked with a fixed argv list, never a shell
from dataclasses import dataclass
from typing import Any, Callable, Optional, Sequence

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Git runner seam (injected with a fake in tests; defaults to subprocess).
# Mirrors `openhands.server.push.sandbox_push`'s seam so the two surfaces agree
# on the GitResult contract; kept LOCAL here so this module imports without the
# push package (per-test sys.path isolation, like the ralph route tests).
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class GitResult:
    """Result of one ``git`` invocation. The runner NEVER raises — a spawn
    failure maps to ``code=127`` — so the flow can treat "git missing / not a
    repo" as a structured error rather than an exception."""

    code: int
    stdout: str = ''
    stderr: str = ''


#: Runs a single ``git <args>`` invocation in the sandbox repo. Injected in tests.
GitRunner = Callable[[Sequence[str]], GitResult]


def make_git_runner(work_dir: str) -> GitRunner:
    """Default git runner: run ``git <args>`` in ``work_dir`` and capture output.

    NEVER raises — a spawn failure (``git`` not on PATH, or ``work_dir`` gone)
    resolves to ``code=127`` so the flow degrades to a structured error instead
    of bubbling an exception into the request handler.
    """

    def _run(args: Sequence[str]) -> GitResult:
        try:
            proc = subprocess.run(  # noqa: S603 — fixed argv, no shell, trusted git
                ['git', *args],
                cwd=work_dir,
                capture_output=True,
                text=True,
                check=False,
            )
        except (OSError, ValueError) as exc:
            return GitResult(code=127, stdout='', stderr=str(exc))
        return GitResult(code=proc.returncode, stdout=proc.stdout, stderr=proc.stderr)

    return _run


# --------------------------------------------------------------------------
# Structured error
# --------------------------------------------------------------------------


class GitOpError(Exception):
    """A git-level failure carrying the PRD §11.7 ``{reason, detail}`` contract.

    ``status`` is the HTTP status the router emits (default ``409 Conflict`` —
    the common "remote moved / merge conflict / protected branch" case). The
    router renders ``{reason, detail}`` as the top-level JSON body so the Flutter
    client maps it straight to a user message — never a bare 5xx for a git
    failure.
    """

    def __init__(self, reason: str, detail: str, *, status: int = 409) -> None:
        super().__init__(f'{reason}: {detail}')
        self.reason = reason
        self.detail = detail
        self.status = status


# --------------------------------------------------------------------------
# Branch guard + ref validation
# --------------------------------------------------------------------------


#: Branches we refuse to push/merge into directly unless explicitly allowed
#: (PRD §11.7 branch guard; mirrors ``sandbox_push.PROTECTED_BRANCHES``).
PROTECTED_BRANCHES = frozenset({'main', 'master'})


def is_protected_branch(branch: str) -> bool:
    return branch.strip() in PROTECTED_BRANCHES


def protected_allowed() -> bool:
    """Escape hatch for the protected-branch guard (off by default).

    Mirrors ``sandbox_push``'s ``allow_protected``: a deploy may set
    ``POCKETHANDS_GIT_OPS_ALLOW_PROTECTED=1`` to permit direct merge/push to a
    protected branch (e.g. a solo repo whose default IS ``main``). Anything
    other than the literal ``"1"`` keeps the guard ON.
    """
    return os.getenv('POCKETHANDS_GIT_OPS_ALLOW_PROTECTED', '0') == '1'


def _guard_target(branch: str) -> None:
    if is_protected_branch(branch) and not protected_allowed():
        raise GitOpError(
            'protected_branch',
            f'"{branch}" is protected — direct push/merge is refused',
            status=409,
        )


#: A git ref we will accept as a branch name. Rejects leading ``-`` (would be
#: read as a git flag), whitespace, and control chars so a crafted branch can
#: never inject an argument. (git's own ``check-ref-format`` is stricter; this
#: is the cheap inline guard before any ref reaches the argv list.)
_REF_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._/\-]*$')


def _validate_ref(name: str, field: str) -> str:
    value = (name or '').strip()
    if not value:
        raise GitOpError('invalid_request', f'{field} must be non-empty', status=422)
    if value in ('.', '..') or '..' in value or not _REF_RE.match(value):
        raise GitOpError('invalid_request', f'{field} is not a valid branch name', status=422)
    return value


# --------------------------------------------------------------------------
# Small git helpers
# --------------------------------------------------------------------------


def _ensure_repo(git: GitRunner) -> None:
    inside = git(['rev-parse', '--is-inside-work-tree'])
    if inside.code != 0 or inside.stdout.strip() != 'true':
        raise GitOpError('not_a_repo', 'not inside a git work tree', status=409)


def _current_branch(git: GitRunner) -> str:
    return git(['rev-parse', '--abbrev-ref', 'HEAD']).stdout.strip()


def _remote(git: GitRunner) -> str:
    # The conversation sandbox always clones from a single remote; default to
    # origin (the only remote the runner sets up) when unset.
    out = git(['remote']).stdout.strip().split('\n')
    for line in out:
        if line.strip() == 'origin':
            return 'origin'
    return out[0].strip() if out and out[0].strip() else 'origin'


def _has_remote(git: GitRunner) -> bool:
    """True when the work tree has at least one configured git remote.

    The local-first flow (PRD §2.6) hides Pull until a real remote exists, so
    ``do_local_init`` reports this so the client can gate the GitBar. ``git
    remote`` lists one name per line; an empty list (fresh ``git init``) → no
    remote yet.
    """
    out = git(['remote'])
    return out.code == 0 and bool(out.stdout.strip())


def _ensure_identity(
    git: GitRunner,
    *,
    name: str = 'PocketHands',
    email: str = 'pockethands@localhost',
) -> None:
    """Make sure a commit identity is set in THIS repo so the agent's first
    commit on a fresh sandbox doesn't fail with "Please tell me who you are".

    Repo-local (``git config`` without ``--global``) so it never touches the
    sandbox's other repos or any shared config. Only fills a field that is
    currently unset — an existing identity (e.g. inherited from a cloned repo)
    is left untouched.
    """
    have_name = git(['config', 'user.name'])
    if have_name.code != 0 or not have_name.stdout.strip():
        git(['config', 'user.name', name])
    have_email = git(['config', 'user.email'])
    if have_email.code != 0 or not have_email.stdout.strip():
        git(['config', 'user.email', email])


def _first_line(text: str) -> str:
    for line in (text or '').split('\n'):
        if line.strip():
            return line.strip()
    return ''


_NON_FF_RE = re.compile(
    r'\b(non-fast-forward|rejected|fetch first|tip of your current branch is behind)\b',
    re.IGNORECASE,
)


def _is_non_fast_forward(stderr: str) -> bool:
    return bool(_NON_FF_RE.search(stderr or ''))


_CONFLICT_RE = re.compile(
    r'(CONFLICT|conflict|could not apply|needs merge|fix conflicts|'
    r'Resolve all conflicts|automatic merge failed)',
    re.IGNORECASE,
)


def _is_conflict(text: str) -> bool:
    return bool(_CONFLICT_RE.search(text or ''))


# --------------------------------------------------------------------------
# numstat parsing (changed-files summary for the merge sheet, §11.4)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class FileDelta:
    path: str
    added: int = 0
    deleted: int = 0
    binary: bool = False

    def as_dict(self) -> dict[str, Any]:
        return {
            'path': self.path,
            'added': self.added,
            'deleted': self.deleted,
            'binary': self.binary,
        }


_NUMSTAT_RE = re.compile(r'^(\d+|-)\t(\d+|-)\t(.+)$')


def parse_numstat(numstat: str) -> list[FileDelta]:
    """Parse ``git diff --numstat`` output into :class:`FileDelta`s.

    One ``added\\tdeleted\\tpath`` record per file; binary files report ``-`` for
    both counts. Blank/malformed lines are skipped (forgiving — this feeds a
    best-effort summary, never a hard gate).
    """
    out: list[FileDelta] = []
    for raw_line in (numstat or '').split('\n'):
        line = raw_line.rstrip('\r')
        if not line.strip():
            continue
        m = _NUMSTAT_RE.match(line)
        if not m:
            continue
        added_raw, deleted_raw, path = m.group(1), m.group(2), m.group(3)
        binary = added_raw == '-' or deleted_raw == '-'
        out.append(
            FileDelta(
                path=path,
                added=0 if added_raw == '-' else int(added_raw),
                deleted=0 if deleted_raw == '-' else int(deleted_raw),
                binary=binary,
            )
        )
    return out


# --------------------------------------------------------------------------
# Remote URL parsing (for PR creation)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class RemoteInfo:
    provider: str  # "github" | "gitlab" | the bare host for self-hosted
    host: str
    path: str  # "owner/repo" (gitlab may carry subgroups: "group/sub/repo")


_SCP_RE = re.compile(r'^(?:[^@]+@)?([^:/]+):(.+)$')  # git@host:owner/repo.git
_URL_RE = re.compile(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://(?:[^@/]+@)?([^/:]+)(?::\d+)?/(.+)$')


def parse_remote(remote_url: str) -> RemoteInfo:
    """Parse a git remote URL into (provider, host, owner/repo) for PR creation.

    Handles both ``https://host/owner/repo(.git)`` and the scp-like
    ``git@host:owner/repo.git`` forms. ``provider`` is ``github``/``gitlab`` when
    the host contains that token, else the bare host (self-hosted GitLab). Raises
    :class:`GitOpError` ``unsupported_remote`` for anything unparseable.
    """
    url = (remote_url or '').strip()
    host = ''
    path = ''
    m = _URL_RE.match(url)
    if m:
        host, path = m.group(1), m.group(2)
    else:
        m = _SCP_RE.match(url)
        if m:
            host, path = m.group(1), m.group(2)
    if not host or not path:
        raise GitOpError(
            'unsupported_remote', f'could not parse remote URL "{url}"', status=409
        )
    path = path.strip('/')
    if path.endswith('.git'):
        path = path[:-4]
    if not path:
        raise GitOpError(
            'unsupported_remote', f'remote URL "{url}" has no repo path', status=409
        )
    host_l = host.lower()
    provider = (
        'github' if 'github' in host_l else 'gitlab' if 'gitlab' in host_l else host_l
    )
    return RemoteInfo(provider=provider, host=host, path=path)


# --------------------------------------------------------------------------
# The git flows (each driven through the injected GitRunner)
# --------------------------------------------------------------------------


def do_local_init(git: GitRunner, *, default_branch: str = 'main') -> dict[str, Any]:
    """Ensure a LOCAL git repo exists in the conversation sandbox (PRD §2.6).

    The local-first new-project flow (deliverable 6) drops the user into a chat
    with NO cloned repo. This initialises a real ``git init`` working tree in the
    sandbox so the agent's file ops are real and a later ``create-remote`` can
    just add ``origin`` + push.

    IDEMPOTENT: if the work dir is already a git work tree it is left completely
    untouched — never re-inits, never clobbers history — and we just report the
    current branch + whether a remote exists. On a fresh dir we ``git init`` on
    ``default_branch`` (falling back to ``init`` + ``symbolic-ref`` for gits too
    old for ``init -b``) and seed a repo-local commit identity so the agent's
    first commit succeeds.

    Returns ``{ok, initialized, branch, has_remote}`` — ``initialized`` is True
    only when this call created the repo; ``has_remote`` lets the client keep
    Pull hidden until a remote is added (PRD §2.6).
    """
    branch = _validate_ref(default_branch, 'default_branch')
    inside = git(['rev-parse', '--is-inside-work-tree'])
    if inside.code == 0 and inside.stdout.strip() == 'true':
        # Already a repo — never touch it. Report current state only.
        return {
            'ok': True,
            'initialized': False,
            'branch': _current_branch(git),
            'has_remote': _has_remote(git),
        }
    res = git(['init', '-b', branch])
    if res.code != 0:
        # Older git lacks `init -b` — fall back to a plain init then point HEAD
        # at the desired initial branch before the first commit.
        plain = git(['init'])
        if plain.code != 0:
            raise GitOpError(
                'init_failed', _first_line(plain.stderr) or 'git init failed', status=409
            )
        git(['symbolic-ref', 'HEAD', f'refs/heads/{branch}'])
    _ensure_identity(git)
    return {
        'ok': True,
        'initialized': True,
        'branch': branch,
        'has_remote': False,
    }


def do_local_status(git: GitRunner) -> dict[str, Any]:
    """Read-only working-tree probe for the local-first GitBar (PRD §2.6).

    The local-first new-project flow hides **Push** until files exist and
    **Pull** until a remote exists. This reports, for the conversation sandbox:

    * ``is_repo``    — the work dir is a git work tree at all (a no-repo sandbox,
      e.g. before ``local-init`` ran or while still warming, returns ``False``).
    * ``has_files``  — the work tree holds at least one real file: a tracked
      (committed/staged) file OR an untracked working file (``.git`` excluded).
      Gates Push visibility — hidden while ``False``, shown once ``True`` (never
      push an empty project).
    * ``has_remote`` — a git remote is configured. Gates Pull visibility.
    * ``branch``     — the current branch (best-effort; may be empty before the
      first commit on some gits).

    NEVER raises for the not-a-repo case — it returns ``is_repo=False`` so the
    client degrades to "no files / no remote yet" rather than erroring on a
    still-warming sandbox.
    """
    inside = git(['rev-parse', '--is-inside-work-tree'])
    if inside.code != 0 or inside.stdout.strip() != 'true':
        return {
            'ok': True,
            'is_repo': False,
            'has_files': False,
            'has_remote': False,
            'branch': '',
        }
    tracked = git(['ls-files'])
    has_files = tracked.code == 0 and bool(tracked.stdout.strip())
    if not has_files:
        # No tracked files yet (fresh init): a single untracked working file
        # still counts as "has files" so Push appears once the agent writes one.
        status = git(['status', '--porcelain', '--untracked-files=all'])
        has_files = status.code == 0 and bool(status.stdout.strip())
    return {
        'ok': True,
        'is_repo': True,
        'has_files': has_files,
        'has_remote': _has_remote(git),
        'branch': _current_branch(git),
    }


#: A repo name we accept for `create-remote` (PRD §2.6). Same posture as the
#: client dialog's validation: must start alphanumeric, then alnum / `.` / `_` /
#: `-`. Rejects leading `-` (would read as a git flag), slashes, whitespace, and
#: control chars so a crafted name can never inject an argument or a path.
_REPO_NAME_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._\-]*$')


def _validate_repo_name(name: str) -> str:
    value = (name or '').strip()
    if not value:
        raise GitOpError('invalid_request', 'name must be non-empty', status=422)
    if len(value) > 100 or not _REPO_NAME_RE.match(value):
        raise GitOpError('invalid_request', 'name is not a valid repository name', status=422)
    return value


@dataclass(frozen=True)
class CreatedRemote:
    """The remote a :data:`RepoCreator` provisioned for a local-first project.

    ``provider`` echoes the chosen kind (``github`` / ``gitlab``), ``full_name``
    is the new ``owner/repo`` path, and ``clone_url`` is the URL ``origin`` is set
    to before the initial push.
    """

    provider: str
    full_name: str
    clone_url: str


#: Repo-creator seam: ``(user_id, provider, name) -> CreatedRemote``. The router
#: wires the real GitHub/GitLab client at app start via ``configure_git_ops``; the
#: ``user_id`` is the requesting caller's JWT ``sub`` so the creator looks up THAT
#: user's OWN linked-provider OAuth token (which lives server-side — never in the
#: app) — user A can never create a repo with user B's token (per-user isolation,
#: PRD §2.6 "act only … with the requesting user's token"; mirrors apk_build's
#: ``(JWT sub, provider) -> that user's OWN git token`` resolver). Tests inject a
#: fake that records the ``user_id`` it was handed.
RepoCreator = Callable[[str, str, str], CreatedRemote]


def unconfigured_repo_creator(user_id: str, provider: str, name: str) -> CreatedRemote:
    raise GitOpError(
        'repo_creator_unconfigured',
        'remote repository creation is not configured on this server',
        status=503,
    )


def do_create_remote(
    git: GitRunner,
    name: str,
    provider: str,
    *,
    create_repo: RepoCreator,
    user_id: str,
    default_remote: str = 'origin',
) -> dict[str, Any]:
    """Create a remote repo for a no-remote local-first project and push it
    (PRD §2.6 / deliverable 6 — "auto-create the remote repo … then push").

    The local-first flow drops the user into a ``git init``'d sandbox with no
    remote; once files exist and the user confirms a name + provider, this:

    1. validates ``name`` (a safe repo slug) and ``provider`` (github/gitlab);
    2. REFUSES an empty project (no tracked AND no untracked files) →
       ``empty_project`` — the server-side half of "never push an empty project"
       (the client also hides Push; PRD §2.6 / guardrail 5/7);
    3. REFUSES a project that already has a remote → ``remote_exists`` (this flow
       is only for the no-remote local-first case);
    4. commits any uncommitted working-tree files so there's a ref to push (a
       fresh ``git init`` sandbox usually has none yet);
    5. creates the remote repo via the injected ``create_repo`` seam, handing it
       the requesting ``user_id`` so it uses THAT user's OWN provider OAuth token
       (server-side) — never another user's — then ``git remote add origin <url>``;
    6. pushes the current branch with ``-u`` (NEVER ``--force``).

    Returns ``{ok, provider, repo_full_name, clone_url, remote, branch}`` so the
    client refreshes its repo identity and the chat shows as a normal remote repo
    (push/pull work). Note: the initial push targets the project's own default
    branch (commonly ``main``) — the protected-branch guard does NOT apply to a
    brand-new repo's first push (it exists to stop direct pushes to a *shared*
    repo's protected branch).
    """
    _ensure_repo(git)
    repo_name = _validate_repo_name(name)
    prov = (provider or '').strip().lower()
    if prov not in ('github', 'gitlab'):
        raise GitOpError('invalid_request', f'unsupported provider "{provider}"', status=422)

    # Never create+push an empty project (server-side enforcement, PRD §2.6).
    tracked = git(['ls-files'])
    status = git(['status', '--porcelain', '--untracked-files=all'])
    has_files = (tracked.code == 0 and bool(tracked.stdout.strip())) or (
        status.code == 0 and bool(status.stdout.strip())
    )
    if not has_files:
        raise GitOpError(
            'empty_project',
            'cannot create a remote for an empty project — add files first',
            status=409,
        )

    # This flow is only for the no-remote local-first case; an existing remote
    # means the project is already published (use plain push instead).
    if _has_remote(git):
        raise GitOpError('remote_exists', 'this project already has a remote', status=409)

    # Commit any uncommitted work so there's a ref to push (a fresh `git init`
    # sandbox usually has untracked files and no commits yet).
    _ensure_identity(git)
    if status.code == 0 and status.stdout.strip():
        add = git(['add', '-A'])
        if add.code != 0:
            raise GitOpError(
                'create_remote_failed', _first_line(add.stderr) or 'git add failed', status=409
            )
        commit = git(['commit', '-m', 'Initial commit'])
        if commit.code != 0:
            raise GitOpError(
                'create_remote_failed',
                _first_line(commit.stderr) or 'git commit failed',
                status=409,
            )

    branch = _current_branch(git) or 'main'

    # Create the remote repo via the REQUESTING user's provider token: the seam
    # receives the caller's user_id so it resolves that user's OWN token, never a
    # shared/other user's (per-user isolation, PRD §2.6).
    created = create_repo(user_id, prov, repo_name)
    clone_url = (created.clone_url or '').strip()
    if not clone_url:
        raise GitOpError('create_remote_failed', 'repo creation returned no clone URL', status=409)

    add_remote = git(['remote', 'add', default_remote, clone_url])
    if add_remote.code != 0:
        # A partial earlier attempt may have left the remote set — point it at
        # the freshly-created URL instead of failing.
        set_url = git(['remote', 'set-url', default_remote, clone_url])
        if set_url.code != 0:
            raise GitOpError(
                'create_remote_failed',
                _first_line(add_remote.stderr) or 'could not add remote',
                status=409,
            )

    pushed = git(['push', '-u', default_remote, branch])
    if pushed.code != 0:
        if _is_non_fast_forward(pushed.stderr):
            raise GitOpError('non_fast_forward', 'Remote moved — Pull first.', status=409)
        raise GitOpError('push_failed', _first_line(pushed.stderr) or 'git push failed', status=409)

    return {
        'ok': True,
        'provider': created.provider or prov,
        'repo_full_name': created.full_name,
        'clone_url': clone_url,
        'remote': default_remote,
        'branch': branch,
    }


def do_pull(git: GitRunner) -> dict[str, Any]:
    """``git pull --rebase --autostash`` on the current branch (PRD §11.2).

    No auto-resolve here (that's the AI-Solve flow, PRD D): a clean pull → ok; a
    conflict → ``pull_conflict``; any other failure → ``pull_failed``.
    """
    _ensure_repo(git)
    res = git(['pull', '--rebase', '--autostash'])
    if res.code == 0:
        return {'ok': True, 'detail': _first_line(res.stdout) or 'up to date'}
    combined = f'{res.stdout}\n{res.stderr}'
    if _is_conflict(combined):
        raise GitOpError('pull_conflict', 'Pull hit a conflict — resolve in chat', status=409)
    raise GitOpError('pull_failed', _first_line(res.stderr) or 'git pull failed', status=409)


def do_push(git: GitRunner, branch: Optional[str] = None) -> dict[str, Any]:
    """Fast-forward ``git push`` of ``branch`` (defaults to current). NEVER
    ``--force`` (PRD §11.3). Protected-branch guard applies; a non-FF rejection →
    ``non_fast_forward`` ("Remote moved — Pull first.")."""
    _ensure_repo(git)
    target = _validate_ref(branch, 'branch') if branch else _current_branch(git)
    if not target:
        raise GitOpError('push_failed', 'could not resolve current branch', status=409)
    _guard_target(target)
    remote = _remote(git)
    res = git(['push', remote, target])
    if res.code == 0:
        return {'ok': True, 'branch': target, 'remote': remote}
    if _is_non_fast_forward(res.stderr):
        raise GitOpError('non_fast_forward', 'Remote moved — Pull first.', status=409)
    raise GitOpError('push_failed', _first_line(res.stderr) or 'git push failed', status=409)


def do_diff(
    git: GitRunner,
    source_branch: Optional[str] = None,
    target_branch: Optional[str] = None,
) -> dict[str, Any]:
    """Changed-files summary for the merge sheet (PRD §11.4).

    With both branches → the symmetric ``target...source`` diff (what ``source``
    adds since the merge base) plus the commit count ``target..source``. With
    neither → the working-tree diff against ``HEAD``. Read-only.
    """
    _ensure_repo(git)
    src = _validate_ref(source_branch, 'source_branch') if source_branch else None
    tgt = _validate_ref(target_branch, 'target_branch') if target_branch else None

    if src and tgt:
        spec = f'{tgt}...{src}'
        numstat = git(['diff', '--numstat', spec]).stdout
        count_res = git(['rev-list', '--count', f'{tgt}..{src}'])
        commit_count = (
            int(count_res.stdout.strip())
            if count_res.code == 0 and count_res.stdout.strip().isdigit()
            else 0
        )
    else:
        numstat = git(['diff', '--numstat', 'HEAD']).stdout
        commit_count = 0

    files = parse_numstat(numstat)
    return {
        'source_branch': src,
        'target_branch': tgt,
        'commit_count': commit_count,
        'insertions': sum(f.added for f in files),
        'deletions': sum(f.deleted for f in files),
        'files': [f.as_dict() for f in files],
    }


def do_merge(git: GitRunner, source_branch: str, target_branch: str) -> dict[str, Any]:
    """Merge ``source → target`` (no-FF merge commit) and push ``target``
    (PRD §11.4 "Merge & push"). Protected-branch guard on ``target``; a merge
    conflict aborts the merge and raises ``merge_conflict``; a non-FF push →
    ``non_fast_forward``."""
    _ensure_repo(git)
    src = _validate_ref(source_branch, 'source_branch')
    tgt = _validate_ref(target_branch, 'target_branch')
    _guard_target(tgt)

    checkout = git(['checkout', tgt])
    if checkout.code != 0:
        raise GitOpError(
            'checkout_failed',
            _first_line(checkout.stderr) or f'could not checkout {tgt}',
            status=409,
        )

    msg = f'Merge {src} into {tgt} (Autopilot)'
    merged = git(['merge', '--no-ff', '-m', msg, src])
    if merged.code != 0:
        combined = f'{merged.stdout}\n{merged.stderr}'
        if _is_conflict(combined):
            git(['merge', '--abort'])
            raise GitOpError('merge_conflict', 'Merge hit a conflict — resolve in chat', status=409)
        raise GitOpError('merge_failed', _first_line(merged.stderr) or 'git merge failed', status=409)

    sha = git(['rev-parse', '--short', 'HEAD']).stdout.strip() or None
    remote = _remote(git)
    pushed = git(['push', remote, tgt])
    if pushed.code != 0:
        if _is_non_fast_forward(pushed.stderr):
            raise GitOpError('non_fast_forward', 'Merged locally but remote moved — Pull first.', status=409)
        raise GitOpError('push_failed', _first_line(pushed.stderr) or 'merge pushed locally but push failed', status=409)
    return {
        'ok': True,
        'source_branch': src,
        'target_branch': tgt,
        'sha': sha,
        'remote': remote,
    }


#: PR-opener seam: ``(RemoteInfo, source, target, title, body) -> pr_url``. The
#: router wires the real GitHub/GitLab client (using the user's linked-provider
#: OAuth token) at app start via ``configure_git_ops``; tests inject a fake.
PullRequestOpener = Callable[[RemoteInfo, str, str, str, str], str]


def unconfigured_pr_opener(
    info: RemoteInfo, source: str, target: str, title: str, body: str
) -> str:
    raise GitOpError(
        'pr_opener_unconfigured',
        'pull-request creation is not configured on this server',
        status=503,
    )


def do_pull_request(
    git: GitRunner,
    source_branch: str,
    target_branch: str,
    *,
    title: Optional[str] = None,
    body: Optional[str] = None,
    open_pr: PullRequestOpener,
) -> dict[str, Any]:
    """Push ``source`` and open a GitHub/GitLab PR ``source → target``
    (PRD §11.4 "Create PR"). The PR is opened through the injected ``open_pr``
    seam (the user's linked-provider OAuth token lives server-side, never in the
    app). Returns the PR URL. Never force-pushes."""
    _ensure_repo(git)
    src = _validate_ref(source_branch, 'source_branch')
    tgt = _validate_ref(target_branch, 'target_branch')

    remote = _remote(git)
    pushed = git(['push', remote, src])
    if pushed.code != 0:
        if _is_non_fast_forward(pushed.stderr):
            raise GitOpError('non_fast_forward', 'Remote moved — Pull first.', status=409)
        raise GitOpError('push_failed', _first_line(pushed.stderr) or 'git push failed', status=409)

    remote_url = git(['remote', 'get-url', remote]).stdout.strip()
    info = parse_remote(remote_url)
    pr_title = (title or '').strip() or f'Autopilot: {src} → {tgt}'
    pr_body = (body or '').strip()
    url = open_pr(info, src, tgt, pr_title, pr_body)
    if not isinstance(url, str) or not url.strip():
        raise GitOpError('pr_failed', 'PR creation returned no URL', status=409)
    return {
        'ok': True,
        'url': url.strip(),
        'source_branch': src,
        'target_branch': tgt,
        'provider': info.provider,
    }


def do_branches_search(git: GitRunner, query: Optional[str] = None) -> dict[str, Any]:
    """Read-only branch list for the merge-sheet picker (PRD §11.5).

    Lists local + remote-tracking branches (deduped, ``origin/HEAD`` dropped),
    optionally filtered by a case-insensitive substring ``query``. Also unblocks
    the existing ``project_detail_screen.dart`` TODO."""
    _ensure_repo(git)
    res = git(['for-each-ref', '--format=%(refname:short)', 'refs/heads', 'refs/remotes'])
    seen: set[str] = set()
    branches: list[str] = []
    q = (query or '').strip().lower()
    for raw in res.stdout.split('\n'):
        name = raw.strip()
        if not name or name.endswith('/HEAD'):
            continue
        # collapse the remote-tracking prefix so "origin/feature" lists as "feature"
        short = name.split('/', 1)[1] if name.startswith('origin/') else name
        if short in seen:
            continue
        if q and q not in short.lower():
            continue
        seen.add(short)
        branches.append(short)
    branches.sort()
    return {'branches': branches}


__all__ = [
    'GitResult',
    'GitRunner',
    'make_git_runner',
    'GitOpError',
    'PROTECTED_BRANCHES',
    'is_protected_branch',
    'protected_allowed',
    'FileDelta',
    'parse_numstat',
    'RemoteInfo',
    'parse_remote',
    'PullRequestOpener',
    'unconfigured_pr_opener',
    'CreatedRemote',
    'RepoCreator',
    'unconfigured_repo_creator',
    'do_local_init',
    'do_local_status',
    'do_create_remote',
    'do_pull',
    'do_push',
    'do_diff',
    'do_merge',
    'do_pull_request',
    'do_branches_search',
]
