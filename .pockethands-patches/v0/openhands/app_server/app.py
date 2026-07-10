import contextlib
import logging
import os
import warnings

from fastapi.routing import Mount

logger = logging.getLogger(__name__)

with warnings.catch_warnings():
    warnings.simplefilter('ignore')

from fastapi import (
    FastAPI,
    Request,
)
from fastapi.responses import JSONResponse

from openhands.app_server import v1_router
from openhands.app_server.config import get_app_lifespan_service
from openhands.app_server.integrations.service_types import AuthenticationError
from openhands.app_server.mcp.mcp_router import init_tavily_proxy, mcp_server
from openhands.app_server.middleware import (
    CacheControlMiddleware,
    InMemoryRateLimiter,
    LocalhostCORSMiddleware,
    RateLimitMiddleware,
)
from openhands.app_server.static import SPAStaticFiles
from openhands.app_server.status.status_router import router as health_router
from openhands.app_server.version import get_version

# Initialize the Tavily MCP proxy before creating the app
init_tavily_proxy()

mcp_app = mcp_server.http_app(path='/mcp', stateless_http=True)


def combine_lifespans(*lifespans):
    # Create a combined lifespan to manage multiple session managers
    @contextlib.asynccontextmanager
    async def combined_lifespan(app):
        async with contextlib.AsyncExitStack() as stack:
            for lifespan in lifespans:
                await stack.enter_async_context(lifespan(app))
            yield

    return combined_lifespan


lifespans = [mcp_app.lifespan]
app_lifespan_ = get_app_lifespan_service()
if app_lifespan_:
    lifespans.append(app_lifespan_.lifespan)

# PocketHands MCP_PRIVACY_AND_ISOLATION Phase 4 — per-user background reconciler
# lifespan integration (FIX v24 2026-05-29, T-DV-P7A). The reconciler's
# start_/stop_background_reconciler() helpers register their spawn/cancel logic
# via the DEPRECATED @app.on_event('startup'|'shutdown') hooks. Starlette
# silently NEVER invokes on_event handlers when a custom `lifespan=` is passed to
# FastAPI(...) — as it is below (combine_lifespans). So the flag-gated calls at
# the bottom of this module (start_/stop_background_reconciler) are a dead no-op
# and the 60s loop never spawned. Mount the loop as a REAL lifespan instead,
# gated on the SAME OH_PER_USER_RECONCILER_ENABLED kill-switch. We reuse the
# reconciler module's internal loop + env resolvers verbatim (no logic
# duplication, background_reconciler.py is untouched).
if os.getenv('OH_PER_USER_RECONCILER_ENABLED', '0') == '1':
    import asyncio

    from openhands.server.mcp_catalog.background_reconciler import (
        DEFAULT_RECONCILER_INTERVAL_SECONDS,
        _RECONCILER_TASK_KEY,
        _default_runtime,
        _reconciler_loop,
        _resolve_catalog_dir,
        _resolve_settings_dir,
    )

    @contextlib.asynccontextmanager
    async def _per_user_reconciler_lifespan(app):
        task = asyncio.create_task(
            _reconciler_loop(
                settings_dir=_resolve_settings_dir(),
                catalog_dir=_resolve_catalog_dir(),
                runtime=_default_runtime(),
                queue_path=None,
                interval_seconds=DEFAULT_RECONCILER_INTERVAL_SECONDS,
            ),
            name='oh-per-user-reconciler',
        )
        setattr(app.state, _RECONCILER_TASK_KEY, task)
        logger.info('background reconciler task spawned (name=%s)', task.get_name())
        try:
            yield
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            setattr(app.state, _RECONCILER_TASK_KEY, None)
            logger.info('background reconciler task cancelled')

    lifespans.append(_per_user_reconciler_lifespan)


# PocketHands MEMPALACE_AUTOMINE_LIFECYCLE_WIRING — per-user MemPalace auto-mine
# lifespan (PRD §3.1 / AC-1+AC-2). ROOT CAUSE (PRD §1): the per-user mine trigger
# (per_user_mining.mine_user_now / should_mine_on_idle) was built + unit-tested in
# iter-061 but its lifecycle wiring was deferred and never landed, so it is
# orphaned dead code imported by nothing and NOTHING ever mines (Joseph's store
# sat 120h+ stale). This mounts the missing periodic driver as a REAL lifespan —
# the SAME bug-class fix as the reconciler block above (Starlette silently never
# invokes on_event handlers under a custom lifespan=). It runs a background loop
# that every OH_MEMPALACE_MINE_INTERVAL_SECONDS enumerates provisioned users and,
# for each stale+idle user, calls the existing per-user trigger (one user / one
# container — isolation preserved by construction). DARK BY DEFAULT: gated on the
# NEW OH_MEMPALACE_AUTOMINE_ENABLED kill-switch (default "0"), exactly like the
# reconciler flag, so it is inert until the deploy flips it to "1" — zero
# background task spawned and zero behaviour change while off.
if os.getenv('OH_MEMPALACE_AUTOMINE_ENABLED', '0') == '1':
    import asyncio

    from openhands.server.mcp_catalog.per_user_mining_loop import (
        DEFAULT_MINE_INTERVAL_SECONDS,
        _mining_loop,
    )

    @contextlib.asynccontextmanager
    async def _per_user_mining_lifespan(app):
        task = asyncio.create_task(
            _mining_loop(interval_seconds=DEFAULT_MINE_INTERVAL_SECONDS),
            name='oh-per-user-mempalace-automine',
        )
        logger.info(
            'per-user mempalace auto-mine task spawned (name=%s)', task.get_name()
        )
        try:
            yield
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            logger.info('per-user mempalace auto-mine task cancelled')

    lifespans.append(_per_user_mining_lifespan)


