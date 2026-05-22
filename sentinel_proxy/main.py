"""Per-user Sentinel prefix proxy — fronts the ONE shared ``oh-mcp-sentinel``
container.

PRD references: ``.ralph/prd.md`` §4.3 lines 152-156.

STATELESS by design (per the Q-20260522T002732Z oracle authorization):
Sentinel already has first-class multi-project support, so Part 2 only needs
to enforce "one project namespace per user." This proxy does NOT spawn a
per-user subprocess, has NO reaper, and keeps NO ``.sessions.json`` — it is a
pure request/response rewriter in front of the shared container.

Endpoints:

    GET  /health              liveness — no auth, no user header
    POST /mcp                 raw JSON-RPC body forwarded upstream; project
                              arguments inside ``params.arguments`` are
                              prefix-rewritten before forwarding; the response
                              is demangled.
    POST /<tool_name>         mcpo-compatible per-tool route; the body is the
                              tool's arguments object; project fields are
                              rewritten, the body is forwarded to the upstream
                              container's matching per-tool route, and the
                              response is demangled. See ``SENTINEL_TOOL_NAMES``
                              for the route set.

Rewrite contract (PRD §4.3 line 154):

    inbound   projectIdOrName / name / projectId  ->  "${user_safe_id}/" + value
    outbound  the same fields, anywhere in the response (including JSON encoded
              inside mcpo ``content[].text`` strings), get the prefix stripped
    idempotent  a value that already starts with "${user_safe_id}/" is left
                untouched — re-proxying is safe (PRD §4.3: ensure_project is
                idempotent).

CRITICAL scoping rule: on the JSON-RPC ``/mcp`` route the rewrite touches ONLY
``params.arguments`` — NEVER ``params.name``. For a ``tools/call`` envelope
``params.name`` is the *tool* name (e.g. ``sentinel_list_runs``); prefixing it
would corrupt the call. The per-tool routes receive the arguments object
directly, so there the whole body is rewritten.

Deployment guard (security boundary): like ``mempalace_bridge``, this proxy
trusts ``X-User-Id`` as identity WITHOUT authenticating the header itself. It
MUST listen on 127.0.0.1 only, inside the OpenHands MCP network, behind the
OpenHands MCP client which strips any caller-supplied X-User-Id and injects the
safe session-derived value. Exposing this port == identity spoofing. The
README covers the deployment recipe.
"""
from __future__ import annotations

import json
import logging
import os
import re
from typing import Any, Callable, Protocol

import httpx
from fastapi import Depends, FastAPI, Header, HTTPException, Request, status

logger = logging.getLogger("sentinel_proxy")


# user_safe_id rules — mirror windows_bridge/main.py and mempalace_bridge/main.py
# (T-AP-E5 lesson). Reject `.`, `..`, empty string, anything with `/` or `\`;
# cap at 32 chars; leading char must be alphanumeric so the value cannot
# collide with a CLI option or smuggle a path separator into a project name.
_USER_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}$")

# Upstream shared Sentinel container. Override via env var at deploy time —
# point it at the real `oh-mcp-sentinel` address on the Docker network.
_UPSTREAM_URL = os.environ.get("SENTINEL_PROXY_UPSTREAM_URL", "http://127.0.0.1:8766")
_UPSTREAM_TIMEOUT_SEC = float(os.environ.get("SENTINEL_PROXY_UPSTREAM_TIMEOUT_SEC", "60"))


# The argument keys that identify a Sentinel project. PRD §4.3 line 154 names
# `projectIdOrName` and `name`; the Q-20260522T002732Z oracle authorization
# adds `projectId`. This tuple is the single maintenance point — if Sentinel
# adds another project-identifying argument key, extend it here.
PROJECT_KEY_NAMES: tuple[str, ...] = ("projectIdOrName", "name", "projectId")


# Canonical Sentinel tool surface for the mcpo-compatible per-tool routes.
# Mirrors the Sentinel MCP tool set. Order kept stable so the generated
# OpenAPI doc is diff-friendly. The README documents the procedure for
# refreshing this against the live container's `/openapi.json`.
SENTINEL_TOOL_NAMES: tuple[str, ...] = (
    "sentinel_answer_questions",
    "sentinel_decide",
    "sentinel_ensure_project",
    "sentinel_get_last_report",
    "sentinel_get_project_settings",
    "sentinel_get_provider_status",
    "sentinel_get_questions",
    "sentinel_get_recent_decisions",
    "sentinel_get_run",
    "sentinel_list_knowledge",
    "sentinel_list_runs",
    "sentinel_propose_patch",
    "sentinel_re_review",
    "sentinel_record_feedback",
    "sentinel_review",
    "sentinel_set_dynamic_trigger_mode",
    "sentinel_set_project_mode",
    "sentinel_set_project_parallelism",
    "sentinel_wait_for_run",
)


