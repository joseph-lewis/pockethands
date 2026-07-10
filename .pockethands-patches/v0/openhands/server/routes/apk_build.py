"""FastAPI router for the server-side APK build farm (PRD §2, T-IA2).

GoCode "Install" button — the server acts as a middle-man build farm: it clones
a user's GitHub/GitLab Android repo, builds a RELEASE APK in the dedicated
`apk-builder` SDK container (T-IA1), signs it with the server-held GoCode
installer keystore, and streams the signed `.apk` back to the phone, which
installs it on-device. This module mounts the four endpoints the Flutter live
build sheet (T-IA6) drives:

    POST /api/v1/apk/build              — start a build → {buildId} (returns now)
    GET  /api/v1/apk/build/:id/stream   — SSE of clone→build→sign→stash stages
    GET  /api/v1/apk/build/:id/result   — the final job JSON (poll / reconnect)
    GET  /api/v1/apk/build/:id/apk      — the signed .apk, streamed, sha256 header

All four are NEW (none exist upstream) — additive overlay code that only takes
effect inside the OpenHands server image once a HUMAN rebuilds the WSL image per
runbook §2.5 (T-IA3). The PURE flow (the state machine, the per-user path layout,
keystore + signing, type detection, failure classification) lives in
`apk_build_flow.py` so it imports + unit-tests without FastAPI (mirrors how
`git_ops_flow.py` backs `routes/git_ops.py`). This module is the thin web
adapter: it validates the request, owns the in-process job registry + the
bounded worker pool, runs `run_build_job` off the event loop, and fans the stage
events out over SSE.

Per-user isolation (PRD §5, non-negotiable): the build's `user_id` is the JWT
`sub` (`_require_user_id`), the request body is `extra="forbid"` (a client can
NOT smuggle a `user_id`), and every `/stream` `/result` `/apk` call re-derives
ownership server-side — a build id that is not the caller's reads as 404, never
cross-user. The long-running build follows the Ralph-supervisor pattern: return
a `buildId` immediately, stream progress, finalize; the request thread NEVER
blocks on the (minutes-long) build.
"""
from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import os
import shlex
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Optional, Sequence

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel, ConfigDict

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.apk_build_flow import (
    BuildDeps,
    BuildError,
    BuildJob,
    BuildStatus,
    CommandResult,
    check_disk_space,
    installer_keystore_path,
    is_valid_build_id,
    make_command_runner,
    new_build_id,
    out_root,
    output_apk_path,
    reap_output_apks,
    run_build_job,
    validate_provider,
    validate_repo,
)
from openhands.server.routes.apk_detect_flow import (
    ProviderClient,
    detect_cache_key,
    detect_installable,
)

logger = logging.getLogger(__name__)

apk_build_router = APIRouter(prefix='/api/v1/apk', tags=['apk'])

#: Seconds of stream idleness after which a `heartbeat` SSE frame is emitted —
#: keeps load balancers / Cloudflare / Caddy from reaping the build connection
#: (mirrors `routes/ralph.py`'s SSE_HEARTBEAT_SEC).
SSE_HEARTBEAT_SEC = 30.0

#: Bounded worker pool: max concurrent server-side builds (PRD §3.3). Small by
#: default so one box can't be starved; the rest queue on the semaphore. The
#: per-user 1-in-flight cap (below) is enforced separately, before queueing.
_MAX_CONCURRENT_BUILDS = int(os.getenv('POCKETHANDS_APK_MAX_BUILDS', '2'))

#: Minimum seconds between opportunistic TTL-reaper sweeps (PRD §3.3, T-IA8).
#: The reaper runs lazily on `/build` requests rather than as a standalone timer
#: task (no app-lifecycle hook to wire), throttled to this interval so the
#: out-root tree isn't walked on every request.
_REAP_INTERVAL_SEC = float(os.getenv('POCKETHANDS_APK_REAP_INTERVAL', '900'))
_last_reap_at = 0.0


async def _maybe_reap() -> None:
    """Run a throttled, best-effort TTL sweep of stashed output APKs (§3.3).

    Off-loads the filesystem walk to a worker thread so the event loop never
    blocks; swallows any error (the sweep is best-effort and must never break a
    build request)."""
    global _last_reap_at
    now = time.time()
    if now - _last_reap_at < _REAP_INTERVAL_SEC:
        return
    _last_reap_at = now
    try:
        res = await asyncio.to_thread(reap_output_apks, now=now)
        if res.get('reaped'):
            logger.info(
                'apk reaper: removed %d stale APK(s), freed %d bytes',
                res['reaped'], res['freed_bytes'],
            )
    except Exception:  # pragma: no cover - best effort
        logger.warning('apk reaper sweep failed', exc_info=True)


