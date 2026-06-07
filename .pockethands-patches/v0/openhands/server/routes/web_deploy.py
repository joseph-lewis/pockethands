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
import json
import logging
import os
import time
from typing import Any, Callable, Optional

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.apk_build_flow import (
    BuildError,
    validate_provider,
    validate_repo,
)
from openhands.server.routes.web_detect_flow import (
    ProviderClient,
    detect_web_installable,
    web_detect_cache_key,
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


def configure_web_deploy(
    *,
    token_resolver: TokenResolver,
    detect_client_factory: Optional[Callable[[Optional[str]], ProviderClient]] = None,
) -> None:
    """Install the process-wide clone-token resolver + detect-client factory.

    Called once from the app factory. ``token_resolver`` maps the caller's
    identity + provider to that user's OWN git token (user A can never probe
    user B's private repo — PRD §5). ``detect_client_factory(token)`` yields the
    :class:`ProviderClient` (tree/languages/file) the §3.1 probe drives; the
    default hits the GitHub/GitLab REST APIs. Tests inject fakes via the same call.
    """
    global _token_resolver, _detect_client_factory
    _token_resolver = token_resolver
    if detect_client_factory is not None:
        _detect_client_factory = detect_client_factory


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
# Helpers
# --------------------------------------------------------------------------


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


__all__ = [
    'web_deploy_router',
    'configure_web_deploy',
    'TokenResolver',
]