# PocketHands OPENHANDS_AGENT_WEDGE PRD §7.2 — idle agent-server sandbox reaper
# lifespan (SIDE_IDLE_SANDBOX_REAPER). ROOT CAUSE (PRD §2.1): OpenHands pauses
# idle sandboxes but never removes them, so paused/exited oh-agent-server-*
# containers accumulate (40 stale containers → 557 MiB free of 30 GiB) — the
# multi-user scaling blocker. This mounts the missing periodic reaper as a REAL
# lifespan (the SAME bug-class as the reconciler/automine blocks above:
# Starlette silently never invokes @app.on_event handlers under a custom
# lifespan=). The loop every OH_SANDBOX_REAPER_INTERVAL_SECONDS removes
# agent-server containers continuously non-running for > OH_SANDBOX_REAPER_-
# IDLE_SECONDS; a running sandbox is never touched. DARK BY DEFAULT: gated on
# the NEW OH_SANDBOX_REAPER_ENABLED kill-switch (default "0"), exactly like the
# reconciler/automine flags — inert (no task spawned, no container removed) and
# zero behaviour change until the deploy flips it to "1".
if os.getenv('OH_SANDBOX_REAPER_ENABLED', '0') == '1':
    import asyncio

    from openhands.app_server.sandbox.idle_sandbox_reaper import (
        REAPER_TASK_KEY,
        _reaper_loop,
        resolve_idle_seconds,
        resolve_interval_seconds,
    )

    @contextlib.asynccontextmanager
    async def _idle_sandbox_reaper_lifespan(app):
        task = asyncio.create_task(
            _reaper_loop(
                interval_seconds=resolve_interval_seconds(),
                idle_seconds=resolve_idle_seconds(),
            ),
            name='oh-idle-sandbox-reaper',
        )
        setattr(app.state, REAPER_TASK_KEY, task)
        logger.info('idle sandbox reaper task spawned (name=%s)', task.get_name())
        try:
            yield
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            setattr(app.state, REAPER_TASK_KEY, None)
            logger.info('idle sandbox reaper task cancelled')

    lifespans.append(_idle_sandbox_reaper_lifespan)


# PocketHands IDLE_SANDBOX_REAPER PRD §4 — TTL/idle SERVICE-based sandbox reaper
# lifespan (T4: config wiring + lifespan start). This is the dedicated,
# correctly-scoped reaper of the *Idle-Sandbox Reaper (TTL cleanup,
# history-preserving)* PRD: it enumerates sandboxes via the sandbox service's
# ``search_sandboxes`` page-iterator and removes the long-idle, non-executing
# ones via ``delete_sandbox`` (which drops only the per-sandbox workspace volume
# — chat history lives elsewhere and is untouched, §4.4). It is SEPARATE from the
# docker-status ``idle_sandbox_reaper`` above (PRD §8) and coexists with it.
#
# ENABLED BY DEFAULT (PRD §4.5: OPENHANDS_SANDBOX_REAPER_ENABLED default "true");
# the lifespan SELF-GATES on enabled + a positive TTL and is FAIL-SAFE — a
# missing TTL/service or any wiring fault degrades to a logged warning and the
# server boots normally (the reaper just doesn't run). To disable: set
# OPENHANDS_SANDBOX_REAPER_ENABLED=false (§7 rollback → byte-for-byte current
# behavior). Distinct env names (OPENHANDS_SANDBOX_REAPER_*) avoid clashing with
# the side-reaper's OH_SANDBOX_REAPER_* config. Mounted unconditionally — the
# gating + service acquisition all live inside reaper_lifespan, which lazy-imports
# its openhands deps so this import stays cheap and stdlib-clean.
from openhands.app_server.sandbox.sandbox_reaper import (
    reaper_lifespan as _ttl_sandbox_reaper_lifespan,
)
lifespans.append(_ttl_sandbox_reaper_lifespan)


# PocketHands GoCode "Install → Web" Sub-PRD §2.4 (T-W9) — 90-day TTL reaper for
# published web sites. Mirrors the sandbox reaper above (and the apk output sweep)
# as a REAL lifespan (Starlette never invokes on_event handlers under a custom
# lifespan=, the same dead-no-op trap documented for the reconciler/automine
# blocks). Every POCKETHANDS_WEB_REAPER_INTERVAL_SEC it enumerates the per-user
# web-site registry and tears down (files + container + record) any site past its
# expiresAt — after which /web/tls-ask 404s the slug so Caddy on-demand-TLS auto-
# forgets it (no Caddyfile edit per teardown). ENABLED BY DEFAULT
# (POCKETHANDS_WEB_REAPER_ENABLED default "true"); the lifespan SELF-GATES on
# enabled and is FAIL-SAFE — any wiring fault degrades to a logged warning and the
# server boots normally. To disable: POCKETHANDS_WEB_REAPER_ENABLED=false.
from openhands.server.routes.web_reaper import (
    web_reaper_lifespan as _web_ttl_reaper_lifespan,
)
lifespans.append(_web_ttl_reaper_lifespan)


