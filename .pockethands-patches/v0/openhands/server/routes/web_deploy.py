"""FastAPI surface for the GoCode "Install → Web" pipeline (PRD §2.2, T-W1).

This is the web sibling of `routes/apk_build.py`. T-W1 ships the detection leg:

    GET /api/v1/web/detect?repo=&gitProvider=&ref=
        -> {installable, kind, moduleDir, buildCmd, outputDir, hostMode,
            packageManager, candidates[], slugSuggestion, reason, ...}

The build/publish/SSE/registry/host legs land in later tasks (T-W3…T-W6). The
pure detection logic lives in `web_detect_flow.py` (FastAPI-free, unit-tested on
the Mac). This module wires the endpoint, the per-(user,repo,provider,ref) cache,
and the real GitHub/GitLab provider client, and exposes the
`configure_web_deploy(token_resolver=…)` seam the app factory calls once (reusing
the SAME per-user provider-token resolver the APK path already builds — PRD §2.1
"do not add a second token store").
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
from typing import Any, AsyncIterator, Callable, Optional

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel, ConfigDict

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.apk_build_flow import (
    BuildError,
    CommandResult,
    make_command_runner,
    validate_provider,
    validate_repo,
)
from openhands.server.routes.web_build_flow import (
    WebBuildDeps,
    WebDeployJob,
    WebDeployStatus,
    is_valid_deploy_id,
    new_deploy_id,
    run_web_deploy_job,
)
from openhands.server.routes.web_detect_flow import (
    ProviderClient,
    detect_web_installable,
    slugify,
    web_detect_cache_key,
)
from openhands.server.routes.web_host import tls_ask_is_live
from openhands.server.routes.web_reaper import teardown_site
from openhands.server.routes.web_registry import (
    WebRegistry,
    WebSiteRecord,
    reserved_slugs,
)

logger = logging.getLogger(__name__)

web_deploy_router = APIRouter(prefix='/api/v1/web', tags=['web'])


# --------------------------------------------------------------------------
# Clone-token + detect-client wiring seam (configured once at app start).
# Mirrors `routes/apk_build.py`'s configure_apk_build: the real token resolver
# (the user's linked-provider OAuth token) + the real provider client are bound
# at integration time; tests inject fakes via the same call.
# --------------------------------------------------------------------------

#: (user_id, git_provider) -> the git token to clone/probe with (the user's own).
TokenResolver = Callable[[str, str], Optional[str]]

_token_resolver: Optional[TokenResolver] = None
_detect_client_factory: Optional[Callable[[Optional[str]], ProviderClient]] = None
_build_deps_factory: Optional[Callable[[Optional[str]], WebBuildDeps]] = None


def configure_web_deploy(
    *,
    token_resolver: TokenResolver,
    detect_client_factory: Optional[Callable[[Optional[str]], ProviderClient]] = None,
    build_deps_factory: Optional[Callable[[Optional[str]], WebBuildDeps]] = None,
) -> None:
    """Install the process-wide clone-token resolver + detect/build factories.

    Called once from the app factory. ``token_resolver`` maps the caller's
    identity + provider to that user's OWN git token (user A can never probe or
    clone user B's private repo — PRD §5). ``detect_client_factory(token)`` yields
    the :class:`ProviderClient` (tree/languages/file) the §3.1 probe drives;
    ``build_deps_factory(token)`` yields the injected :class:`WebBuildDeps`
    (clone/build) for a deploy. The defaults hit the GitHub/GitLab REST APIs and
    shell out to git + the ``web-builder`` container. Tests inject fakes via the
    same call.
    """
    global _token_resolver, _detect_client_factory, _build_deps_factory
    _token_resolver = token_resolver
    if detect_client_factory is not None:
        _detect_client_factory = detect_client_factory
    if build_deps_factory is not None:
        _build_deps_factory = build_deps_factory


def _make_build_deps(token: Optional[str]) -> WebBuildDeps:
    if _build_deps_factory is not None:
        return _build_deps_factory(token)
    return _default_build_deps(token)


def _resolve_token(user_id: str, provider: str) -> Optional[str]:
    if _token_resolver is None:  # pragma: no cover - guarded by configure_web_deploy
        raise HTTPException(503, 'web deploy is not configured')
    try:
        return _token_resolver(user_id, provider)
    except Exception as exc:  # pragma: no cover - defensive
        logger.warning('web clone-token resolve failed for %s: %s', user_id, exc)
        return None


def _make_detect_client(token: Optional[str]) -> ProviderClient:
    if _detect_client_factory is not None:
        return _detect_client_factory(token)
    return _default_detect_client(token)


# --------------------------------------------------------------------------
# Auth (mirrors apk_build / git_ops)
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# --------------------------------------------------------------------------
# In-process deploy registry + bounded worker pool (mirrors apk_build).
# --------------------------------------------------------------------------

#: Seconds of stream idleness after which a `heartbeat` SSE frame is emitted —
#: keeps load balancers / Caddy from reaping the deploy connection.
SSE_HEARTBEAT_SEC = 30.0

#: Bounded worker pool: max concurrent server-side web builds (PRD §3.3). Small
#: by default so one box can't be starved; the rest queue on the semaphore. The
#: per-user 1-in-flight cap is enforced separately, before queueing.
_MAX_CONCURRENT_DEPLOYS = int(os.getenv('POCKETHANDS_WEB_MAX_BUILDS', '2'))


class _DeployState:
    """A live deploy: the :class:`WebDeployJob`, its subscribers' event queues, and
    a `done` flag so a late `/stream` reader replays the terminal event + closes."""

    def __init__(self, job: WebDeployJob) -> None:
        self.job = job
        self.subscribers: list[asyncio.Queue] = []
        self.done = asyncio.Event()
        self.events: list[dict[str, Any]] = []  # replay buffer for late readers

    def publish(self, event: dict[str, Any]) -> None:
        self.events.append(event)
        for q in list(self.subscribers):
            with contextlib.suppress(Exception):
                q.put_nowait(event)


class _DeployRegistry:
    """Process-wide deploy registry + concurrency governor (PRD §3.3).

    Beyond the live-job map + per-user in-flight cap, this also holds the
    **coalesce-to-latest** queue (T-G7): a push that lands while a deploy is
    already running for the owner is not dropped — the webhook records its
    LATEST commit here (keyed by the target ``site_slug``; a rapid burst
    overwrites older commits) and :func:`_drain_coalesced_deploys` re-fires the
    most recent one the moment the in-flight deploy finishes (PRD §3.3 step 5
    "cancel in-flight, build latest" / §5.6 "coalesce rapid pushes to latest
    commit").
    """

    def __init__(self, max_concurrent: int) -> None:
        self._jobs: dict[str, _DeployState] = {}
        self._sema = asyncio.Semaphore(max(1, max_concurrent))
        self._inflight_users: set[str] = set()
        #: site_slug -> the `run_deploy` kwargs of the LATEST coalesced push
        #: waiting for the in-flight deploy to finish (latest-wins per key).
        self._coalesced: dict[str, dict[str, Any]] = {}

    def get(self, deploy_id: str) -> Optional[_DeployState]:
        return self._jobs.get(deploy_id)

    def user_has_inflight(self, user_id: str) -> bool:
        return user_id in self._inflight_users

    def register(self, state: _DeployState) -> None:
        self._jobs[state.job.deploy_id] = state
        self._inflight_users.add(state.job.user_id)

    def finish(self, state: _DeployState) -> None:
        self._inflight_users.discard(state.job.user_id)

    # -- coalesce-to-latest queue (T-G7) ----------------------------------
    def coalesce(self, key: str, deploy_kwargs: dict[str, Any]) -> None:
        """Record (latest-wins) a push that arrived while a deploy was running.

        ``key`` is the target ``site_slug`` and ``deploy_kwargs`` is the exact
        :func:`run_deploy` call the webhook would have made. Re-recording the
        same key OVERWRITES the older entry, so only the most recent commit of a
        rapid burst is ever built (PRD §5.6). Drained on the next deploy finish
        for that owner by :func:`_drain_coalesced_deploys`.
        """
        self._coalesced[key] = deploy_kwargs

    def has_coalesced(self, key: str) -> bool:
        return key in self._coalesced

    def pop_coalesced_for_user(self, user_id: str) -> list[dict[str, Any]]:
        """Pop + return every coalesced push owned by ``user_id`` (latest per key)."""
        keys = [
            k for k, v in self._coalesced.items() if v.get('user_id') == user_id
        ]
        return [self._coalesced.pop(k) for k in keys]

    @property
    def sema(self) -> asyncio.Semaphore:
        return self._sema


_deploy_registry = _DeployRegistry(_MAX_CONCURRENT_DEPLOYS)


def _reset_deploy_registry_for_tests(
    max_concurrent: int = _MAX_CONCURRENT_DEPLOYS,
) -> None:
    """Test hook — fresh registry between cases (never called in production)."""
    global _deploy_registry
    _deploy_registry = _DeployRegistry(max_concurrent)


# --------------------------------------------------------------------------
# Persistent per-user slug/site registry (PRD §2.3, T-W4). Distinct from the
# in-process _DeployRegistry above (live jobs): this is the on-disk slug→user map
# + per-user site records that survive restarts and back slug/check + /sites.
# --------------------------------------------------------------------------

_site_registry = WebRegistry()


def _reset_site_registry_for_tests(registry: Optional[WebRegistry] = None) -> None:
    """Test hook — point the site registry at a temp root (never called in prod)."""
    global _site_registry
    _site_registry = registry if registry is not None else WebRegistry()


class WebDeployBody(BaseModel):
    """`POST /deploy` body. ``extra="forbid"`` so a client can NOT smuggle a
    ``user_id`` (PRD §5) — the identity is taken from the JWT only."""

    model_config = ConfigDict(extra='forbid')

    repo: str
    gitProvider: str
    ref: Optional[str] = None
    moduleDir: Optional[str] = None
    slug: Optional[str] = None


# --------------------------------------------------------------------------
# Per-(user,repo,provider,ref) detection cache (mirrors apk_build._DetectCache)
# --------------------------------------------------------------------------

_DETECT_TTL_SEC = float(os.getenv('POCKETHANDS_WEB_DETECT_TTL', '300'))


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
    """Test hook: drop the process-wide detect cache (mirrors apk_build)."""
    global _detect_cache
    _detect_cache = _DetectCache(ttl_sec)


# --------------------------------------------------------------------------
# Endpoint
# --------------------------------------------------------------------------


@web_deploy_router.get('/detect')
async def web_detect(
    request: Request,
    repo: str = Query(...),
    gitProvider: str = Query(...),
    ref: Optional[str] = Query(None),
) -> dict:
    """`GET /api/v1/web/detect` — the web install gate (PRD §3.1, T-W1).

    Returns ``{installable, kind, moduleDir, buildCmd, outputDir, hostMode,
    packageManager, candidates[], slugSuggestion, reason}`` using the cheap
    language gate + the recursive multi-module file probe (provider tree API, no
    full clone). Cached per (user, repo, provider, ref). The repo is probed with
    the CALLER's own git token (resolved server-side) so user A can never probe
    user B's private repo.
    """
    user_id = await _require_user_id(request)
    try:
        clean_repo = validate_repo(repo)
        provider = validate_provider(gitProvider)
    except BuildError as exc:
        return _error_response(exc)

    now = time.monotonic()
    cache_key = f'{user_id}\x1f{web_detect_cache_key(clean_repo, provider, ref)}'
    cached = _detect_cache.get(cache_key, now)
    if cached is not None:
        return {**cached, 'cached': True}

    token = _resolve_token(user_id, provider)
    client = _make_detect_client(token)
    try:
        result = await asyncio.to_thread(
            detect_web_installable, clean_repo, provider, ref, client
        )
    except BuildError as exc:
        return _error_response(exc)

    _detect_cache.put(cache_key, result, now)
    return {**result, 'cached': False}


# --------------------------------------------------------------------------
# Build+publish endpoints (PRD §2.2, T-W3): POST /deploy + SSE stream + result.
# --------------------------------------------------------------------------


@web_deploy_router.post('/deploy')
async def web_deploy_start(request: Request, body: WebDeployBody):
    """`POST /api/v1/web/deploy` → ``{deployId, slug, status}`` (returns now).

    Validates the request, normalises the slug (full collision/registry is T-W4),
    enforces the per-user 1-in-flight cap (429), registers the job, and launches
    the build+publish off the event loop. The phone then opens ``/stream`` for
    live progress (clone→detect→build→publish→ready).
    """
    user_id = await _require_user_id(request)
    try:
        repo = validate_repo(body.repo)
        provider = validate_provider(body.gitProvider)
        # Allocate against the persistent registry so two repos get DISTINCT slugs
        # (auto-suffix on collision) and a reserved name is rejected (PRD §2.3,
        # T-W4). A re-deploy by the same user keeps its existing slug.
        slug = _site_registry.allocate_slug(
            body.slug, user_id, repo=repo, module_dir=(body.moduleDir or '')
        )
    except BuildError as exc:
        return _error_response(exc)

    if _deploy_registry.user_has_inflight(user_id):
        raise HTTPException(
            429,
            {'reason': 'deploy_in_flight',
             'detail': 'You already have a deploy running. Wait for it to finish.'},
        )

    job = run_deploy(
        user_id=user_id,
        repo=repo,
        provider=provider,
        site_slug=slug,
        ref=body.ref,
        module_dir=body.moduleDir or '',
        trigger='manual',
        actor=user_id,
    )

    return {'deployId': job.deploy_id, 'slug': job.slug, 'status': job.status}


def run_deploy(
    *,
    user_id: str,
    repo: str,
    provider: str,
    site_slug: str,
    ref: Optional[str] = None,
    module_dir: str = '',
    trigger: str = 'manual',
    actor: Optional[str] = None,
) -> WebDeployJob:
    """Shared deploy entrypoint for BOTH the manual `POST /web/deploy` route and
    the git-push auto-deploy webhook (T-G4) — the single `run_deploy(...)` the PRD
    §3.4 / T-G3 mandates so there is exactly ONE build implementation.

    Constructs the :class:`WebDeployJob`, registers it under the bounded worker
    pool + per-user in-flight set, resolves the owner's OWN clone token
    (``user_id``→token server-side, never the caller's body), and launches the
    build off the event loop via :func:`_run_deploy`. Returns the registered job
    (already QUEUED; progress arrives over `/stream`).

    ``trigger`` is ``manual`` or ``git_push``; ``actor`` is the triggering user /
    pusher. The webhook reuses the connection's existing ``site_slug`` (same URL,
    TTL resets — exactly like the manual redeploy) and passes the pushed commit as
    ``ref``. Callers own their OWN policy gates (the manual route's 429 in-flight
    cap; the webhook's debounce/coalesce in T-G7) BEFORE calling this.

    NOTE: must be invoked from within a running event loop (both call sites are
    async request handlers) — ``asyncio.ensure_future`` schedules the build there.
    """
    job = WebDeployJob(
        deploy_id=new_deploy_id(),
        user_id=user_id,
        repo=repo,
        git_provider=provider,
        slug=site_slug,
        ref=(ref or None),
        module_dir=(module_dir or ''),
        trigger=trigger,
        actor=actor,
    )
    state = _DeployState(job)
    _deploy_registry.register(state)

    token = _resolve_token(user_id, provider)
    asyncio.ensure_future(_run_deploy(state, token))
    return job


async def _run_deploy(state: _DeployState, token: Optional[str]) -> None:
    """Run one deploy under the bounded worker pool, fanning stage events out to
    subscribers. The blocking `run_web_deploy_job` runs in a thread so the event
    loop (and every other deploy's SSE stream) stays responsive."""
    loop = asyncio.get_event_loop()

    def _emit(event: dict[str, Any]) -> None:
        loop.call_soon_threadsafe(state.publish, event)

    try:
        async with _deploy_registry.sema:
            deps = _make_build_deps(token)
            await asyncio.to_thread(run_web_deploy_job, state.job, deps, emit=_emit)
        if state.job.status == WebDeployStatus.READY:
            # Record the slug→user binding so it survives a restart and backs
            # slug/check + GET /web/sites + the TTL reaper (PRD §2.3, T-W4). A
            # registry write must never fail the (already-published) deploy.
            with contextlib.suppress(Exception):
                await asyncio.to_thread(_persist_site_record, state.job)
    except Exception:  # pragma: no cover - run_web_deploy_job never raises
        logger.exception('web deploy %s failed to run', state.job.deploy_id)
        state.job.status = WebDeployStatus.ERROR
        state.job.error_reason = 'internal_error'
        state.publish({'stage': WebDeployStatus.ERROR,
                       'status': WebDeployStatus.ERROR, **state.job.to_public()})
    finally:
        _deploy_registry.finish(state)
        loop.call_soon_threadsafe(state.done.set)
        # Coalesce-to-latest (T-G7): a push that landed mid-deploy for this owner
        # was stored latest-wins; now that the in-flight deploy has cleared, build
        # the most recent commit (PRD §3.3 step 5). Re-firing schedules a fresh
        # async deploy via `run_deploy`; it never recurses synchronously.
        _drain_coalesced_deploys(state.job.user_id)


def _drain_coalesced_deploys(user_id: str) -> None:
    """Re-fire the latest coalesced push(es) for ``user_id`` after a deploy ends.

    A push that arrived while a deploy was in flight was stored (latest-wins,
    keyed by slug) by the webhook; with the in-flight deploy now cleared we
    rebuild the latest commit (PRD §3.3 step 5 / §5.6). Best-effort — a re-fire
    failure must NEVER crash the finishing deploy's teardown.
    """
    for kwargs in _deploy_registry.pop_coalesced_for_user(user_id):
        with contextlib.suppress(Exception):
            run_deploy(**kwargs)


def _owned_deploy_or_404(deploy_id: str, user_id: str) -> _DeployState:
    """Resolve a deploy the caller OWNS, or 404 (never leak another user's id)."""
    if not is_valid_deploy_id(deploy_id):
        raise HTTPException(404, {'reason': 'no_deploy', 'detail': 'unknown deployId'})
    state = _deploy_registry.get(deploy_id)
    if state is None or state.job.user_id != user_id:
        raise HTTPException(404, {'reason': 'no_deploy', 'detail': 'unknown deployId'})
    return state


@web_deploy_router.get('/deploy/{deploy_id}/stream')
async def web_deploy_stream(request: Request, deploy_id: str) -> StreamingResponse:
    """`GET /api/v1/web/deploy/:id/stream` — SSE of the deploy stages (PRD §2.2)."""
    user_id = await _require_user_id(request)
    state = _owned_deploy_or_404(deploy_id, user_id)
    return StreamingResponse(
        _sse_event_stream(state),
        media_type='text/event-stream',
        headers={'Cache-Control': 'no-cache', 'X-Accel-Buffering': 'no'},
    )


@web_deploy_router.get('/deploy/{deploy_id}/result')
async def web_deploy_result(request: Request, deploy_id: str) -> dict:
    """`GET /api/v1/web/deploy/:id/result` — the final/current job JSON (PRD §2.2)."""
    user_id = await _require_user_id(request)
    state = _owned_deploy_or_404(deploy_id, user_id)
    return state.job.to_public()


def _persist_site_record(job: WebDeployJob) -> None:
    """Write the registry record for a READY deploy (PRD §2.3, T-W4)."""
    _site_registry.put(
        WebSiteRecord(
            slug=job.slug,
            user_id=job.user_id,
            repo=job.repo,
            git_provider=job.git_provider,
            ref=job.ref,
            module_dir=job.module_dir or '',
            kind=job.kind,
            created_at=job.created_at,
            expires_at=job.expires_at,
            publish_dir=job.publish_dir,
            url=job.url,
        )
    )


# --------------------------------------------------------------------------
# Slug allocation surface (PRD §2.3, T-W4): availability check + caller's sites.
# --------------------------------------------------------------------------


@web_deploy_router.get('/slug/check')
async def web_slug_check(
    request: Request,
    slug: str = Query(...),
) -> dict:
    """`GET /api/v1/web/slug/check?slug=` → ``{slug, available, reason?, suggestion?}``.

    The "Vercel name" availability gate (PRD §2.3). Normalises the requested slug,
    then reports whether it can be allocated: a reserved name or one already owned
    by ANOTHER user is unavailable. When unavailable, returns a free
    ``suggestion`` (auto-suffixed) the UI can offer. A slug the CALLER already owns
    reads as available (a re-deploy keeps its slug).
    """
    user_id = await _require_user_id(request)
    normalized = slugify(slug)
    if not normalized:
        return {
            'slug': '',
            'available': False,
            'reason': 'invalid_slug',
            'suggestion': None,
        }
    if normalized in reserved_slugs():
        # Offer a softened, free alternative WITHOUT going through the
        # explicit-request path (which rejects reserved names) — derive it as a
        # suggestion from the reserved label so `api` → `api-app`.
        suggestion = await asyncio.to_thread(
            lambda: _site_registry.allocate_slug(None, user_id, repo=normalized)
        )
        return {
            'slug': normalized,
            'available': False,
            'reason': 'reserved',
            'suggestion': suggestion,
        }
    available = await asyncio.to_thread(
        _site_registry.is_available, normalized, for_user=user_id
    )
    if available:
        return {'slug': normalized, 'available': True}
    suggestion = await asyncio.to_thread(
        _site_registry.allocate_slug, normalized, user_id
    )
    return {
        'slug': normalized,
        'available': False,
        'reason': 'taken',
        'suggestion': suggestion,
    }


@web_deploy_router.get('/sites')
async def web_sites(request: Request) -> dict:
    """`GET /api/v1/web/sites` → ``{sites: [...]}`` — ONLY the caller's own sites.

    Owner-scoped (PRD §5): reads only the JWT ``sub``'s registry segment, so user A
    never sees user B's sites.
    """
    user_id = await _require_user_id(request)
    records = await asyncio.to_thread(_site_registry.list_for_user, user_id)
    return {'sites': [r.to_public() for r in records]}


@web_deploy_router.delete('/sites/{slug}')
async def web_site_delete(request: Request, slug: str) -> dict:
    """`DELETE /api/v1/web/sites/:slug` → tear a site down early (PRD §2.4, T-W9).

    Owner-only: resolves the CALLER's OWN record first (``registry.get`` is
    owner-scoped), so a slug owned by another user — or an unknown slug — maps to
    404 and user A can never tear down user B's site (PRD §5). On a hit it deletes
    the published bundle, stops+removes any per-app container, and drops the
    registry record (the SAME :func:`teardown_site` the background reaper uses).
    Once the record is gone, ``/web/tls-ask`` 404s the slug, so Caddy on-demand-TLS
    auto-forgets it (no Caddyfile edit). Idempotent-ish: a second DELETE 404s. A
    re-deploy of the same repo resets the 90-day clock (it re-stamps the record).
    """
    user_id = await _require_user_id(request)
    record = await asyncio.to_thread(_site_registry.get, user_id, slug)
    if record is None:
        raise HTTPException(404, {'reason': 'no_site', 'detail': 'unknown slug'})
    await asyncio.to_thread(teardown_site, record, _site_registry)
    return {'deleted': True, 'slug': record.slug}


# --------------------------------------------------------------------------
# On-demand-TLS gate (PRD §2.2/§3.4, T-W6): the ONE public, unauthenticated
# route. Caddy's `on_demand_tls { ask <url> }` hits this before minting a cert
# for a freshly-seen subdomain; the reaper uses the same signal so an expired
# slug stops resolving. 200 ⇒ Caddy may issue/serve; any non-2xx ⇒ deny.
# --------------------------------------------------------------------------


@web_deploy_router.get('/tls-ask')
async def web_tls_ask(domain: str = Query(...)) -> JSONResponse:
    """`GET /api/v1/web/tls-ask?domain=` → 200 for a live slug, 404 otherwise.

    PUBLIC (no JWT — Caddy calls it server-to-server). Returns ``200`` iff
    ``domain`` is a provisioned, non-expired ``<slug>.<base>`` app host; the apex,
    a reserved label (``oh``/``api``/…), a multi-level subdomain, an unknown slug,
    or an expired slug all return ``404`` so Caddy will NOT mint a cert for it
    (PRD §3.4 — the on-demand fallback when the wildcard DNS-01 cert isn't applied;
    also the reaper's "stop serving expired slugs" signal). Leaks nothing beyond
    "is this slug live" — already public via DNS. Never raises.
    """
    live = await asyncio.to_thread(
        tls_ask_is_live, domain, registry=_site_registry, now=time.time()
    )
    if not live:
        return JSONResponse(status_code=404, content={'authorized': False})
    return JSONResponse(status_code=200, content={'authorized': True})


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _format_sse(event: str, data: dict) -> str:
    """Render one stage event as an SSE `event:`/`data:` frame (mirrors apk_build)."""
    return f'event: {event}\ndata: {json.dumps(data)}\n\n'


async def _sse_event_stream(
    state: _DeployState,
    *,
    heartbeat_sec: float = SSE_HEARTBEAT_SEC,
) -> AsyncIterator[str]:
    """Proxy a deploy's stage events as SSE frames, with idle heartbeats.

    Replays any events already emitted (so a `/stream` opened mid-deploy doesn't
    miss the early stages), then tails live events until the job is terminal.
    """
    queue: asyncio.Queue = asyncio.Queue()
    state.subscribers.append(queue)
    try:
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
            if event.get('status') in (WebDeployStatus.READY, WebDeployStatus.ERROR):
                break
    finally:
        with contextlib.suppress(ValueError):
            state.subscribers.remove(queue)


def _error_response(exc: BuildError) -> JSONResponse:
    body: dict[str, Any] = {'reason': exc.reason, 'detail': exc.detail}
    if exc.classified is not None:
        body['classified'] = exc.classified
    return JSONResponse(status_code=exc.status, content=body)


# --------------------------------------------------------------------------
# Default provider client (real GitHub/GitLab HTTP — mirrors apk_build)
# --------------------------------------------------------------------------

_DETECT_HTTP_TIMEOUT = float(os.getenv('POCKETHANDS_WEB_DETECT_HTTP_TIMEOUT', '15'))
#: Max tree entries to consider (depth/size cap).
_DETECT_TREE_MAX = int(os.getenv('POCKETHANDS_WEB_DETECT_TREE_MAX', '20000'))


def _default_detect_client(token: Optional[str]) -> ProviderClient:  # pragma: no cover - network
    """Real GitHub/GitLab provider client for the web detection probe.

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
        headers = {'Accept': accept, 'User-Agent': 'GoCode-Web-Detect'}
        if token:
            headers['Authorization'] = f'Bearer {token}'
        req = urllib.request.Request(url, headers=headers)  # noqa: S310 - https only
        with urllib.request.urlopen(req, timeout=_DETECT_HTTP_TIMEOUT) as resp:  # noqa: S310
            return json.loads(resp.read().decode('utf-8'))

    def _get_text(url: str) -> Optional[str]:
        headers = {'User-Agent': 'GoCode-Web-Detect'}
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


# --------------------------------------------------------------------------
# Default container-backed build deps (production wiring; bypassed in tests).
# Mirrors apk_build._default_build_deps: git clone (with the user's token), a
# one-shot `web-builder` container build, then a host-side copy of the produced
# bundle into the per-user/slug site dir. PRD §3.2/§3.3, T-W3 (static mode).
# --------------------------------------------------------------------------

#: The pinned web-builder image tag (T-W2). Overridable at deploy.
_BUILDER_IMAGE = os.getenv('POCKETHANDS_WEB_BUILDER_IMAGE', 'web-builder:v1')


def _default_build_deps(token: Optional[str]) -> WebBuildDeps:
    """Real subprocess-backed deps: git clone (with the user's token) + a one-shot
    `web-builder` container build. The publish (host-side copytree) lives in the
    pure flow. Wired only in production — the unit tests inject fakes through
    :func:`configure_web_deploy`.

    The build mirrors the v58/v60 apk fixes: the clone runs as root in the
    openhands-app host container, so the checkout is chown'd to the builder uid
    (10001) before the non-root web-builder container runs the build over the WHOLE
    checkout mounted at /work (so a monorepo subdir build can resolve workspace
    roots above its moduleDir). The clone token lives ONLY in the clone URL — never
    logged, never inside the build container.
    """
    run = make_command_runner()

    def _clone(
        repo: str, provider: str, ref: Optional[str], dest: Path
    ) -> CommandResult:
        host = 'github.com' if provider == 'github' else 'gitlab.com'
        # GitLab OAuth/PAT tokens must use the `oauth2:TOKEN@` form; GitHub accepts
        # a bare `TOKEN@` (matches the apk clone fix, 2026-06-06).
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
        kind: str, checkout: Path, module_dir: str, build_cmd: str
    ) -> CommandResult:
        # Hand the whole checkout to the builder uid first so the non-root build
        # (uid 10001) can write node_modules/dist/etc. into the root-owned clone
        # (the v58 apk permission fix). Chown the ENTIRE checkout because a
        # monorepo build resolves paths above module_dir.
        builder_uid = os.getenv('POCKETHANDS_WEB_BUILDER_UID', '10001')
        run(['chown', '-R', f'{builder_uid}:{builder_uid}', str(checkout)], None)
        rel = module_dir.strip('/') if module_dir else ''
        cwd_in = f'/work/{rel}' if rel else '/work'
        # Deps are fetched from the npm/pub/NuGet registries at build time, so the
        # container needs egress (the v58 apk `--network bridge` fix). Resource
        # caps + non-root keep the build sandboxed.
        net = os.getenv('POCKETHANDS_WEB_BUILD_NETWORK', 'bridge')
        argv = [
            'docker', 'run', '--rm', '--network', net,
            '--memory', os.getenv('POCKETHANDS_WEB_MEM', '4g'),
            '--cpus', os.getenv('POCKETHANDS_WEB_CPUS', '2'),
            '-v', f'{checkout}:/work', '-w', cwd_in,
            _BUILDER_IMAGE, 'bash', '-lc', build_cmd,
        ]
        return run(argv, None)

    return WebBuildDeps(run=run, clone=_clone, build=_build)


__all__ = [
    'web_deploy_router',
    'configure_web_deploy',
    'run_deploy',
    'TokenResolver',
    'WebDeployBody',
]
