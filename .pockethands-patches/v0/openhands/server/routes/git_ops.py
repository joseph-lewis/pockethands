"""FastAPI router for the server-side git operations API (PRD §11.7).

PocketHands "Unified chat + Autopilot" — the six additive `/api/v1/git/*`
endpoints the Flutter git-bar (`git_ops_api.dart` / `git_bar.dart` /
`review_merge_sheet.dart`) drives so a phone user can land their Autopilot
loop's work without leaving the app:

    POST /api/v1/git/pull            — `git pull --rebase --autostash`
    POST /api/v1/git/push            — fast-forward push (NEVER --force)
    GET  /api/v1/git/diff            — changed-files summary for the merge sheet
    POST /api/v1/git/merge           — merge source→target (merge commit) + push
    POST /api/v1/git/pull-request    — push source + open a GitHub/GitLab PR
    GET  /api/v1/git/branches/search — read-only branch list for the picker

All of these are NEW (none exist upstream). They are additive overlay code that
only takes effect inside the OpenHands server image — a HUMAN triggers the WSL
rebuild per runbook §2.5 for the routes to go live.

The PURE git flow (the `do_*` functions, the `GitRunner` seam, the branch guard,
the structured :class:`GitOpError`) lives in `git_ops_flow.py` so it imports +
unit-tests without FastAPI (mirrors how `ralph_synthesis.py` holds the logic
`routes/ralph.py` exposes). This module is the thin web adapter: it resolves the
sandbox, runs a flow, and maps a :class:`GitOpError` to the PRD §11.7
``{reason, detail}`` JSON the app maps to a clear user message — never a bare
5xx for a git-level failure.

Per-conversation isolation: the router resolves ``conversation_id`` → the
caller's JWT-scoped sandbox working copy through the :func:`configure_git_ops`
resolver seam (wired once at app start, mirroring ``routes/ralph.py``'s
``configure_supervisor``). Every git command runs inside that resolved
``work_dir`` only — there is no path by which one user's call touches another
user's repo.

Auth: every endpoint requires a valid ``UserAuth`` identity — the same per-user
JWT the conversations API uses (PRD §11.7 "same per-user JWT as conversations").
"""
from __future__ import annotations

import logging
from pathlib import Path
from typing import Callable, Optional

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.git_ops_flow import (
    CreatedRemote,
    GitOpError,
    GitResult,
    PullRequestOpener,
    RemoteInfo,
    RepoCreator,
    do_branches_search,
    do_create_remote,
    do_diff,
    do_local_init,
    do_local_status,
    do_merge,
    do_pull,
    do_pull_request,
    do_push,
    make_git_runner,
    unconfigured_pr_opener,
    unconfigured_repo_creator,
)

# Re-exported so callers/tests can reach the flow primitives from the router
# module too (and so a monkeypatch on `git_ops.make_git_runner` reaches the
# endpoints, which resolve the name in THIS module's namespace).
_unconfigured_pr_opener = unconfigured_pr_opener
_unconfigured_repo_creator = unconfigured_repo_creator

logger = logging.getLogger(__name__)

git_ops_router = APIRouter(prefix='/api/v1/git', tags=['git'])


# --------------------------------------------------------------------------
# Resolver + PR-opener wiring seam (configured once at app start)
# --------------------------------------------------------------------------

#: (user_id, conversation_id) -> sandbox working-copy path. Wired at app start.
WorkDirResolver = Callable[[str, str], str]

_work_dir_resolver: Optional[WorkDirResolver] = None
_pr_opener: PullRequestOpener = unconfigured_pr_opener
_repo_creator: RepoCreator = unconfigured_repo_creator


def _default_git_runner_factory(work_dir: str) -> object:
    """Default factory: local-subprocess ``make_git_runner``. Resolved LAZILY
    from this module's namespace so a test monkeypatch on
    ``git_ops.make_git_runner`` still reaches the endpoints."""
    return make_git_runner(work_dir)