# PocketHands Phase 6 — FCM PushDispatcher + agent-state-change hook lifespan
# (notifications PRD §Phase 6 / §2.2 / §2.4). The device-token ENDPOINTS are
# mounted further down (push_router, ~L195), but the process-wide PushDispatcher,
# the per-user device-token SQLite store, the router's dispatcher/session-factory
# wiring, AND the agent-state-change hook all need a real startup hook to be
# built + registered. The DEPRECATED server/app.py.patch shim did this in an
# `@app.on_event("startup")` handler — but Starlette NEVER invokes on_event
# handlers when a custom `lifespan=` is passed to FastAPI(...) (combine_lifespans
# below), the exact dead-no-op trap documented for the reconciler above. So we
# mount it as a REAL lifespan instead. Gated on POCKETHANDS_FCM_ENABLED (default
# ON); a missing/invalid service-account JSON degrades the dispatcher to a
# logged warn-once no-op (PRD §2.4) and MUST NEVER crash the boot — the whole
# build is wrapped so a wiring failure leaves the server up (endpoints 503 until
# fixed) rather than aborting startup.
if os.getenv('POCKETHANDS_FCM_ENABLED', '1').strip().lower() in (
    '1',
    'true',
    'yes',
    'on',
):
    from openhands.server.push import hooks as _ph_push_hooks
    from openhands.server.push.config import (
        ServiceAccountConfigError as _PhServiceAccountConfigError,
        get_push_config as _ph_get_push_config,
    )
    from openhands.server.push.dispatcher import PushDispatcher as _PhPushDispatcher
    from openhands.server.push.fcm_client import FCMClient as _PhFCMClient
    from openhands.server.push.models import (
        init_db as _ph_init_db,
        make_engine as _ph_make_engine,
        make_session_factory as _ph_make_session_factory,
    )
    from openhands.server.push.routes import (
        configure_push_router as _ph_configure_push_router,
    )

    @contextlib.asynccontextmanager
    async def _push_dispatcher_lifespan(app):
        try:
            try:
                push_config = _ph_get_push_config()
            except _PhServiceAccountConfigError as exc:
                # Env var set but JSON unreadable/invalid: loud warn, then
                # degrade to the unconfigured (no-op) path per PRD §2.4.
                logger.warning(
                    'FCM service-account JSON is set but invalid (%s); FCM '
                    'pushes disabled this process (degrading to no-op).',
                    exc,
                )
                push_config = _ph_get_push_config(service_account_path='')

            engine = _ph_make_engine(str(push_config.db_path))
            _ph_init_db(engine)
            session_factory = _ph_make_session_factory(engine)

            fcm_client = None
            if push_config.fcm_enabled and push_config.service_account is not None:
                fcm_client = _PhFCMClient(
                    service_account=push_config.service_account
                )

            dispatcher = _PhPushDispatcher(
                config=push_config,
                fcm_client=fcm_client,
                session_factory=session_factory,
            )
            # Connect the already-mounted push_router (~L195) to the live store
            # + dispatcher so /api/v1/push/device-tokens{,/test} stop 503-ing.
            _ph_configure_push_router(
                session_factory=session_factory, dispatcher=dispatcher
            )
            _ph_push_hooks.configure_hooks(dispatcher)
            registered_via = _ph_push_hooks.register(app)
            logger.info(
                'push dispatcher built (fcm_enabled=%s, db=%s); '
                'state-change hook registered via %s',
                dispatcher.fcm_enabled,
                push_config.db_path,
                registered_via,
            )
        except Exception:  # noqa: BLE001 — PRD §2.4: boot must NEVER crash on push wiring
            logger.exception(
                'push subsystem failed to initialise; FCM pushes disabled this '
                'process (server boot continues, device-token endpoints will '
                '503 until the wiring is fixed)'
            )
        yield

    lifespans.append(_push_dispatcher_lifespan)


app = FastAPI(
    title='OpenHands',
    description='OpenHands: Code Less, Make More',
    version=get_version(),
    lifespan=combine_lifespans(*lifespans),
    routes=[Mount(path='/mcp', app=mcp_app)],
)


@app.exception_handler(AuthenticationError)
async def authentication_error_handler(request: Request, exc: AuthenticationError):
    return JSONResponse(
        status_code=401,
        content=str(exc),
    )


app.include_router(v1_router.router)
app.include_router(health_router)

# PocketHands Phase E — agent-config auto-import.
# Always registered (not behind OPENHANDS_AUTH_STRATEGY) so the user
# can still see "last sync status" even in default mode. The endpoint
# requires a valid UserAuth instance though, which in default mode
# resolves to the anonymous user.
from openhands.server.agent_config_import.router import auto_import_router
app.include_router(auto_import_router)

# PocketHands §4.4 — user-added MCP validate-on-add (tracker T3).
# Mounts POST /api/users/me/mcp_servers/validate — the server-authoritative
# §4.2 portability gate (mirrors the Dart classifyMcpEntry; rejects
# non-portable entries with 422 + reason before they can reach mcp_config).
from openhands.server.mcp_add.router import mcp_add_router
app.include_router(mcp_add_router)

# PocketHands Phase G — MCP catalog admin endpoints (T-AP-G4).
# Mounts /api/v1/admin/mcp-catalog/{reload,/,/{name}/logs,/{name}/build-status}.
# All endpoints require a valid UserAuth identity; catalog itself is global.
from openhands.server.mcp_catalog.router import catalog_router, reconciler_router
app.include_router(catalog_router)
# T-MP-38 (PRD §7.4) — admin-only GET /api/v1/admin/reconciler/status returning
# the last 10 per-user reconciler tick summaries from an in-memory ring buffer.
# Always mounted (independent of the OH_PER_USER_RECONCILER_ENABLED kill-switch
# below); when the reconciler is dark the buffer is simply empty.
app.include_router(reconciler_router)

# PocketHands Phase G — knowledge-health admin endpoint (T-AP-G7).
# Mounts GET /api/v1/admin/knowledge-health → reachability + freshness for
# Obsidian + MemPalace (both server-canonical now per Phase F).
from openhands.server.knowledge_health.router import knowledge_health_router
app.include_router(knowledge_health_router)

# PocketHands Phase H — host-diagnostics admin endpoints (T-AP-H2).
# Mounts /api/v1/admin/host-diagnostics{,/run} → list + dispatch the
# bounded command set defined in host_diagnostics.dispatch.
from openhands.server.host_diagnostics.router import diagnostics_router
app.include_router(diagnostics_router)

# PocketHands voice-input — server-side Whisper transcription endpoint
# (voice-input PRD §2.1/§2.2). Mounts POST /api/v1/transcription{,/dictionary}.
# Backend is env-selected (POCKETHANDS_TRANSCRIPTION_BACKEND, default groq) so the
# same overlay self-deploys on any host (§9). Per-user dictionary + conversation
# context are scoped to the JWT sub — never aggregated across users (rule 3).
from openhands.server.transcription.router import transcription_router
app.include_router(transcription_router)

# PocketHands Phase 4 — Ralph oracle decision-prediction endpoints (oracle PRD
# §5.1/§5.2). Mounts POST /api/v1/oracle/{predict,record} on the LIVE app_server
# (mirrors the transcription_router precedent above) — NOT the deprecated
# server/app.py shim. JWT-gated; user_id is derived from the JWT sub ONLY, so a
# user's per-user oracle store (/.openhands/users/<sub>/oracle/) is never shared.
from openhands.server.routes.oracle import oracle_router
app.include_router(oracle_router)