# --------------------------------------------------------------------------
# Clone-token + command-runner wiring seam (configured once at app start).
# Mirrors `routes/git_ops.py`'s configure_git_ops / `ralph.py`'s
# configure_supervisor: the real token resolver (the user's linked-provider
# OAuth token) + the real container-backed build callables are bound at
# integration time; tests inject fakes via the same call.
# --------------------------------------------------------------------------

#: (user_id, git_provider) -> the git token to clone with (the user's own).
TokenResolver = Callable[[str, str], Optional[str]]

_token_resolver: Optional[TokenResolver] = None
_build_deps_factory: Optional[Callable[[Optional[str]], BuildDeps]] = None
_detect_client_factory: Optional[Callable[[Optional[str]], ProviderClient]] = None


def configure_apk_build(
    *,
    token_resolver: TokenResolver,
    build_deps_factory: Optional[Callable[[Optional[str]], BuildDeps]] = None,
    detect_client_factory: Optional[Callable[[Optional[str]], ProviderClient]] = None,
) -> None:
    """Install the process-wide clone-token resolver + build/detect factories.

    Called once from the app factory. ``token_resolver`` maps the caller's
    identity + provider to that user's OWN git token (user A can never clone or
    probe user B's private repo — PRD §5). ``build_deps_factory(token)`` yields
    the injected :class:`BuildDeps` (clone/build/sign) for a build;
    ``detect_client_factory(token)`` yields the :class:`ProviderClient`
    (tree/languages/file) the §3.2 detection probe drives. The default factories
    shell out to git + the ``apk-builder`` container, and hit the GitHub/GitLab
    REST APIs, respectively. Tests inject fakes via the same call.
    """
    global _token_resolver, _build_deps_factory, _detect_client_factory
    _token_resolver = token_resolver
    if build_deps_factory is not None:
        _build_deps_factory = build_deps_factory
    if detect_client_factory is not None:
        _detect_client_factory = detect_client_factory


def _resolve_token(user_id: str, provider: str) -> Optional[str]:
    if _token_resolver is None:  # pragma: no cover - guarded by configure_apk_build
        raise HTTPException(503, 'apk build is not configured')
    try:
        return _token_resolver(user_id, provider)
    except Exception as exc:  # pragma: no cover - defensive
        logger.warning('apk clone-token resolve failed for %s: %s', user_id, exc)
        return None


def _make_deps(token: Optional[str]) -> BuildDeps:
    if _build_deps_factory is not None:
        return _build_deps_factory(token)
    return _default_build_deps(token)


def _make_detect_client(token: Optional[str]) -> ProviderClient:
    if _detect_client_factory is not None:
        return _detect_client_factory(token)
    return _default_detect_client(token)


# --------------------------------------------------------------------------
# Auth (mirrors git_ops / ralph)
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# --------------------------------------------------------------------------
# In-process job registry + bounded worker pool
# --------------------------------------------------------------------------


class _JobState:
    """A live build: the :class:`BuildJob`, its subscribers' event queues, and a
    `done` flag so a late `/stream` reader replays the terminal event + closes."""

    def __init__(self, job: BuildJob) -> None:
        self.job = job
        self.subscribers: list[asyncio.Queue] = []
        self.done = asyncio.Event()
        self.events: list[dict[str, Any]] = []  # replay buffer for late readers

    def publish(self, event: dict[str, Any]) -> None:
        self.events.append(event)
        for q in list(self.subscribers):
            with contextlib.suppress(Exception):
                q.put_nowait(event)


class _Registry:
    """Process-wide build registry + concurrency governor (PRD §3.3)."""

    def __init__(self, max_concurrent: int) -> None:
        self._jobs: dict[str, _JobState] = {}
        self._sema = asyncio.Semaphore(max(1, max_concurrent))
        self._inflight_users: set[str] = set()

    def get(self, build_id: str) -> Optional[_JobState]:
        return self._jobs.get(build_id)

    def user_has_inflight(self, user_id: str) -> bool:
        return user_id in self._inflight_users

    def register(self, state: _JobState) -> None:
        self._jobs[state.job.build_id] = state
        self._inflight_users.add(state.job.user_id)

    def finish(self, state: _JobState) -> None:
        self._inflight_users.discard(state.job.user_id)

    @property
    def sema(self) -> asyncio.Semaphore:
        return self._sema