#: (work_dir) -> GitRunner. Defaults to local-subprocess ``make_git_runner``
#: (unit tests + any host where work_dir is directly visible). The live WSL
#: deploy injects a DOCKER-EXEC factory (git runs inside the per-user sandbox
#: container at ``/workspace``) via configure_git_ops(git_runner_factory=...).
_git_runner_factory: Callable[[str], object] = _default_git_runner_factory

#: When True, ``_resolve_work_dir`` skips the host-side ``Path.is_dir`` check —
#: set by the docker-exec deploy where ``work_dir`` is an in-container path.
_work_dir_is_in_sandbox: bool = False

def configure_git_ops(
    *,
    work_dir_resolver: WorkDirResolver,
    pr_opener: Optional[PullRequestOpener] = None,
    repo_creator: Optional[RepoCreator] = None,
    git_runner_factory: Optional[Callable[[str], object]] = None,
    work_dir_is_in_sandbox: bool = False,
) -> None:
    """Install the process-wide work-dir resolver (and optional PR opener /
    repo creator).

    Called once from the app factory (mirrors ``routes/ralph.py``'s
    ``configure_supervisor``). The resolver maps the caller's identity +
    ``conversation_id`` to that conversation's JWT-isolated sandbox working copy;
    ``pr_opener`` wires the real GitHub/GitLab PR client and ``repo_creator`` the
    real GitHub/GitLab repo-create client (both using the user's linked-provider
    OAuth token, server-side). Tests inject fakes via the same call.
    """
    global _work_dir_resolver, _pr_opener, _repo_creator
    global _git_runner_factory, _work_dir_is_in_sandbox
    _work_dir_resolver = work_dir_resolver
    if pr_opener is not None:
        _pr_opener = pr_opener
    if repo_creator is not None:
        _repo_creator = repo_creator
    if git_runner_factory is not None:
        _git_runner_factory = git_runner_factory
    _work_dir_is_in_sandbox = work_dir_is_in_sandbox


def _resolve_work_dir(user_id: str, conversation_id: str) -> str:
    if _work_dir_resolver is None:  # pragma: no cover - guarded by configure_git_ops
        raise HTTPException(503, 'git ops resolver is not configured')
    cid = (conversation_id or '').strip()
    if not cid:
        raise HTTPException(
            422,
            {'reason': 'invalid_request', 'detail': 'conversation_id must be non-empty'},
        )
    try:
        work_dir = _work_dir_resolver(user_id, cid)
    except FileNotFoundError:
        raise HTTPException(
            404, {'reason': 'no_sandbox', 'detail': f'no sandbox for conversation_id={cid!r}'}
        )
    if not work_dir or (not _work_dir_is_in_sandbox and not Path(work_dir).is_dir()):
        raise HTTPException(
            404, {'reason': 'no_sandbox', 'detail': f'no sandbox for conversation_id={cid!r}'}
        )
    return work_dir


# --------------------------------------------------------------------------
# Auth
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# --------------------------------------------------------------------------
# Request models
# --------------------------------------------------------------------------


class LocalInitBody(BaseModel):
    conversation_id: str


class CreateRemoteBody(BaseModel):
    conversation_id: str
    name: str
    provider: str


class PullBody(BaseModel):
    conversation_id: str


class PushBody(BaseModel):
    conversation_id: str
    branch: Optional[str] = None


class MergeBody(BaseModel):
    conversation_id: str
    source_branch: str
    target_branch: str


class PullRequestBody(BaseModel):
    conversation_id: str
    source_branch: str
    target_branch: str
    title: Optional[str] = None
    body: Optional[str] = None


# --------------------------------------------------------------------------
# Endpoints — each resolves the sandbox, runs the flow, maps GitOpError → JSON
# --------------------------------------------------------------------------


def _error_response(exc: GitOpError) -> JSONResponse:
    return JSONResponse(
        status_code=exc.status,
        content={'reason': exc.reason, 'detail': exc.detail},
    )