# PocketHands Agentic-Capability Gate (capability-probe PRD §3.2 / T2). Mounts
# POST /api/v1/llm-profiles/{profile_name}/capability-probe on the LIVE
# app_server (mirrors the oracle_router precedent above). The pre-flight probe
# asks a profile's model to make ONE tool call so the Flutter LLM-Profiles
# screen can BLOCK assigning a non-tool-calling model to an agentic Worker /
# Oracle-Prime role. JWT-gated via the per-user AuthUserContext; it reads the
# caller's own profile from settings.json and NEVER returns the api_key.
from openhands.server.routes.llm_capability import llm_capability_router
app.include_router(llm_capability_router)

# PocketHands Phase 5 — Ralph in-loop escalation presence signal (PRD §3.4).
# Mounts POST/GET /api/v1/presence/heartbeat on the LIVE app_server (mirrors the
# oracle_router precedent above). The Flutter client beats while foregrounded;
# the §5.3 oracle driver reads it to pick chat-vs-async for the `both` escalation
# mode. JWT-gated; presence is bound to the JWT sub ONLY (no body/query user id),
# so it can't be spoofed across users; unknown presence → async (never drops a Q).
from openhands.server.routes.presence import presence_router
app.include_router(presence_router)

# PocketHands Unified Chat + Autopilot — git operations endpoints (PRD §11.7).
# Mounts the six additive /api/v1/git/* routes (pull / push / diff / merge /
# pull-request / branches/search) on the LIVE app_server (mirrors the
# presence_router/oracle_router precedent above) — NOT the deprecated
# server/app.py shim. Each operates inside the caller's JWT-isolated sandbox for
# the request's conversation_id, resolved through the configure_git_ops seam
# (mirrors routes/ralph.py's configure_supervisor): the resolver + the real
# GitHub/GitLab PR opener are bound at integration time. JWT-gated via
# get_user_auth (same per-user JWT as conversations); every write endpoint
# enforces the protected-branch guard and never force-pushes.
from openhands.server.routes.git_ops import git_ops_router
app.include_router(git_ops_router)

# Wire the configure_git_ops seam (the missing leg — without it every /git/*
# call 503s 'git ops is not configured'). Oracle-approved topology (iter-101
# question, Option 2): the sandbox working copy lives INSIDE the per-user
# docker sandbox container at /workspace (a docker volume, not a host path),
# so git must run via DOCKER EXEC in that container — not as a subprocess of
# this API-server process. Per-user isolation: the container is located by the
# caller's conversation_id AND ownership is verified against the container's
# OH_CREATED_BY_USER_ID_0 env (same marker valid_sandbox trusts), so user A can
# never drive git in user B's sandbox.
from openhands.server.routes.git_ops import configure_git_ops as _configure_git_ops
from openhands.server.routes.git_ops_flow import GitResult as _PhGitResult

_PH_GIT_SANDBOX_PREFIX = 'oh-agent-server-'  # matches DockerSandboxService

def _ph_git_find_container(user_id: str, conversation_id: str):
    """conversation_id → running sandbox container owned by user_id, or None."""
    try:
        from openhands.app_server.sandbox.docker_sandbox_spec_service import (
            get_docker_client,
        )
        client = get_docker_client()
    except Exception:  # noqa: BLE001 — docker unreachable → unresolved (503)
        logger.exception('git_ops: docker client unavailable')
        return None
    cid = conversation_id.replace('-', '')
    for name in (
        f'{_PH_GIT_SANDBOX_PREFIX}{cid}',
        f'{_PH_GIT_SANDBOX_PREFIX}{conversation_id}',
    ):
        try:
            container = client.containers.get(name)
        except Exception:  # noqa: BLE001 — NotFound → try next candidate
            continue
        # Ownership check — env marker set at sandbox creation.
        try:
            env_list = container.attrs['Config']['Env'] or []
        except Exception:  # noqa: BLE001
            env_list = []
        owner = None
        for entry in env_list:
            if entry.startswith('OH_CREATED_BY_USER_ID_0='):
                owner = entry.split('=', 1)[1]
                break
        if owner is not None and owner != user_id:
            logger.warning(
                'git_ops: sandbox %s owner mismatch (caller=%s)', name, user_id
            )
            return None
        if container.status != 'running':
            try:
                if container.status == 'paused':
                    container.unpause()
                else:
                    return None
            except Exception:  # noqa: BLE001
                return None
        return container
    return None

def _ph_git_work_dir_resolver(user_id: str, conversation_id: str):
    """Return the IN-SANDBOX work dir ('/workspace/<repo>') or None (→ 503).

    The path is inside the container, so host-side is_dir checks are disabled
    via work_dir_is_in_sandbox=True; the docker-exec runner surfaces a missing
    repo as GitResult(code=128) which the flow maps to a structured error.
    """
    container = _ph_git_find_container(user_id, conversation_id)
    if container is None:
        return None
    # The working copy is the single project checkout under /workspace.
    try:
        code, out = container.exec_run(
            ['sh', '-c',
             'find /workspace -mindepth 2 -maxdepth 4 -name .git -type d '
             '2>/dev/null | head -1 | xargs -r dirname'],
        )
        candidate = (out or b'').decode(errors='replace').strip()
        if code == 0 and candidate.startswith('/workspace'):
            return candidate
    except Exception:  # noqa: BLE001
        logger.exception('git_ops: work-dir probe failed for %s', conversation_id)
    return '/workspace'

class _PhDockerGitRunner:
    """GitRunner that execs `git <args>` inside the sandbox container.

    NEVER raises — spawn/exec failures map to code=127 (mirrors
    make_git_runner's contract) so the flow degrades to structured errors.
    """

    def __init__(self, container, work_dir: str):
        self._container = container
        self._work_dir = work_dir

    def __call__(self, args):
        try:
            code, output = self._container.exec_run(
                ['git', *args], workdir=self._work_dir, demux=True
            )
            stdout_b, stderr_b = output if isinstance(output, tuple) else (output, b'')
            return _PhGitResult(
                code=code if code is not None else 127,
                stdout=(stdout_b or b'').decode(errors='replace'),
                stderr=(stderr_b or b'').decode(errors='replace'),
            )
        except Exception as exc:  # noqa: BLE001 — degrade, never bubble
            return _PhGitResult(code=127, stdout='', stderr=str(exc))