_registry = _Registry(_MAX_CONCURRENT_BUILDS)


def _reset_registry_for_tests(max_concurrent: int = _MAX_CONCURRENT_BUILDS) -> None:
    """Test hook — fresh registry between cases (never called in production)."""
    global _registry
    _registry = _Registry(max_concurrent)


# --------------------------------------------------------------------------
# Detection result cache (PRD §3.2 "cached per (repo, ref)") — so the projects
# list isn't probing the provider tree API on every render. Per-user keyed so a
# private-repo result is never served across users.
# --------------------------------------------------------------------------

#: Detection cache TTL (seconds). A repo's installability rarely changes; a short
#: TTL keeps the projects list cheap while still picking up a new commit eventually.
_DETECT_TTL_SEC = float(os.getenv('POCKETHANDS_APK_DETECT_TTL', '300'))


class _DetectCache:
    """A tiny TTL cache for detection results, keyed by (user, repo, provider, ref)."""

    def __init__(self, ttl_sec: float) -> None:
        self._ttl = ttl_sec
        self._entries: dict[str, tuple[float, dict[str, Any]]] = {}

    def get(self, key: str, now: float) -> Optional[dict[str, Any]]:
        hit = self._entries.get(key)
        if hit is None:
            return None
        expires_at, value = hit
        if now >= expires_at:
            self._entries.pop(key, None)
            return None
        return value

    def put(self, key: str, value: dict[str, Any], now: float) -> None:
        self._entries[key] = (now + self._ttl, value)


_detect_cache = _DetectCache(_DETECT_TTL_SEC)


def _reset_detect_cache_for_tests(ttl_sec: float = _DETECT_TTL_SEC) -> None:
    """Test hook — fresh detection cache between cases (never called in prod)."""
    global _detect_cache
    _detect_cache = _DetectCache(ttl_sec)


# --------------------------------------------------------------------------
# Request model
# --------------------------------------------------------------------------


class BuildBody(BaseModel):
    """`POST /build` body. ``extra="forbid"`` so a client can NOT smuggle a
    ``user_id`` (PRD §5) — the identity is taken from the JWT only."""

    model_config = ConfigDict(extra='forbid')

    repo: str
    gitProvider: str
    ref: Optional[str] = None
    moduleDir: Optional[str] = None
    #: Flavour/product-flavour key to build (PRD S3). None → single-flavour repo.
    flavour: Optional[str] = None
    #: Optional Dart entrypoint override (flutter `-t <path>`).
    entrypoint: Optional[str] = None


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@apk_build_router.post('/build')
async def apk_build_start(request: Request, body: BuildBody):
    """`POST /api/v1/apk/build` → ``{buildId}`` (returns immediately, PRD §2).

    Validates the request, enforces the per-user 1-in-flight cap (429), registers
    the job, and launches the build off the event loop. The phone then opens
    ``/stream`` for live progress.
    """
    user_id = await _require_user_id(request)
    try:
        repo = validate_repo(body.repo)
        provider = validate_provider(body.gitProvider)
    except BuildError as exc:
        return _error_response(exc)

    # Opportunistic TTL reap THEN the df-style low-space guard (PRD §3.3, T-IA8):
    # reaping stale APKs first means space it frees is reflected in the guard, so
    # a box that's merely cluttered with old outputs recovers itself instead of
    # refusing the build.
    await _maybe_reap()
    try:
        check_disk_space(out_path=out_root())
    except BuildError as exc:
        return _error_response(exc)

    if _registry.user_has_inflight(user_id):
        raise HTTPException(
            429,
            {'reason': 'build_in_flight',
             'detail': 'You already have a build running. Wait for it to finish.'},
        )

    job = BuildJob(
        build_id=new_build_id(),
        user_id=user_id,
        repo=repo,
        git_provider=provider,
        ref=(body.ref or None),
        module_dir=(body.moduleDir or ''),
        flavour=(body.flavour or None),
        entrypoint=(body.entrypoint or None),
    )
    state = _JobState(job)
    _registry.register(state)

    token = _resolve_token(user_id, provider)
    asyncio.ensure_future(_run_job(state, token))

    return {'buildId': job.build_id, 'status': job.status}


