"""FastAPI router for agent-config sync.

PocketHands Phase E — T-AP-E3.

Exposes endpoints under `/api/v1/admin/agent-config`:

  - POST /sync                 — run the agent-config import for the
                                 authenticated user. Preferred (patches-v72)
                                 flow: the client sends `conversation_id` and
                                 the server stages the files OUT of that
                                 conversation's sandbox via the conversation
                                 service. Legacy flow (no `conversation_id`):
                                 import from a server-local `repo_path` (must
                                 live under an allowed sandbox root) — kept
                                 only for old clients; on PocketHands deploys
                                 the repo lives inside the sandbox container,
                                 which the app-server filesystem cannot see.
  - GET  /last-sync-status     — return the last persisted ImportResult dict
                                 for the authenticated user (zeroed-out if
                                 never run).
  - DELETE /last-sync-status   — clear the persisted status.

The router pulls `user_id` from the request's `UserAuth` (already validated
by middleware), looks up the user's `settings_store` + `microagents_dir`,
runs the import, and returns the result as JSON.

Wire-format back-compat: old servers (pydantic default `extra='ignore'`)
silently drop the unknown `conversation_id` key, so new client + old server
degrades to the legacy repo_path flow. New server + old client (body without
`conversation_id`) also takes the legacy flow. `repo_path` therefore stays
REQUIRED in the body.

Security note: legacy `repo_path` is restricted to a small allow-list of
sandbox roots (`/workspace`, `/tmp/sandbox`) so the agent cannot point it at
arbitrary host paths like `/etc/` or `/home/claude/`. The conversation flow
is scoped server-side: the conversation service resolves conversations
through the requesting user's context.
"""
from __future__ import annotations

import json
import logging
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel, Field

from openhands.server.agent_config_import.core import (
    ImportResult,
    import_agent_config_from_repo,
)
from openhands.server.agent_config_import.repo_preview import (
    preview_repo_config,
)

# Resolve UserAuth + per-user stores via existing OpenHands DI. The module
# exposes `get_user_auth(request)` which looks up the configured
# implementation via `server_config.user_auth_class` — the abstract
# `UserAuth.get_instance(request)` cannot be called directly.
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.app_server.settings.file_settings_store import FileSettingsStore

logger = logging.getLogger(__name__)

auto_import_router = APIRouter(
    prefix="/api/v1/admin/agent-config",
    tags=["agent-config"],
)


def _last_sync_file(user_id: str) -> Path:
    """Per-user 'last sync status' lives in the user's namespace as a tiny
    JSON file. No DB row required."""
    base = Path(os.environ.get("OPENHANDS_STATE_DIR", "/.openhands"))
    safe = user_id.replace("/", "_").replace("..", "_")
    return base / "users" / safe / "agent_config_sync_status.json"


def _user_microagents_dir(user_id: str) -> Path:
    base = Path(os.environ.get("OPENHANDS_STATE_DIR", "/.openhands"))
    safe = user_id.replace("/", "_").replace("..", "_")
    return base / "users" / safe / "microagents"


class SyncRequest(BaseModel):
    repo_path: str = Field(
        ...,
        description=(
            "Absolute path to the cloned repo inside the sandbox. Still "
            "REQUIRED for wire back-compat with older servers; ignored when "
            "conversation_id is provided."
        ),
    )
    conversation_id: str | None = Field(
        default=None,
        description=(
            "UUID of the conversation whose sandbox contains the cloned repo. "
            "When set, the server stages the config files out of that "
            "sandbox via the conversation service (the repo is NOT readable "
            "from the app-server filesystem). Older servers ignore this "
            "unknown key and fall back to the legacy repo_path flow."
        ),
    )
    dry_run: bool = False