# The factory only receives work_dir, but the runner needs the container. The
# resolver runs FIRST in every endpoint (same request), so we thread the last
# resolved container through a request-scoped stash keyed by work_dir. Endpoints
# resolve then immediately build the runner in the same coroutine, and each
# resolve overwrites its own conversation's entry, so the map stays tiny.
_ph_git_container_stash: dict = {}

def _ph_git_stashing_resolver(user_id: str, conversation_id: str):
    container = _ph_git_find_container(user_id, conversation_id)
    if container is None:
        return None
    work_dir = _ph_git_work_dir_resolver(user_id, conversation_id)
    if work_dir is None:
        return None
    _ph_git_container_stash[work_dir] = container
    return work_dir

def _ph_git_runner_factory(work_dir: str):
    container = _ph_git_container_stash.get(work_dir)
    if container is None:
        # No container stashed for this work_dir → degrade to structured error.
        return lambda args: _PhGitResult(
            code=127, stdout='', stderr='sandbox container not resolved'
        )
    return _PhDockerGitRunner(container, work_dir)

_configure_git_ops(
    work_dir_resolver=_ph_git_stashing_resolver,
    git_runner_factory=_ph_git_runner_factory,
    work_dir_is_in_sandbox=True,
)

# PocketHands Ralph API — server-side Autopilot loop control (PRD §5.2,
# T-RP-J6). Mounts /api/v1/ralph/* (start/status/progress/stream/stop/answer/
# synthesize/prd/queue/*/review) on the LIVE app_server (mirrors the
# git_ops_router precedent directly above). The router is a thin adapter that
# delegates to a single in-process RalphSupervisor (per its own module
# docstring: "one server process owns it, hence the in-process call rather
# than the Unix socket — the socket is for out-of-process clients").
# Oracle-approved 2026-07-10 (Q-20260710T085105Z, scope_fence_override_granted):
# this router was authored but never include_router'd, so every /api/v1/ralph/*
# call 405'd through the SPA catch-all — same bug class as the
# gitlab_oauth_router fix below. Construct the supervisor with its module
# defaults (mirrors pockethands/systemd/ralph_supervisor_launcher.py's
# construction) and wire it via the configure_supervisor seam (mirrors
# configure_git_ops above).
from openhands.server.routes.ralph import ralph_router, configure_supervisor
app.include_router(ralph_router)

from openhands.server.services.ralph_supervisor import (
    RalphSupervisor as _RalphSupervisor,
)

_ralph_supervisor = _RalphSupervisor()
_ralph_supervisor.refresh()
configure_supervisor(_ralph_supervisor)

# PocketHands GoCode "Install" button — the server-side APK build farm (Build &
# Install APK PRD §2, T-IA2). Mounts POST /api/v1/apk/build (JWT-scoped,
# extra="forbid") → {buildId}; SSE GET /apk/build/:id/stream; GET
# /apk/build/:id/result; authed streamed GET /apk/build/:id/apk (sha256 in
# headers); and the SOLID install gate GET /apk/detect (PRD §3.2, T-IA4 — the
# language-data cheap gate + recursive multi-module file probe, no full clone)
# on the LIVE app_server (mirrors the git_ops_router precedent directly
# above). The build runs the dedicated apk-builder SDK container (T-IA1) off the
# event loop and follows the Ralph-supervisor async pattern — return a buildId
# now, stream progress, finalize — so the request thread never blocks on the
# minutes-long build. Per-user isolation: the build is scoped to the JWT sub;
# the temp checkout + output APK paths derive from it only, never the body; a
# foreign buildId reads as 404. The clone-token resolver + the real
# container-backed build callables are bound at integration time through the
# configure_apk_build seam (mirrors routes/git_ops.py's configure_git_ops).
from openhands.server.routes.apk_build import apk_build_router
app.include_router(apk_build_router)

# Wire the configure_apk_build seam (the missing leg the comment above promised):
# without a token_resolver the router's _resolve_token raises 503 'apk build is
# not configured' on every detect/build. Map (JWT sub, provider) -> that user's
# OWN git token via the per-user provider-token store (per-user isolation, PRD
# §5 — user A can never read user B's token). The build/detect factories are left
# as their real container/HTTP defaults (pass None). Sync contract per the
# TokenResolver type; a stale GitLab token would 401 on clone/detect (refreshed
# in the background when the Linked-Providers screen is opened) — acceptable for
# v1, follow-up noted in the APK PRD.
from openhands.server.routes.apk_build import configure_apk_build as _configure_apk_build
from openhands.server.auth import provider_token_store as _apk_provider_token_store


def _apk_token_resolver(user_id: str, provider: str) -> str | None:
    try:
        stored = _apk_provider_token_store.read(user_id)
    except Exception:  # InvalidUserId / ProviderTokenStoreCorrupted / anything → unauth
        return None
    block = stored.get(provider)
    if not isinstance(block, dict):
        return None
    token = block.get('token')
    return token if isinstance(token, str) and token else None


_configure_apk_build(token_resolver=_apk_token_resolver)

# PocketHands GOCODE_WEB_DEPLOY — the "Install → Web" pipeline (Web App
# Build→Host→Install Sub-PRD, T-W1). Mounts the web sibling of apk_build_router:
# GET /api/v1/web/detect (JWT-scoped) → {installable, kind, candidates[],
# slugSuggestion, ...} via the lightweight provider-tree probe. The build/publish/
# host legs land in later T-W tasks. Reuse the SAME per-user provider-token store
# as the APK path (PRD §2.1 — "do not add a second token store"): _apk_token_resolver
# already maps (JWT sub, provider) → that user's OWN git token (per-user isolation,
# PRD §5). The detect-client factory is left as its real HTTP default (pass None).
from openhands.server.routes.web_deploy import web_deploy_router
app.include_router(web_deploy_router)
from openhands.server.routes.web_deploy import configure_web_deploy as _configure_web_deploy
_configure_web_deploy(token_resolver=_apk_token_resolver)