async def _run_job(state: _JobState, token: Optional[str]) -> None:
    """Run one build under the bounded worker pool, fanning stage events out to
    subscribers. The blocking `run_build_job` runs in a thread so the event loop
    (and every other build's SSE stream) stays responsive."""
    loop = asyncio.get_event_loop()

    def _emit(event: dict[str, Any]) -> None:
        # `run_build_job` runs in a worker thread; hop back to the loop to touch
        # the asyncio queues safely.
        loop.call_soon_threadsafe(state.publish, event)

    try:
        async with _registry.sema:
            deps = _make_deps(token)
            await asyncio.to_thread(run_build_job, state.job, deps, emit=_emit)
    except Exception:  # pragma: no cover - run_build_job never raises
        logger.exception('apk build %s failed to run', state.job.build_id)
        state.job.status = BuildStatus.ERROR
        state.job.error_reason = 'internal_error'
        state.publish({'stage': BuildStatus.ERROR, 'status': BuildStatus.ERROR,
                       **state.job.to_public()})
    finally:
        _registry.finish(state)
        loop.call_soon_threadsafe(state.done.set)


def _owned_state_or_404(build_id: str, user_id: str) -> _JobState:
    """Resolve a build the caller OWNS, or 404 (never leak another user's id)."""
    if not is_valid_build_id(build_id):
        raise HTTPException(404, {'reason': 'no_build', 'detail': 'unknown buildId'})
    state = _registry.get(build_id)
    if state is None or state.job.user_id != user_id:
        raise HTTPException(404, {'reason': 'no_build', 'detail': 'unknown buildId'})
    return state


@apk_build_router.get('/build/{build_id}/stream')
async def apk_build_stream(request: Request, build_id: str) -> StreamingResponse:
    """`GET /api/v1/apk/build/:id/stream` — SSE of the build stages (PRD §2)."""
    user_id = await _require_user_id(request)
    state = _owned_state_or_404(build_id, user_id)
    return StreamingResponse(
        _sse_event_stream(state),
        media_type='text/event-stream',
        headers={'Cache-Control': 'no-cache', 'X-Accel-Buffering': 'no'},
    )


@apk_build_router.get('/build/{build_id}/result')
async def apk_build_result(request: Request, build_id: str) -> dict:
    """`GET /api/v1/apk/build/:id/result` — the final/current job JSON (PRD §2)."""
    user_id = await _require_user_id(request)
    state = _owned_state_or_404(build_id, user_id)
    return state.job.to_public()


@apk_build_router.get('/build/{build_id}/apk')
async def apk_build_download(request: Request, build_id: str) -> StreamingResponse:
    """`GET /api/v1/apk/build/:id/apk` — the signed `.apk`, streamed.

    Emits the sha256 + size + package id in headers so the phone can verify the
    download before the channel install (PRD §2 / T-IA5). Only the OWNER can
    fetch — a foreign build id reads as 404.
    """
    user_id = await _require_user_id(request)
    state = _owned_state_or_404(build_id, user_id)
    job = state.job
    if job.status != BuildStatus.OK or not job.apk_ready:
        raise HTTPException(
            409, {'reason': 'not_ready', 'detail': f'build is {job.status}'}
        )
    path = output_apk_path(user_id, build_id)
    if not path.is_file():
        raise HTTPException(
            410, {'reason': 'apk_gone', 'detail': 'the built APK has been reaped'}
        )
    headers = {
        'Content-Disposition': f'attachment; filename="{build_id}.apk"',
        'X-Apk-Sha256': job.sha256 or '',
        'X-Apk-Size': str(job.size or path.stat().st_size),
        'Content-Length': str(job.size or path.stat().st_size),
    }
    if job.package_id:
        headers['X-Apk-Package'] = job.package_id
    return StreamingResponse(
        _file_iterator(path),
        media_type='application/vnd.android.package-archive',
        headers=headers,
    )