def _is_safe_user_id(value: object) -> bool:
    """Reject anything that could traverse, collide with a CLI option, or
    smuggle a non-string. Matches windows_bridge / mempalace_bridge exactly."""
    if not isinstance(value, str):
        return False
    if value in ("", ".", ".."):
        return False
    if "/" in value or "\\" in value:
        return False
    return bool(_USER_SAFE_ID_RE.fullmatch(value))


# ---------------------------------------------------------------------------
# Prefix rewrite / demangle — pure functions, directly unit-testable.
# ---------------------------------------------------------------------------

def _add_prefix(value: Any, prefix: str) -> Any:
    """Inbound rewrite for one project field. Idempotent — a value already
    carrying ``prefix`` is returned unchanged (PRD §4.3 idempotency)."""
    if not isinstance(value, str):
        return value
    if value.startswith(prefix):
        return value
    return prefix + value


def _strip_prefix(value: Any, prefix: str) -> Any:
    """Outbound demangle for one project field. A value without ``prefix`` is
    returned unchanged so cross-user / unprefixed names are never mangled."""
    if not isinstance(value, str):
        return value
    if value.startswith(prefix):
        return value[len(prefix):]
    return value


def _apply_to_project_fields(obj: Any, fn: Callable[[Any], Any]) -> Any:
    """Recursively copy ``obj``; apply ``fn`` to string values stored under any
    of ``PROJECT_KEY_NAMES``. Does NOT mutate the input — returns a new
    structure. Non-container / non-project values pass through untouched."""
    if isinstance(obj, dict):
        out: dict[Any, Any] = {}
        for key, val in obj.items():
            if key in PROJECT_KEY_NAMES and isinstance(val, str):
                out[key] = fn(val)
            else:
                out[key] = _apply_to_project_fields(val, fn)
        return out
    if isinstance(obj, list):
        return [_apply_to_project_fields(item, fn) for item in obj]
    return obj


def _demangle(obj: Any, prefix: str) -> Any:
    """Outbound demangle: strip ``prefix`` from project fields anywhere in
    ``obj``, INCLUDING project fields in JSON encoded inside an mcpo
    ``content[].text`` string (the wrapper shape Sentinel's mcpo container
    returns for a ``tools/call``). Returns a new structure."""
    if isinstance(obj, dict):
        out: dict[Any, Any] = {}
        for key, val in obj.items():
            if key in PROJECT_KEY_NAMES and isinstance(val, str):
                out[key] = _strip_prefix(val, prefix)
            elif key == "text" and isinstance(val, str):
                out[key] = _demangle_text(val, prefix)
            else:
                out[key] = _demangle(val, prefix)
        return out
    if isinstance(obj, list):
        return [_demangle(item, prefix) for item in obj]
    return obj


def _demangle_text(text: str, prefix: str) -> str:
    """mcpo wraps a tool's JSON result as ``result.content[].text`` — a JSON
    *string*. Parse it, demangle the parsed structure, re-serialise. If the
    text is not JSON (a plain message), it is returned unchanged."""
    stripped = text.lstrip()
    if not stripped or stripped[0] not in "{[":
        return text
    try:
        parsed = json.loads(text)
    except (json.JSONDecodeError, ValueError):
        return text
    return json.dumps(_demangle(parsed, prefix))


def rewrite_mcp_request(payload: Any, prefix: str) -> Any:
    """Inbound rewrite for a JSON-RPC ``/mcp`` body. Rewrites project fields
    ONLY inside ``params.arguments`` — ``params.name`` (the *tool* name on a
    ``tools/call`` envelope) is deliberately left alone. Returns a new dict;
    a payload with no ``params.arguments`` object is returned unchanged."""
    if not isinstance(payload, dict):
        return payload
    params = payload.get("params")
    if not isinstance(params, dict):
        return payload
    arguments = params.get("arguments")
    if not isinstance(arguments, dict):
        return payload
    new_args = _apply_to_project_fields(
        arguments, lambda v: _add_prefix(v, prefix),
    )
    return {**payload, "params": {**params, "arguments": new_args}}


def rewrite_tool_arguments(arguments: dict[str, Any], prefix: str) -> dict[str, Any]:
    """Inbound rewrite for a per-tool route body. The body IS the tool's
    arguments object, so the whole thing is rewritten (here ``name`` is a
    project name, e.g. for ``sentinel_ensure_project``)."""
    return _apply_to_project_fields(arguments, lambda v: _add_prefix(v, prefix))


# ---------------------------------------------------------------------------
# Forwarder — the only I/O seam. Tests inject a deterministic fake.
# ---------------------------------------------------------------------------

class Forwarder(Protocol):
    async def forward(self, path: str, body: dict[str, Any]) -> Any: ...