# PocketHands GIT_PUSH_AUTODEPLOY — the inbound auto-deploy webhook (Git-Push
# Auto-Deploy PRD §3.3, T-G4): POST /api/v1/web/git-hook/{provider}. PUBLIC (no
# JWT — GitHub/GitLab call it server-to-server), HMAC/secret-verified per
# provider, push-only, resolves the owning GitConnection by (provider, repo_id,
# branch), dedupes the delivery id, cross-checks site ownership, and enqueues the
# SAME shared run_deploy (T-G3) the manual /web/deploy route uses — returning 202
# without blocking on the build. Mounted right after web_deploy_router since it
# reuses that module's run_deploy + site/deploy registries.
from openhands.server.routes.web_git_hook import web_git_hook_router
app.include_router(web_git_hook_router)

# PocketHands GIT_PUSH_AUTODEPLOY — the GitHub App connect path (Git-Push
# Auto-Deploy PRD §3.2/§4, T-G5): JWT-scoped routes under
# /api/v1/web/git/github/* for the install-URL flow, the signed-state setup
# callback that binds an installation->user, the owner-scoped installation list,
# and the grantable-repo listing (which mints a short-lived, never-persisted
# installation token). The GitHub REST client + App-JWT signer are injected seams
# (configure_github_app) the app factory binds to the real API; tests mock them.
from openhands.server.routes.github_app import github_app_router
app.include_router(github_app_router)

# PocketHands GIT_PUSH_AUTODEPLOY — the GitLab connect path (Git-Push Auto-Deploy
# PRD §3.2 GitLab / §4, T-G6): JWT-scoped routes under /api/v1/web/git/gitlab/* for
# listing the user's Maintainer+ projects (via their OWN GitLab OAuth token), the
# connect call that registers a push PROJECT WEBHOOK on GitLab (pointed at the T-G4
# inbound endpoint, carrying a per-connection X-Gitlab-Token verified inbound) and
# stores an owner-scoped GitConnection (secret hashed only, T-G2), the owner-scoped
# connection list, and the disconnect that tears the GitLab hook down AND drops the
# record so no further deploys fire. The GitLab REST client + the user-token resolver
# are injected seams (configure_gitlab_connect) the app factory binds to the real API
# + provider-token store; tests mock them. Mounted after github_app_router since it
# reuses the same GitConnection store + web_deploy site registry.
from openhands.server.routes.gitlab_connect import gitlab_connect_router
app.include_router(gitlab_connect_router)

# PocketHands GOCODE_APK_RUNTIME_CRASH_SELFHEAL — OPTIONAL server crash persist
# (Post-Install Runtime-Crash Self-Heal PRD §3.6, T-RC5). Mounts the stretch
# endpoints on the LIVE app_server (mirrors the apk_build_router precedent directly
# above): POST /api/v1/apk/crash (JWT-scoped, extra="forbid") -> {crashId}, and
# GET /api/v1/apk/crash/:id (owner-only; a foreign/unknown id reads as 404). The
# feature is client-only for v1 — these let a seeded chat reference a stable crashId
# instead of inlining the whole log tail. Per-user isolation: the report is stored
# UNDER the JWT sub only (never the body), and load_crash reads only the caller's
# own user segment, so a crashId minted by user A is unreadable to user B. All
# testable logic (id minting, path layout, persist/load, log-tail cap, the
# symbolication seam) lives in apk_crash_flow.py (FastAPI-free, unit-tested).
from openhands.server.routes.apk_crash import apk_crash_router
app.include_router(apk_crash_router)

# PocketHands Phase 6 — FCM push device-token endpoints (notifications PRD §Phase 6).
# Mounts POST /api/v1/push/device-tokens + /api/v1/push/device-tokens/test on the
# LIVE app_server (mirrors the transcription_router/oracle_router precedent above) —
# NOT the deprecated server/app.py shim. The router's exported symbol is
# `push_router` (APIRouter(prefix="/api/v1/push")); device tokens are scoped to the
# JWT sub via get_user_auth, never aggregated across users. The process-wide
# PushDispatcher + router/session-factory wiring + state-change hook registration
# are built in the `_push_dispatcher_lifespan` above (gated on POCKETHANDS_FCM_ENABLED).
from openhands.server.push.routes import push_router
app.include_router(push_router)

# PocketHands GOCODE_NOTIFY — gocode-notify pairing + push-send endpoints
# (gocode-notify PRD §3.2 / §0.3 gap #1). Mounts the four endpoint groups under
# /api/v1/notify on the LIVE app_server (mirrors the push_router precedent
# directly above) — NOT the deprecated server/app.py shim. This CLOSES gap #1
# (§0.3): the device-pairing → scoped-API-key flow was only ever reachable via
# the deprecated shim, so the headless-machine hooks (which carry no JWT) had no
# real endpoint to hit. The router's exported symbol is `notify_router`
# (APIRouter(prefix="/api/v1/notify")).
#
# No additional lifespan wiring is needed: notify_routes imports the SAME
# `get_session_factory` / `get_dispatcher` dependency objects from
# openhands.server.push.routes that the `_push_dispatcher_lifespan` above already
# binds via `_ph_configure_push_router(...)`. So both routers resolve to the one
# process-wide PushDispatcher + per-user device-token SQLite store — a single
# source of truth, never aggregated across users (PRD §0.4): /pair/start +
# /notify/keys take their identity from the JWT sub only, /notify/send from the
# gck_ key→user binding only, and /pair/claim is no-JWT + IP-rate-limited. When
# FCM is disabled/unconfigured the shared dispatcher degrades to a no-op, so
# /notify/send still returns ok with sent=0 rather than crashing (same path as
# the device-token endpoints).
from openhands.server.push.notify_routes import notify_router
app.include_router(notify_router)