@apk_build_router.get('/detect')
async def apk_detect(
    request: Request,
    repo: str = Query(...),
    gitProvider: str = Query(...),
    ref: Optional[str] = Query(None),
) -> dict:
    """`GET /api/v1/apk/detect` — the SOLID install gate (PRD §3.2, T-IA4).

    Returns ``{installable, kind, moduleDir, candidates[], packageId?, reason}``
    using the §3.2.1 language-data cheap gate + the §3.2.2 recursive multi-module
    file probe (provider tree API, no full clone). Cached per
    (user, repo, provider, ref). The repo is probed with the CALLER's own git
    token (resolved server-side) so user A can never probe user B's private repo.
    """
    user_id = await _require_user_id(request)
    try:
        clean_repo = validate_repo(repo)
        provider = validate_provider(gitProvider)
    except BuildError as exc:
        return _error_response(exc)

    now = time.monotonic()
    cache_key = f'{user_id}\x1f{detect_cache_key(clean_repo, provider, ref)}'
    cached = _detect_cache.get(cache_key, now)
    if cached is not None:
        return {**cached, 'cached': True}

    token = _resolve_token(user_id, provider)
    client = _make_detect_client(token)
    try:
        result = await asyncio.to_thread(
            detect_installable, clean_repo, provider, ref, client
        )
    except BuildError as exc:
        return _error_response(exc)

    _detect_cache.put(cache_key, result, now)
    return {**result, 'cached': False}


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _error_response(exc: BuildError) -> JSONResponse:
    body: dict[str, Any] = {'reason': exc.reason, 'detail': exc.detail}
    if exc.classified is not None:
        body['classified'] = exc.classified
    return JSONResponse(status_code=exc.status, content=body)


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _format_sse(event: str, data: dict) -> str:
    """Render one stage event as an SSE `event:`/`data:` frame (mirrors ralph.py)."""
    return f'event: {event}\ndata: {json.dumps(data)}\n\n'


async def _sse_event_stream(
    state: _JobState,
    *,
    heartbeat_sec: float = SSE_HEARTBEAT_SEC,
) -> AsyncIterator[str]:
    """Proxy a build's stage events as SSE frames, with idle heartbeats.

    Replays any events already emitted (so a `/stream` opened mid-build doesn't
    miss the early stages), then tails live events until the job is terminal.
    """
    queue: asyncio.Queue = asyncio.Queue()
    state.subscribers.append(queue)
    try:
        # Replay buffered events first.
        for event in list(state.events):
            yield _format_sse(str(event.get('status', 'message')), event)
        if state.done.is_set() and queue.empty():
            return
        elapsed = 0.0
        while True:
            try:
                event = await asyncio.wait_for(queue.get(), timeout=heartbeat_sec)
            except asyncio.TimeoutError:
                if state.done.is_set():
                    break
                elapsed += heartbeat_sec
                yield _format_sse(
                    'heartbeat', {'at': _utcnow_iso(), 'elapsed_sec': int(elapsed)}
                )
                continue
            yield _format_sse(str(event.get('status', 'message')), event)
            if event.get('status') in (BuildStatus.OK, BuildStatus.ERROR):
                break
    finally:
        with contextlib.suppress(ValueError):
            state.subscribers.remove(queue)


def _file_iterator(path: Path, *, chunk: int = 1 << 16) -> Any:
    def _gen():
        with path.open('rb') as fh:
            while True:
                block = fh.read(chunk)
                if not block:
                    break
                yield block

    return _gen()


# --------------------------------------------------------------------------
# Default container-backed build deps (production wiring; bypassed in tests).
# --------------------------------------------------------------------------

#: The pinned apk-builder image tag (T-IA1). Overridable at deploy.
_BUILDER_IMAGE = os.getenv('POCKETHANDS_APK_BUILDER_IMAGE', 'apk-builder:v1')