@auto_import_router.post("/sync")
async def sync_agent_config(
    request: Request,
    body: SyncRequest,
) -> dict[str, Any]:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")

    if body.conversation_id:
        # ── Conversation-scoped flow (patches-v72, preferred) ──
        # The repo lives INSIDE the per-conversation sandbox container; the
        # app-server has no mount of it, so we delegate to the conversation
        # service which stages the files out via the sandbox's agent-server.
        try:
            conversation_uuid = UUID(body.conversation_id)
        except (ValueError, TypeError):
            raise HTTPException(
                400,
                f"conversation_id {body.conversation_id!r} is not a valid UUID",
            )

        # Lazy import: openhands.app_server.config pulls in the whole DI
        # graph — keep it out of module import time.
        from openhands.app_server.config import get_app_conversation_service

        async with get_app_conversation_service(
            request.state, request
        ) as conversation_service:
            method = getattr(
                conversation_service,
                "import_agent_config_for_conversation",
                None,
            )
            if method is None:
                raise HTTPException(
                    500,
                    "Conversation service "
                    f"{type(conversation_service).__name__} has no "
                    "import_agent_config_for_conversation method — the "
                    "app-server build is missing the patches-v72 "
                    "app_conversation overlay.",
                )
            result = await method(
                conversation_id=conversation_uuid,
                user_id=user_id,
                dry_run=body.dry_run,
            )
    else:
        # ── Legacy flow (old clients without conversation_id) ──
        # Sanity check: repo_path must be within the user's allowed sandbox
        # tree. PocketHands restricts this to /workspace/ (the upstream
        # sandbox mount) — outside paths are rejected to prevent the agent
        # from reading arbitrary host files via this endpoint.
        repo_path = Path(body.repo_path).resolve()
        allowed_roots = [Path("/workspace"), Path("/tmp/sandbox")]
        if not any(repo_path.is_relative_to(root) for root in allowed_roots):
            raise HTTPException(
                400, f"repo_path must be under one of {allowed_roots}"
            )

        if not repo_path.is_dir():
            # On PocketHands deploys this is the EXPECTED legacy outcome:
            # repos are cloned inside sandbox containers, never on the
            # app-server filesystem. Return an actionable error (in the
            # response body only — persist-on-success below keeps it out of
            # the stored last-sync status).
            result = ImportResult(
                timestamp_iso=datetime.now(timezone.utc).isoformat()
            )
            result.errors.append(
                f"repo_path {repo_path} does not exist on the server — the "
                "repo lives inside the chat sandbox, which this server "
                "cannot read directly. Update the app (it will send "
                "conversation_id) or reopen the chat and retry."
            )
        else:
            # get_instance is an async classmethod — the missing awaits here
            # were the patches-v71 bug ("'coroutine' object has no attribute
            # 'load'").
            settings_store = await FileSettingsStore.get_instance(
                user_id=user_id
            )
            user_microagents_dir = _user_microagents_dir(user_id)

            result = await import_agent_config_from_repo(
                repo_path=repo_path,
                user_id=user_id,
                settings_store=settings_store,
                user_microagents_dir=user_microagents_dir,
                dry_run=body.dry_run,
            )

    # Persist last-sync status only for *successful* syncs (errors empty).
    # A failed attempt (e.g. a non-existent repo_path) returns its errors in
    # the response body so the UI can show a one-shot banner for THAT
    # attempt, but must NOT overwrite the persisted "last sync status" —
    # otherwise the failure is replayed forever by GET /last-sync-status
    # (the stale red "Errors: 1" bug). A clean sync that skipped everything
    # (0 synced, 0 errors) IS a success and still persists, legitimately
    # refreshing the timestamp. dry_run never persists so it cannot mask a
    # real prior run; the response still carries the dry-run result body.
    if not body.dry_run and not result.errors:
        status_file = _last_sync_file(user_id)
        status_file.parent.mkdir(parents=True, exist_ok=True)
        # Atomic replace so a concurrent GET can never read a half-written
        # file (it sees either the previous status or the new one).
        tmp_file = status_file.with_suffix(".json.tmp")
        tmp_file.write_text(json.dumps(result.to_dict(), indent=2))
        os.replace(tmp_file, status_file)
    elif not body.dry_run and result.errors:
        logger.info(
            "agent_config_sync user=%s NOT persisting last-sync-status: "
            "sync returned %d error(s); prior status (if any) preserved; "
            "first_error=%.200s",
            user_id,
            len(result.errors),
            result.errors[0],
        )

    logger.info(
        "agent_config_sync user=%s conversation_id=%s synced_rules=%d "
        "synced_mcp=%d skipped_dup=%d errors=%d",
        user_id,
        body.conversation_id or "none",
        result.synced_rules,
        result.synced_mcp_servers,
        result.skipped_duplicate,
        len(result.errors),
    )
    return result.to_dict()