# PocketHands GOCODE_NOTIFY Pull-Before-Push + AI-Solve — the conversation
# git-conflict surface (PRD §6/§7). Mounts GET /api/v1/git/conflict +
# POST /api/v1/git/conflict/acknowledge on the LIVE app_server (mirrors the
# notify_router precedent directly above). Shares the SAME process-wide session
# factory (`get_session_factory` from openhands.server.push.routes) the push +
# notify routers already bind, so no extra lifespan wiring is needed. Per-user
# isolation: identity comes from the auth-resolved user_id only (gck_ key OR
# JWT) via the shared `_require_notify_user` dependency; bodies are
# `extra="forbid"`. The §5 AI-Solve endpoint is a later task, not mounted here.
from openhands.server.push.conflict_routes import conflict_router
app.include_router(conflict_router)

# PocketHands IDE Chat Sync — the read-only external-transcript surface for the
# optional @trygocode/sync companion (docs/FUTURE_PRD_IDE_CHAT_LINK.md). Mounts
# under /api/v1/ide-chats: POST /upload (gck-key authed, current-session only),
# GET/DELETE /{id} + GET "" (JWT authed, app), and GET/PUT /settings (dual-authed
# opt-in gate). Shares the SAME process-wide session factory the push + notify
# routers bind, so no extra lifespan wiring is needed. Per-user isolated, bodies
# are `extra="forbid"`, and the upload path fails CLOSED on the per-user gate.
from openhands.server.push.ide_chats_routes import ide_chats_router
app.include_router(ide_chats_router)

# PocketHands GOCODE Project Settings — per-project + global settings endpoints
# (GoCode Project Settings PRD §4.2). Mounts the six endpoint groups under
# /api/v1/project-settings on the LIVE app_server (mirrors the notify_router
# precedent directly above). The §3 blob (llm/git_publish/push) is stored in the
# per-user project_settings tables; the `notify` sub-object is DELEGATED to the
# Notify store/validator (single source of truth — no fork). Same shared
# process-wide session factory (`get_session_factory` from
# openhands.server.push.routes) as the push + notify routers, so no extra
# lifespan wiring is needed. Per-user isolation: identity comes from the
# auth-resolved user_id only (gck_ key OR JWT), bodies are `extra="forbid"`.
from openhands.server.push.project_settings_routes import project_settings_router
app.include_router(project_settings_router)

# PocketHands Part 2 Phase API — per-user MCP opt-in endpoints (T-AP2-API1..6).
# `opt_ins_router` mounts the /api/users/me/mcp_opt_ins/{...} toggle / DBMCP /
# restore surface (PRD §6.3–§6.5); `admin_state_router` mounts the read-only
# GET /api/admin/mcp_state.json admin view (T-AP2-API6, PRD §6.6 + §8 point 6).
from openhands.server.mcp_opt_ins.router import admin_state_router, opt_ins_router
app.include_router(opt_ins_router)
app.include_router(admin_state_router)

# PocketHands §5.3 — GitHub OAuth login + callback routes (FIX v18 2026-05-26).
# Mounts /auth/github/login and /auth/github/callback at app root.
# Activated when OPENHANDS_AUTH_STRATEGY=github_oauth (server_config.py
# also flips user_auth_class to GitHubOAuthUserAuth). /login 302s to
# github.com/login/oauth/authorize; /callback exchanges code → token,
# mints a 30-day JWT, and 302s back to <redirect>?token=<jwt>.
#
# IMPORTANT: this include was MISSING from patches/v0/, patches-part2/v0/,
# and every shipped image v14–v17, despite the patches/v0/openhands/server/
# auth/github_oauth_user_auth.py file being present (with both route handlers
# defined on `auth_router`). The runbook §2.3c explicitly called for this
# include but it was never added. Without it, every request to
# /auth/github/login fell through to FastAPI's SPA catch-all and returned
# HTTP 200 with the React app's "404 Not Found" page, breaking sign-in
# entirely for OPENHANDS_AUTH_STRATEGY=github_oauth deploys.
from openhands.server.auth.github_oauth_user_auth import auth_router as github_auth_router
app.include_router(github_auth_router)

# PocketHands AUTH_LOGIN_WITH_EITHER (PRD #7 / deploy §8 T-DV-P6A) — GitLab OAuth
# login+link, cross-provider account linking, and GitHub account-link routes.
# Same wiring-omission bug class as the GitHub FIX v18 above (L113-129): the
# router modules ship in openhands/server/auth/ and import cleanly, but were
# never include_router'd, so every /auth/gitlab/* path fell through to the SPA
# catch-all and returned HTTP 200 instead of the intended 302/4xx. This mounts:
#   gitlab_oauth_router    → /auth/gitlab/{login,login/callback,link/start,link/callback}
#   linked_providers_router→ /api/v1/auth/providers{,/github,/gitlab,/merge}
#   github_link_router     → /auth/github/{link/start,link/callback}
from openhands.server.auth.gitlab_oauth import gitlab_oauth_router
from openhands.server.auth.linked_providers import linked_providers_router
from openhands.server.auth.github_link import github_link_router
app.include_router(gitlab_oauth_router)
app.include_router(linked_providers_router)
app.include_router(github_link_router)

# PocketHands AVAILABLE_PROVIDERS (re-opened issue #6, 2026-05-30) — advertise
# the configured OAuth providers to the Flutter onboarding screen so it renders
# BOTH the "Sign in with GitHub" AND "Sign in with GitLab" buttons on a fresh
# install. The Flutter client (web_client_config_service.dart) reads an
# `available_providers` array from GET /api/v1/web-client/config and falls back
# to GitHub-only when it's absent. Upstream's config endpoint NEVER emits that
# field (it returns gitlab_enabled / providers_configured:[]), so without this
# middleware the GitLab button never appeared — even though the gitlab_oauth_router
# mounted above makes /auth/gitlab/login fully functional (302, not 503).
#
# This is an http middleware (NOT a router) because the config endpoint lives
# in upstream code we don't shadow; the middleware intercepts ONLY that exact
# path on the way out, injects available_providers derived from the same
# gitlab_oauth_config.is_configured() env readers the router above uses, and is
# a pure pass-through (never raises) for every other request. See
# openhands/server/auth/available_providers.py for the full contract.
from openhands.server.auth.available_providers import (
    available_providers_middleware as _ph_available_providers_middleware,
)
app.middleware('http')(_ph_available_providers_middleware)

