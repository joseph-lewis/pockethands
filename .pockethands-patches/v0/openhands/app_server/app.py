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

# PocketHands Phase 5 — Ralph in-loop escalation presence signal (PRD §3.4).
# Mounts POST/GET /api/v1/presence/heartbeat on the LIVE app_server (mirrors the
# oracle_router precedent above). The Flutter client beats while foregrounded;
# the §5.3 oracle driver reads it to pick chat-vs-async for the `both` escalation
# mode. JWT-gated; presence is bound to the JWT sub ONLY (no body/query user id),
# so it can't be spoofed across users; unknown presence → async (never drops a Q).
from openhands.server.routes.presence import presence_router
app.include_router(presence_router)

# PocketHands Phase 6 — FCM push device-token endpoints (notifications PRD §Phase 6).
# Mounts POST /api/v1/push/device-tokens + /api/v1/push/device-tokens/test on the
# LIVE app_server (mirrors the transcription_router/oracle_router precedent above) —
# NOT the deprecated server/app.py shim. The router's exported symbol is
# `push_router` (APIRouter(prefix="/api/v1/push")); device tokens are scoped to the
# JWT sub via get_user_auth, never aggregated across users. The process-wide
# PushDispatcher + hook registration land in a separate lifespan (next tracker task).
from openhands.server.push.routes import push_router
app.include_router(push_router)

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