@auto_import_router.get("/last-sync-status")
async def last_sync_status(request: Request) -> dict[str, Any]:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    status_file = _last_sync_file(user_id)
    never_synced = {
        "synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
        "skipped": {"duplicate": 0, "non_portable": 0},
        "errors": [],
        "portability_warnings": [],
        "timestamp": None,
    }
    if not status_file.exists():
        return never_synced
    try:
        return json.loads(status_file.read_text())
    except (OSError, ValueError) as e:
        # A corrupt/unreadable status file must degrade to "never synced",
        # not a 500 — the next successful sync atomically rewrites it.
        logger.warning(
            "agent_config_sync user=%s unreadable last-sync-status (%s); "
            "returning never-synced shape",
            user_id,
            e,
        )
        return never_synced


@auto_import_router.get("/repo-preview")
async def repo_preview(
    request: Request,
    repo: str = Query(
        ...,
        description="Repo full name, e.g. 'octocat/Hello-World'.",
    ),
    provider: str = Query(
        "github",
        description="Git provider: 'github' or 'gitlab'.",
    ),
) -> dict[str, Any]:
    """Read ONE repo's portable agent-config LIVE from git (no clone).

    Powers the phone app's per-project "Project Configs" view: for each of the
    user's connected repos, show what rules / skills / MCP servers that repo
    declares in git, classified the SAME way `/sync` would import them.

    Read-only + per-user isolated: uses the authenticated user's own provider
    token (so they can only preview repos that token can read) and writes
    NOTHING to their namespace. A repo the token can't read returns a 200 with
    a per-repo ``error`` string (NOT a hard failure) so a multi-repo UI can
    render one bad row without breaking the rest.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")

    repo = (repo or "").strip()
    if not repo:
        raise HTTPException(400, "repo query param is required")
    provider = (provider or "github").strip().lower()

    provider_tokens = await user_auth.get_provider_tokens()
    if not provider_tokens:
        # JWT is fine but no git provider is connected — 403 (NOT 401) so the
        # app doesn't bounce the user to sign-in; it should prompt "reconnect
        # your git provider" instead, exactly like the repo-search endpoint.
        raise HTTPException(
            403, "Git provider token required (such as GitHub)."
        )

    # Resolve the ProviderToken for the requested provider. Keys are
    # ProviderType enums; match by `.value` so a plain string param works.
    token_entry = None
    for ptype, tok in provider_tokens.items():
        pval = getattr(ptype, "value", str(ptype))
        if pval == provider:
            token_entry = tok
            break
    if token_entry is None:
        raise HTTPException(
            403,
            f"No connected {provider} token — link {provider} in Linked "
            "providers, then try again.",
        )

    raw_token = token_entry.token
    # ProviderToken.token is a SecretStr; unwrap without logging it.
    token_value = (
        raw_token.get_secret_value()
        if hasattr(raw_token, "get_secret_value")
        else str(raw_token)
    )
    host = getattr(token_entry, "host", None) or ""

    preview = await preview_repo_config(
        repo=repo,
        provider=provider,
        token=token_value,
        host=host,
    )
    logger.info(
        "agent_config repo_preview user=%s repo=%s provider=%s rules=%d "
        "skills=%d mcp=%d non_portable=%d error=%s",
        user_id,
        repo,
        provider,
        len(preview.rules),
        len(preview.skills),
        len(preview.mcp_servers),
        len(preview.non_portable_mcp),
        bool(preview.error),
    )
    return preview.to_dict()


@auto_import_router.delete("/last-sync-status")
async def clear_last_sync_status(request: Request) -> dict[str, Any]:
    """Delete the authenticated user's persisted last-sync status.

    Lets the UI clear a *stale* historical failure (e.g. the 2026-05-27
    `repo_path /workspace/project does not exist` error that GET
    /last-sync-status replayed forever) without running a fresh sync. A
    server redeploy does NOT clear per-user state files, so this is the
    user-triggerable hygiene path.

    Per-user scoped via `_last_sync_file(user_id)` (which sanitises the id
    and namespaces under `users/<safe>/`), so one user can never clear
    another's status. Idempotent: a missing file (or an already-cleared
    one) still returns 200 with the zeroed never-synced shape — the same
    shape GET returns when no file exists.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    status_file = _last_sync_file(user_id)
    try:
        if status_file.exists():
            status_file.unlink()
    except OSError as e:
        logger.warning("could not clear sync status for %s: %s", user_id, e)
    return {
        "synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
        "skipped": {"duplicate": 0, "non_portable": 0},
        "errors": [],
        "portability_warnings": [],
        "timestamp": None,
    }