class HttpxForwarder:
    """Production forwarder — POSTs the (already-rewritten) body to the
    matching path on the upstream ``oh-mcp-sentinel`` container and returns
    the parsed JSON response. Upstream failures map to 502 / 504 so the
    OpenHands MCP client sees a clear error rather than a hang."""

    def __init__(
        self,
        base_url: str,
        *,
        timeout_sec: float = _UPSTREAM_TIMEOUT_SEC,
    ) -> None:
        self._base_url = base_url.rstrip("/")
        self._timeout_sec = timeout_sec

    async def forward(self, path: str, body: dict[str, Any]) -> Any:
        url = f"{self._base_url}/{path.lstrip('/')}"
        try:
            async with httpx.AsyncClient(timeout=self._timeout_sec) as client:
                resp = await client.post(url, json=body)
        except httpx.TimeoutException as exc:
            logger.error("upstream_timeout url=%s error=%s", url, exc)
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail=f"upstream oh-mcp-sentinel timeout: {exc}",
            )
        except httpx.HTTPError as exc:
            logger.error("upstream_unreachable url=%s error=%s", url, exc)
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"upstream oh-mcp-sentinel unreachable: {exc}",
            )
        if resp.status_code >= 500:
            logger.error(
                "upstream_error url=%s status=%s", url, resp.status_code,
            )
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"upstream oh-mcp-sentinel returned {resp.status_code}",
            )
        try:
            return resp.json()
        except ValueError as exc:
            logger.error("upstream_non_json url=%s error=%s", url, exc)
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="upstream oh-mcp-sentinel returned non-JSON",
            )


# ---------------------------------------------------------------------------
# FastAPI app
# ---------------------------------------------------------------------------

def require_user_safe_id(
    x_user_id: str | None = Header(default=None, alias="X-User-Id"),
) -> str:
    """Pull + validate the ``X-User-Id`` header.

    Missing header (``None``) → 401 explicit refusal (tracker exit criterion
    (d)). A header that is present but fails the safety check — including the
    empty string — → 400 (tracker exit criterion (e), which lists ``empty``
    among the adversarial values that must yield 400)."""
    if x_user_id is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="X-User-Id header required",
        )
    if not _is_safe_user_id(x_user_id):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="X-User-Id failed safety validation",
        )
    return x_user_id


def get_forwarder(request: Request) -> Forwarder:
    """FastAPI dependency — returns the app's ``Forwarder``. Tests pass a fake
    via ``create_app(forwarder=...)``."""
    return request.app.state.forwarder


def create_app(forwarder: Forwarder | None = None) -> FastAPI:
    """Build the FastAPI app. ``forwarder`` lets tests inject a deterministic
    fake; production passes ``None`` and uses the env-var-driven HTTP
    forwarder pointed at the shared ``oh-mcp-sentinel`` container."""
    if forwarder is None:
        forwarder = HttpxForwarder(_UPSTREAM_URL)

    app = FastAPI(
        title="sentinel-proxy",
        version="0.1.0",
        description="Per-user Sentinel prefix proxy (PRD §4.3).",
    )
    app.state.forwarder = forwarder

    @app.get("/health")
    def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.post("/mcp")
    async def mcp_call(
        payload: dict[str, Any],
        user_safe_id: str = Depends(require_user_safe_id),
        fwd: Forwarder = Depends(get_forwarder),
    ) -> Any:
        prefix = f"{user_safe_id}/"
        rewritten = rewrite_mcp_request(payload, prefix)
        response = await fwd.forward("/mcp", rewritten)
        return _demangle(response, prefix)

    # mcpo-compatible per-tool routes (PRD §4.3). Each route forwards through
    # the SAME prefix-rewrite / demangle path as /mcp — only the inbound shape
    # differs: clients POST the tool's arguments object directly. A shared
    # make_handler factory keeps all routes on one ~12-line body (DRY).
    def make_handler(tool_name: str):
        async def handler(
            payload: dict[str, Any] | None = None,
            user_safe_id: str = Depends(require_user_safe_id),
            fwd: Forwarder = Depends(get_forwarder),
        ) -> Any:
            # The body MUST be a JSON object (the tool's arguments mapping) or
            # absent. A scalar / array body is a client bug — fail fast with
            # 422 rather than silently forward an empty arguments object.
            if payload is None:
                arguments: dict[str, Any] = {}
            elif isinstance(payload, dict):
                arguments = payload
            else:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=(
                        "Request body must be a JSON object "
                        "(the tool's arguments mapping) or absent."
                    ),
                )
            prefix = f"{user_safe_id}/"
            rewritten = rewrite_tool_arguments(arguments, prefix)
            response = await fwd.forward(f"/{tool_name}", rewritten)
            return _demangle(response, prefix)

        handler.__name__ = f"tool_{tool_name}"
        return handler

    for tool_name in SENTINEL_TOOL_NAMES:
        app.add_api_route(
            f"/{tool_name}",
            make_handler(tool_name),
            methods=["POST"],
            name=f"tool_{tool_name}",
            summary=tool_name.replace("_", " ").title(),
        )

    return app


# Module-level app for ``uvicorn sentinel_proxy.main:app``.
app = create_app()


__all__ = [
    "create_app",
    "app",
    "Forwarder",
    "HttpxForwarder",
    "require_user_safe_id",
    "get_forwarder",
    "rewrite_mcp_request",
    "rewrite_tool_arguments",
    "PROJECT_KEY_NAMES",
    "SENTINEL_TOOL_NAMES",
]