def _default_build_deps(token: Optional[str]) -> BuildDeps:
    """Real subprocess-backed deps: git clone (with the user's token), a one-shot
    `apk-builder` container build, and apksigner. Wired only in production — the
    unit tests inject fakes through :func:`configure_apk_build`.

    Keystore creation (``keytool``) and release signing (``apksigner``) run INSIDE
    the same ``apk-builder`` container that runs ``flutter build apk`` — the
    openhands-app host container ships no JDK/keytool/apksigner, so doing them on
    the host failed with ``keystore_error`` (found by the APK real-E2E,
    2026-06-06, T-E0). The server keystore secret dir is bind-mounted read-write
    at its real host path so the generated keystore lands where the host
    ``ensure_installer_keystore``/``os.chmod`` also see it; for signing, the build
    checkout that holds the produced APK is mounted too. Paths are identical
    inside and outside the container, so no path translation is needed.
    """
    run = make_command_runner()

    def _clone(
        repo: str, provider: str, ref: Optional[str], dest: Path
    ) -> CommandResult:
        host = 'github.com' if provider == 'github' else 'gitlab.com'
        # The token is embedded in the remote URL for the clone only; never
        # logged and never persisted (the checkout is wiped in `finally`).
        # Provider-specific basic-auth username: GitHub accepts a bare token as
        # the username (`https://TOKEN@github.com/...`), but GitLab treats a bare
        # token as a *username* and then prompts for a password — the clone fails
        # with "could not read Password". GitLab OAuth/PAT tokens must use the
        # `oauth2:TOKEN@` form. (Found by the APK real-E2E, 2026-06-06.)
        if not token:
            auth = ''
        elif provider == 'gitlab':
            auth = f'oauth2:{token}@'
        else:
            auth = f'{token}@'
        url = f'https://{auth}{host}/{repo}.git'
        argv = ['git', 'clone', '--depth', '1']
        if ref:
            argv += ['--branch', ref]
        argv += [url, str(dest)]
        return run(argv, None)

    def _build(
        kind: str,
        checkout: Path,
        module_dir: str,
        flavour: Optional[str] = None,
        entrypoint: Optional[str] = None,
    ) -> CommandResult:
        # Mount the WHOLE checkout at /work (not just the module subdir) and set
        # the container workdir to the module subpath. A monorepo subdir build
        # resolves paths ABOVE module_dir — e.g. a Dart pub workspace
        # (`resolution: workspace` walks up to the workspace-root pubspec.yaml), a
        # `path: ../shared` dependency, or a parent `settings.gradle` — none of
        # which are visible when only `<checkout>/<module_dir>` is mounted. The
        # old `-v <checkout>/<module_dir>:/work` made every such subdir build
        # fail fast (`flutter pub get` could not find the workspace root) → a
        # redacted `build_failed` / `classified.kind:unknown`. Mounting the whole
        # checkout matches the chown below (which already covers the entire
        # checkout for exactly this reason) and is behaviour-preserving: a root
        # build (module_dir='') → `-w /work` (identical to before), and a
        # self-contained subdir build runs in the same workdir with the parent
        # merely visible (unused → no behaviour change). (Found by the APK
        # real-E2E subdir build of flutter/samples `animations`, T-E4 follow-up,
        # v60.)
        rel = module_dir.strip('/') if module_dir else ''
        cwd_in = f'/work/{rel}' if rel else '/work'
        # The clone runs as root in the openhands-app host container, so the
        # checkout tree is owned by uid 0. The apk-builder image runs the build
        # as the non-root `builder` user (uid 10001), which therefore could not
        # write `pubspec.lock`, `.dart_tool/`, or `build/` into the root-owned
        # checkout — `flutter pub get` died with "Cannot open file ... pubspec.lock
        # (OS Error: Permission denied, errno = 13)". Hand the whole checkout to
        # the builder uid first so the offline-prepared writes land. We chown the
        # *entire* checkout (not just the module dir) because the build resolves
        # paths above module_dir (e.g. a melos/monorepo root). (Found by the APK
        # real-E2E, 2026-06-06, v58.)
        builder_uid = os.getenv('POCKETHANDS_APK_BUILDER_UID', '10001')
        run(['chown', '-R', f'{builder_uid}:{builder_uid}', str(checkout)], None)
        if kind == 'flutter':
            inner = 'flutter build apk --release'
            if flavour:
                inner += f' --flavor {shlex.quote(flavour)}'
            if entrypoint:
                inner += f' -t {shlex.quote(entrypoint)}'
        else:
            if flavour:
                # Gradle productFlavor task: assemble<Flavour>Release
                # (capitalise the first char; e.g. staging → assembleStagingRelease).
                task = f'assemble{flavour[:1].upper()}{flavour[1:]}Release'
                inner = f'./gradlew {shlex.quote(task)}'
            else:
                inner = './gradlew assembleRelease'
        # `flutter pub get` (Dart pub) and the Android Gradle build both fetch
        # dependencies from pub.dev / Maven / the Gradle distribution service at
        # build time — there is no fully-vendored offline cache in the builder
        # image (PUB_CACHE is empty), so the original `--network none` made every
        # real build fail at `pub get`. Allow egress for dependency resolution;
        # the build still runs non-root, resource-capped, and the clone token is
        # never present inside this container (it only lived in the clone URL).
        # Opt back into airgap with POCKETHANDS_APK_BUILD_NETWORK=none once a
        # warmed offline cache exists. (Found by the APK real-E2E, 2026-06-06, v58.)
        net = os.getenv('POCKETHANDS_APK_BUILD_NETWORK', 'bridge')
        argv = [
            'docker', 'run', '--rm', '--network', net,
            '--memory', os.getenv('POCKETHANDS_APK_MEM', '4g'),
            '--cpus', os.getenv('POCKETHANDS_APK_CPUS', '2'),
            '-v', f'{checkout}:/work', '-w', cwd_in,
            _BUILDER_IMAGE, 'bash', '-lc', inner,
        ]
        return run(argv, None)

    def _builder_run(
        argv: Sequence[str], cwd: Optional[str] = None
    ) -> CommandResult:
        """``BuildDeps.run`` — run a JDK tool inside the apk-builder container.

        The pure flow calls this ONLY for ``keytool -genkeypair`` (server
        installer-keystore creation). keytool lives in the container's JDK (not on
        the host), so the call is wrapped in a one-shot ``apk-builder`` container
        with the keystore secret dir bind-mounted read-write at its real path. A
        login shell (``bash -lc``) is used so the image's JAVA_HOME/bin is on PATH
        (same convention as the ``flutter build apk`` step).
        """
        secrets_dir = str(installer_keystore_path().parent)
        inner = shlex.join([str(a) for a in argv])
        return run(
            [
                'docker', 'run', '--rm', '--network', 'none',
                '-v', f'{secrets_dir}:{secrets_dir}',
                _BUILDER_IMAGE, 'bash', '-lc', inner,
            ],
            None,
        )

    def _sign(apk: Path, keystore: Path) -> CommandResult:
        from openhands.server.routes.apk_build_flow import _keystore_password

        # apksigner lives under $ANDROID_HOME/build-tools/*/ and is NOT on PATH —
        # locate the newest one. The release APK is already zipaligned by the
        # Flutter/Gradle build and apksigner preserves alignment, so we re-sign in
        # place with the GoCode installer keystore (no separate zipalign step).
        # The keystore password is passed via the container env (apksigner's
        # `env:` form) so it never appears on a command line and is never logged.
        apk_dir = str(apk.parent)
        secrets_dir = str(Path(keystore).parent)
        inner = (
            'set -euo pipefail; '
            'APKSIGNER="$(command -v apksigner || '
            'ls "$ANDROID_HOME"/build-tools/*/apksigner 2>/dev/null '
            '| sort -V | tail -n1)"; '
            'if [ -z "$APKSIGNER" ]; then echo "apksigner not found" >&2; exit 127; fi; '
            f'"$APKSIGNER" sign --ks {shlex.quote(str(keystore))} '
            '--ks-pass env:GOCODE_KS_PASS '
            f'--ks-key-alias gocode-installer {shlex.quote(str(apk))}'
        )
        return run(
            [
                'docker', 'run', '--rm', '--network', 'none',
                '-e', f'GOCODE_KS_PASS={_keystore_password()}',
                '-v', f'{apk_dir}:{apk_dir}',
                '-v', f'{secrets_dir}:{secrets_dir}',
                _BUILDER_IMAGE, 'bash', '-lc', inner,
            ],
            None,
        )

    # Known-exact secrets the surfaced build log must be scrubbed of (PRD §5):
    # the user's clone token and the server keystore password. These NEVER appear
    # in a build log under normal operation (the token only lived in the clone
    # URL inside the host process; the keystore pw is passed via container env),
    # but we redact them defensively so even an unexpected echo can't leak.
    from openhands.server.routes.apk_build_flow import _keystore_password

    secrets: list[str] = []
    if token:
        secrets.append(token)
    with contextlib.suppress(Exception):
        secrets.append(_keystore_password())

    return BuildDeps(
        run=_builder_run, clone=_clone, build=_build, sign=_sign,
        secrets=tuple(secrets),
    )