# PocketHands Community MCP catalog — user submission + admin review surface
# (community-catalog PRD §0–§13). `user_router` mounts
# /api/users/me/mcp-community/submissions{,/{id}} (submit / list / detail /
# withdraw, strictly per-user-scoped). `admin_router` mounts
# /api/v1/admin/mcp-community/submissions{,/{id}/{approve,reject}} (gated by
# OH_ADMIN_USER_SAFE_IDS). Submitter tier gate uses OH_MCP_COMMUNITY_SUBMITTERS
# (empty=closed beta, "*"=open beta, otherwise=comma-separated allowlist).
from openhands.server.mcp_community import admin_router as community_admin_router
from openhands.server.mcp_community import user_router as community_user_router


def attach_pockethands_routers(app: FastAPI) -> None:
    """Mount the PocketHands community MCP catalog routers on `app`.

    Kept as a single named entry point so the patches-side wiring is easy to
    grep for and so tests can attach the routers onto a fresh FastAPI() without
    importing the full app module (see community-catalog PRD §3)."""
    app.include_router(community_user_router)
    app.include_router(community_admin_router)


attach_pockethands_routers(app)

# PocketHands SENTINEL_MULTI_TENANT Phase 1 — Sentinel-sync admin routes + hooks
# (P1.8, PRD §5.6/§5.7/§9.1). DARK BY DEFAULT: gated behind the server-side
# feature flag kPocketHandsSentinelSyncEnabled (default off). When off, nothing
# mounts and app.state.sentinel_sync_hooks is None so the settings-update path is
# a no-op (PRD §9.2 rollback). When the operator flips the flag on, the
# /api/v1/admin/sentinel-sync/{run-for/{user_id},status} admin routes mount; the
# live SentinelSyncService/users-repo are bound via the dependency-override seam
# at integration time (P1.9 / I1) just like routes/ralph.py's get_supervisor.
from openhands.server.sentinel_sync.wiring import attach_sentinel_sync
attach_sentinel_sync(app)

# PocketHands MCP_PRIVACY_AND_ISOLATION Phase 4 — per-user background reconciler
# (T-MP-27, PRD §7.1 / AC-PU-1). Registers a 60s loop that provisions/cleans up
# per-user category-C MCP containers as users opt in/out. DARK BY DEFAULT:
# gated behind the OH_PER_USER_RECONCILER_ENABLED kill-switch (default "0"),
# which Joseph flips to "1" during deploy once the per-MCP cat-C action wiring
# (T-MP-29..) has landed. start_/stop_ are registered together so the shutdown
# hook cancels the loop cleanly. The reconciler module (and its asyncio/docker
# deps) is only imported when the flag is on.
if os.getenv('OH_PER_USER_RECONCILER_ENABLED', '0') == '1':
    from openhands.server.mcp_catalog.background_reconciler import (
        start_background_reconciler,
        stop_background_reconciler,
    )

    start_background_reconciler(app)
    stop_background_reconciler(app)

# Middleware and static file setup (merged from listen.py)
if os.getenv('SERVE_FRONTEND', 'true').lower() == 'true':
    if os.path.isdir('./frontend/build'):
        app.mount(
            '/', SPAStaticFiles(directory='./frontend/build', html=True), name='dist'
        )

app.add_middleware(LocalhostCORSMiddleware)
app.add_middleware(CacheControlMiddleware)
app.add_middleware(
    RateLimitMiddleware,
    rate_limiter=InMemoryRateLimiter(requests=10, seconds=1),
)

# PocketHands GOCODE_WEB_DEPLOY — Host-header routing for published web sites
# (Web App Build→Host→Install Sub-PRD §3.5, T-W5). Added LAST so it is the
# OUTERMOST middleware: a request whose Host is `<slug>.jeltechsolutions.com` is
# served that owner's published static bundle (SPA fallback, MIME, immutable
# cache, gzip) BEFORE the app's auth/CORS/rate-limit layers run — a static page
# loading dozens of hashed assets must not trip the 10-req/s limiter, and a
# public site must not require a JWT. Everything else (the apex, the reserved
# `oh`/`www`/`api` labels, any non-matching host) falls through UNCHANGED to the
# normal OpenHands app, so `oh.jeltechsolutions.com` keeps working. The slug→user
# map (the same WebRegistry the deploy path writes) is authoritative — a slug can
# never serve another user's bundle; unknown/expired → a friendly 404, never 500.
from openhands.server.routes.web_host import WebHostMiddleware
app.add_middleware(WebHostMiddleware)

# ---------------------------------------------------------------------------
# PATCH FOOTER — gocode-notify router mount (gap #1 close)
# ---------------------------------------------------------------------------
# This file is an OVERLAY PATCH under .pockethands-patches/v0/. It is applied
# WSL-side per the runbook rebuild flow (AGENTS.md: never edit backend Python on
# the Mac; the Mac repo holds Flutter + patch overlays only).
#
# Change in this revision: added the `notify_router` include above (just after
# the existing `push_router` mount) to close gocode-notify PRD §0.3 gap #1 — the
# /api/v1/notify pairing + send endpoints were previously reachable only through
# the DEPRECATED openhands/server/app.py shim, which Starlette/this app_server
# does not run. Mounting here puts them on the real ASGI app the server boots.
#
# Idempotency / rollback: the include is a single additive line backed by an
# existing module (openhands/server/push/notify_routes.py). To roll back, remove
# the `from openhands.server.push.notify_routes import notify_router` /
# `app.include_router(notify_router)` pair above; nothing else references it. No
# new lifespan, env flag, or migration is introduced by this mount — the router
# rides the existing POCKETHANDS_FCM_ENABLED `_push_dispatcher_lifespan` wiring.