@git_ops_router.post('/local-init')
async def git_local_init(request: Request, body: LocalInitBody):
    """`POST /api/v1/git/local-init` — ensure a local git repo in the sandbox.

    The local-first new-project flow (PRD §2.6 / deliverable 6) opens a chat with
    NO cloned repo; this idempotently ``git init``s the conversation's sandbox
    working copy so the agent can create files in a real repo and a later
    ``create-remote`` can add ``origin`` + push. Per-user isolation: the work dir
    is resolved through the same JWT-scoped resolver as every other endpoint, so
    one user's init never touches another user's sandbox.
    """
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_local_init(_git_runner_factory(work_dir))
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.get('/local-status')
async def git_local_status(
    request: Request,
    conversation_id: str = Query(...),
):
    """`GET /api/v1/git/local-status` — read-only working-tree probe for the
    local-first GitBar (PRD §2.6): ``{is_repo, has_files, has_remote, branch}``.

    Gates the GitBar's local-first visibility — Push stays hidden until
    ``has_files``, Pull until ``has_remote``. Per-user isolation: the work dir is
    resolved through the same JWT-scoped resolver as every other endpoint.
    """
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, conversation_id)
    try:
        return do_local_status(_git_runner_factory(work_dir))
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.post('/create-remote')
async def git_create_remote(request: Request, body: CreateRemoteBody):
    """`POST /api/v1/git/create-remote` — create a remote for a no-remote
    local-first project and push it (PRD §2.6 / deliverable 6).

    Validates the requested ``name`` + ``provider``, refuses an empty project
    (server-side half of "never push an empty project"), refuses a project that
    already has a remote, commits any uncommitted work, creates the repo under
    the user's linked GitHub/GitLab account (the ``repo_creator`` seam is handed
    the authenticated ``user_id`` so it resolves THAT user's OWN OAuth token
    server-side), adds ``origin`` + pushes. Per-user isolation: the work dir is
    resolved through the same JWT-scoped resolver as every other endpoint, and the
    creator is given the requesting user's id so it acts only with that user's own
    token — never another user's.
    """
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_create_remote(
            _git_runner_factory(work_dir),
            body.name,
            body.provider,
            create_repo=_repo_creator,
            user_id=user_id,
        )
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.post('/pull')
async def git_pull(request: Request, body: PullBody):
    """`POST /api/v1/git/pull` — rebase-autostash pull (PRD §11.2)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_pull(_git_runner_factory(work_dir))
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.post('/push')
async def git_push(request: Request, body: PushBody):
    """`POST /api/v1/git/push` — fast-forward push, never --force (PRD §11.3)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_push(_git_runner_factory(work_dir), body.branch)
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.get('/diff')
async def git_diff(
    request: Request,
    conversation_id: str = Query(...),
    source_branch: Optional[str] = Query(None),
    target_branch: Optional[str] = Query(None),
):
    """`GET /api/v1/git/diff` — changed-files summary for the merge sheet (§11.4)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, conversation_id)
    try:
        return do_diff(_git_runner_factory(work_dir), source_branch, target_branch)
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.post('/merge')
async def git_merge(request: Request, body: MergeBody):
    """`POST /api/v1/git/merge` — merge source→target + push target (§11.4)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_merge(_git_runner_factory(work_dir), body.source_branch, body.target_branch)
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.post('/pull-request')
async def git_pull_request(request: Request, body: PullRequestBody):
    """`POST /api/v1/git/pull-request` — push source + open a PR (§11.4)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, body.conversation_id)
    try:
        return do_pull_request(
            _git_runner_factory(work_dir),
            body.source_branch,
            body.target_branch,
            title=body.title,
            body=body.body,
            open_pr=_pr_opener,
        )
    except GitOpError as exc:
        return _error_response(exc)


@git_ops_router.get('/branches/search')
async def git_branches_search(
    request: Request,
    conversation_id: str = Query(...),
    query: Optional[str] = Query(None),
):
    """`GET /api/v1/git/branches/search` — read-only branch list (§11.5)."""
    user_id = await _require_user_id(request)
    work_dir = _resolve_work_dir(user_id, conversation_id)
    try:
        return do_branches_search(_git_runner_factory(work_dir), query)
    except GitOpError as exc:
        return _error_response(exc)


__all__ = [
    'git_ops_router',
    'configure_git_ops',
    'WorkDirResolver',
    'GitOpError',
    'GitResult',
    'RemoteInfo',
    'CreatedRemote',
    'make_git_runner',
]