# --------------------------------------------------------------------------
# Default HTTP-backed detection client (production wiring; bypassed in tests).
# Hits the GitHub/GitLab REST APIs with the caller's own token. urllib (stdlib)
# only — no extra dependency in the overlay. PRD §3.2 / §9 "tree API, no clone".
# --------------------------------------------------------------------------

#: Per-request timeout for the provider REST calls (seconds).
_DETECT_HTTP_TIMEOUT = float(os.getenv('POCKETHANDS_APK_DETECT_HTTP_TIMEOUT', '15'))
#: Max tree entries to consider (depth/size cap, PRD §3.2.2).
_DETECT_TREE_MAX = int(os.getenv('POCKETHANDS_APK_DETECT_TREE_MAX', '20000'))


def _default_detect_client(token: Optional[str]) -> ProviderClient:  # pragma: no cover - network
    """Real GitHub/GitLab provider client for the detection probe.

    Uses the recursive tree API (no clone), the languages API, and raw file
    fetches — all with the caller's own OAuth token (PRD §5). NEVER raises out of
    a file/languages fetch (those degrade to ``None``/``{}``); only ``list_tree``
    propagates a failure so the flow can mark an infra error.
    """
    import base64
    import urllib.error
    import urllib.parse
    import urllib.request

    def _get_json(url: str, *, accept: str = 'application/json') -> Any:
        headers = {'Accept': accept, 'User-Agent': 'GoCode-APK-Detect'}
        if token:
            headers['Authorization'] = f'Bearer {token}'
        req = urllib.request.Request(url, headers=headers)  # noqa: S310 - https only
        with urllib.request.urlopen(req, timeout=_DETECT_HTTP_TIMEOUT) as resp:  # noqa: S310
            return json.loads(resp.read().decode('utf-8'))

    def _get_text(url: str) -> Optional[str]:
        headers = {'User-Agent': 'GoCode-APK-Detect'}
        if token:
            headers['Authorization'] = f'Bearer {token}'
        try:
            req = urllib.request.Request(url, headers=headers)  # noqa: S310 - https only
            with urllib.request.urlopen(req, timeout=_DETECT_HTTP_TIMEOUT) as resp:  # noqa: S310
                return resp.read().decode('utf-8', errors='replace')
        except (urllib.error.URLError, OSError, ValueError):
            return None

    def _gitlab_pid(repo: str) -> str:
        return urllib.parse.quote(repo, safe='')

    def list_tree(repo: str, provider: str, ref: Optional[str]) -> list[str]:
        if provider == 'github':
            branch = ref
            if not branch:
                meta = _get_json(f'https://api.github.com/repos/{repo}')
                branch = meta.get('default_branch') or 'HEAD'
            data = _get_json(
                f'https://api.github.com/repos/{repo}/git/trees/'
                f'{urllib.parse.quote(branch, safe="")}?recursive=1'
            )
            tree = data.get('tree') or []
            return [
                e['path'] for e in tree[:_DETECT_TREE_MAX]
                if e.get('type') == 'blob' and e.get('path')
            ]
        # GitLab (paginated tree).
        pid = _gitlab_pid(repo)
        out: list[str] = []
        page = 1
        while len(out) < _DETECT_TREE_MAX:
            qs = {'recursive': 'true', 'per_page': '100', 'page': str(page)}
            if ref:
                qs['ref'] = ref
            url = (
                f'https://gitlab.com/api/v4/projects/{pid}/repository/tree?'
                + urllib.parse.urlencode(qs)
            )
            try:
                entries = _get_json(url)
            except (urllib.error.URLError, OSError, ValueError):
                break
            if not entries:
                break
            for e in entries:
                if e.get('type') == 'blob' and e.get('path'):
                    out.append(e['path'])
            if len(entries) < 100:
                break
            page += 1
        return out[:_DETECT_TREE_MAX]

    def get_languages(repo: str, provider: str) -> dict[str, float]:
        try:
            if provider == 'github':
                data = _get_json(f'https://api.github.com/repos/{repo}/languages')
            else:
                pid = _gitlab_pid(repo)
                data = _get_json(
                    f'https://gitlab.com/api/v4/projects/{pid}/languages'
                )
            return {str(k): float(v) for k, v in (data or {}).items()}
        except (urllib.error.URLError, OSError, ValueError, TypeError):
            return {}

    def get_file(
        repo: str, provider: str, ref: Optional[str], path: str
    ) -> Optional[str]:
        enc_path = urllib.parse.quote(path, safe='')
        if provider == 'github':
            qs = f'?ref={urllib.parse.quote(ref, safe="")}' if ref else ''
            data = None
            try:
                data = _get_json(
                    f'https://api.github.com/repos/{repo}/contents/'
                    f'{urllib.parse.quote(path)}{qs}'
                )
            except (urllib.error.URLError, OSError, ValueError):
                return None
            if isinstance(data, dict) and data.get('encoding') == 'base64':
                try:
                    return base64.b64decode(data.get('content') or '').decode(
                        'utf-8', errors='replace'
                    )
                except (ValueError, TypeError):
                    return None
            return None
        pid = _gitlab_pid(repo)
        qs = f'?ref={urllib.parse.quote(ref, safe="")}' if ref else ''
        return _get_text(
            f'https://gitlab.com/api/v4/projects/{pid}/repository/files/'
            f'{enc_path}/raw{qs}'
        )

    return ProviderClient(
        list_tree=list_tree, get_languages=get_languages, get_file=get_file
    )


__all__ = [
    'apk_build_router',
    'configure_apk_build',
    'TokenResolver',
    'BuildBody',
]
