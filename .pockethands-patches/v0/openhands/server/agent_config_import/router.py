"""FastAPI router for agent-config sync.

PocketHands Phase E — T-AP-E3.

Exposes two endpoints under `/api/v1/admin/agent-config`:

  - POST /sync                 — run import_agent_config_from_repo for the
                                 authenticated user against `repo_path`
                                 (must live under an allowed sandbox root).
  - GET  /last-sync-status     — return the last persisted ImportResult dict
                                 for the authenticated user (zeroed-out if
                                 never run).

The router pulls `user_id` from the request's `UserAuth` (already validated
by middleware), looks up the user's `settings_store` + `microagents_dir`,
calls `import_agent_config_from_repo(...)`, and returns the result as JSON.

Security note: `repo_path` is restricted to a small allow-list of sandbox
roots (`/workspace`, `/tmp/sandbox`) so the agent cannot point it at
arbitrary host paths like `/etc/` or `/home/claude/`.
"""
from __future__ import annotations

import json
import logging
import os
from pathlib import Path
from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

from openhands.server.agent_config_import.core import (
    import_agent_config_from_repo,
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
        description="Absolute path to the cloned repo inside the sandbox.",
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

    settings_store = FileSettingsStore.get_instance(user_id=user_id)
    user_microagents_dir = _user_microagents_dir(user_id)

    result = import_agent_config_from_repo(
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
        status_file.write_text(json.dumps(result.to_dict(), indent=2))
    elif not body.dry_run and result.errors:
        logger.info(
            "agent_config_sync user=%s NOT persisting last-sync-status: "
            "sync returned %d error(s); prior status (if any) preserved",
            user_id,
            len(result.errors),
        )

    logger.info(
        "agent_config_sync user=%s synced_rules=%d synced_mcp=%d "
        "skipped_dup=%d errors=%d",
        user_id,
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
    if not status_file.exists():
        return {
            "synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
            "skipped": {"duplicate": 0, "non_portable": 0},
            "errors": [],
            "portability_warnings": [],
            "timestamp": None,
        }
    return json.loads(status_file.read_text())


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
