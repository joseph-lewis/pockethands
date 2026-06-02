"""FastAPI router for the per-project settings endpoints (GoCode Project Settings PRD §4.2).

The HTTP surface over the §3 project-settings blob (``llm`` / ``git_publish`` /
``push`` + the delegated ``notify`` sub-object). Six endpoints under
``/api/v1/project-settings``:

* ``GET  /api/v1/project-settings?repo_key=…``        — effective (merged) blob +
  the dotted paths overridden at the repo scope (overridden-vs-inherited flags).
* ``GET  /api/v1/project-settings/global``            — the global defaults blob.
* ``PUT  /api/v1/project-settings/global``            — deep-merge into global.
* ``GET  /api/v1/project-settings/projects``          — list repos with an override.
* ``PUT  /api/v1/project-settings/projects/{repo_key}`` — upsert a per-repo override.
* ``DELETE /api/v1/project-settings/projects/{repo_key}`` — revert that repo to global.

**Notify is DELEGATED, never forked (PRD §4.1 / §4.2 / NG3 / R1).** The §3 blob
carries a ``notify`` sub-object, but its single source of truth is the existing
Notify store + ``notify_settings_schema`` validator. So:

* Validation: :func:`project_settings_schema.validate_settings` already routes the
  ``notify`` sub-object to the Notify validator.
* Storage: the routes here SPLIT an incoming blob — ``llm``/``git_publish``/``push``
  go to :mod:`project_settings_store`; the ``notify`` piece is written through the
  Notify store helpers reused from :mod:`notify_routes` (``_write_global_settings``
  / ``_upsert_project_override`` / ``_delete_project_override``). The
  ``project_settings`` tables never duplicate a Notify blob.
* Reads compose: the effective blob's ``notify`` key is filled from the Notify
  store (a pure, side-effect-free read), the rest from the project-settings store.

**Per-user isolation (PRD §A7).** Identity is the auth-resolved ``user_id`` only —
reused from :func:`notify_routes._require_notify_identity` (dual ``gck_`` key OR
JWT). Every request body is ``extra="forbid"`` so a smuggled ``user_id`` is a 422;
the §3 validator rejects unknown keys / bad enums (also 422). A client never
addresses another user's rows.

Wiring: like ``notify_routes``, this shares the process-wide session factory via
``get_session_factory`` imported from ``openhands.server.push.routes``; the app
factory ``include_router``s it. Tests inject a mock session factory via
``app.dependency_overrides[get_session_factory]`` and monkeypatch
``notify_routes.get_user_auth`` for the JWT path.
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException, Path, Query, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy.orm import Session, sessionmaker

from .models import (
    NotifyProjectSettings,
    NotifySettings,
    ProjectSettings,
    ProjectSettingsOverride,
)
from .notify_routes import (
    _NotifyIdentity,
    _delete_project_override as _notify_delete_override,
    _require_notify_identity,
    _upsert_project_override as _notify_upsert_override,
    _write_global_settings as _notify_write_global,
)
from .notify_settings_schema import (
    SETTINGS_VERSION as _NOTIFY_VERSION,
    default_settings as _notify_default_settings,
    deep_merge as _notify_deep_merge,
    merge_settings as _notify_merge_settings,
)
from .project_settings_schema import (
    ProjectSettingsError,
    validate_settings,
)
from .project_settings_store import (
    delete_override,
    effective_project_settings,
    read_global_blob,
    read_override,
    upsert_override,
    write_global,
)
from .routes import get_session_factory

logger = logging.getLogger(__name__)

project_settings_router = APIRouter(
    prefix="/api/v1/project-settings", tags=["project-settings"]
)

__all__ = ["project_settings_router"]


# --------------------------------------------------------------------------
# Request / response schemas (extra="forbid" everywhere — PRD §A7)
# --------------------------------------------------------------------------


class GlobalSettingsPutRequest(BaseModel):
    """Body for ``PUT /project-settings/global`` — a partial §3 settings diff.

    ``settings`` is the (possibly partial) §3 blob; it is validated +
    deep-merged over the stored global blob. The ``notify`` sub-object (if
    present) is routed to the Notify store. ``extra="forbid"`` blocks a smuggled
    ``user_id`` at the top level (422); the §3 validator rejects unknown inner
    keys / bad enums (also 422).
    """

    model_config = ConfigDict(extra="forbid")

    settings: dict[str, Any] = Field(default_factory=dict)
    updated_by: Optional[str] = Field(default=None, max_length=32)


class ProjectOverridePutRequest(BaseModel):
    """Body for ``PUT /project-settings/projects/{repo_key}`` — a per-repo diff.

    ``overrides`` is the per-repo override diff (validated + deep-merged over any
    existing override). ``repo_label`` is the friendly ``owner/repo`` shown in
    the app's per-project list. Same ``extra="forbid"`` isolation contract.
    """

    model_config = ConfigDict(extra="forbid")

    overrides: dict[str, Any] = Field(default_factory=dict)
    repo_label: Optional[str] = Field(default=None, max_length=255)
    updated_by: Optional[str] = Field(default=None, max_length=32)


class GlobalSettingsResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    settings: dict[str, Any]
    updated_at: Optional[datetime] = None
    updated_by: str = ""


class EffectiveSettingsResponse(BaseModel):
    """Effective (merged) settings for a repo + which leaves are overridden.

    ``overridden`` is the sorted list of dotted leaf paths that come from the
    per-repo override (PRD §4.2 — "which fields are overridden vs inherited").
    A field NOT in ``overridden`` is inherited from the global defaults.
    """

    model_config = ConfigDict(extra="forbid")

    settings: dict[str, Any]
    overridden: list[str]
    repo_key: Optional[str] = None
    updated_at: Optional[datetime] = None
    updated_by: str = ""


class ProjectOverrideInfo(BaseModel):
    model_config = ConfigDict(extra="forbid")

    repo_key: str
    repo_label: str
    overrides: dict[str, Any]
    updated_at: Optional[datetime] = None
    updated_by: str = ""


# --------------------------------------------------------------------------
# Small local helpers (blob parse / tz-normalise / dotted leaf paths)
# --------------------------------------------------------------------------


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _as_aware(dt: Optional[datetime]) -> Optional[datetime]:
    """Normalize a (possibly SQLite-naive) datetime to tz-aware UTC."""
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def _loads_blob(raw: Optional[str]) -> dict[str, Any]:
    """Parse a stored JSON blob into a dict; tolerate empty/corrupt rows as {}."""
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _leaf_paths(blob: dict[str, Any], prefix: str = "") -> list[str]:
    """Dotted paths of every non-empty-dict leaf in ``blob``.

    ``{"git_publish": {"mode": "create_pr"}}`` → ``["git_publish.mode"]``. An
    empty dict is itself a leaf (it overrides nothing meaningful but is recorded
    so the caller can still see the key was touched).
    """
    paths: list[str] = []
    for key, value in blob.items():
        path = f"{prefix}{key}"
        if isinstance(value, dict) and value:
            paths.extend(_leaf_paths(value, f"{path}."))
        else:
            paths.append(path)
    return paths


# --------------------------------------------------------------------------
# Notify delegation — pure, side-effect-free read of the Notify store's
# effective blob (global ← override). Writes reuse the notify_routes helpers
# (single source of truth — PRD §4.2 / NG3); only the read is re-expressed here
# so a project-settings GET never mutates a Notify row.
# --------------------------------------------------------------------------


def _notify_effective(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: Optional[str],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Return ``(effective_notify_blob, raw_repo_override)`` for the Notify store.

    A pure READ (never creates rows). The effective blob is the canonical Notify
    defaults ← stored global ← per-repo override, computed with the Notify
    schema's own merge so the logic is never forked. ``raw_repo_override`` is the
    stored per-repo diff (``{}`` when none), used for the overridden-paths flags.
    """
    override: Optional[dict[str, Any]] = None
    override_raw: dict[str, Any] = {}
    with session_factory() as session:
        g = session.get(NotifySettings, user_id)
        stored_global = _loads_blob(g.settings_json) if g else {}
        if repo_key:
            row = session.get(NotifyProjectSettings, (user_id, repo_key))
            if row is not None:
                override_raw = _loads_blob(row.overrides_json)
                override = override_raw
    effective_global = _notify_deep_merge(_notify_default_settings(), stored_global)
    merged = _notify_merge_settings(effective_global, override)
    merged["version"] = _NOTIFY_VERSION
    return merged, override_raw


def _split_notify(validated: dict[str, Any]) -> tuple[dict[str, Any], Optional[dict[str, Any]]]:
    """Split a validated §3 diff into ``(non_notify_diff, notify_diff_or_None)``.

    The ``notify`` sub-object is delegated to the Notify store; everything else
    (``version``/``llm``/``git_publish``/``push``) stays in the project-settings
    store. ``None`` (not ``{}``) means the caller did not touch ``notify`` at all.
    """
    rest = {k: v for k, v in validated.items() if k != "notify"}
    return rest, validated.get("notify")


def _global_row_meta(
    session_factory: sessionmaker[Session], user_id: str
) -> tuple[Optional[datetime], str]:
    """Return ``(updated_at, updated_by)`` for the user's global row (or defaults)."""
    with session_factory() as session:
        row = session.get(ProjectSettings, user_id)
        if row is None:
            return None, ""
        return _as_aware(row.updated_at), row.updated_by


def _compose_effective(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: Optional[str],
) -> dict[str, Any]:
    """The full canonical effective blob with ``notify`` filled from its store."""
    merged = effective_project_settings(session_factory, user_id, repo_key)
    notify_eff, _ = _notify_effective(session_factory, user_id, repo_key)
    merged["notify"] = notify_eff
    return merged


# --------------------------------------------------------------------------
# Per-endpoint sync workers (run once via asyncio.to_thread so the event loop
# never blocks on SQLite disk I/O — same pattern as notify_routes).
# --------------------------------------------------------------------------


def _do_get_effective(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: Optional[str],
) -> tuple[dict[str, Any], list[str], Optional[datetime], str]:
    merged = _compose_effective(session_factory, user_id, repo_key)
    ps_override = read_override(session_factory, user_id, repo_key) if repo_key else None
    _, notify_override = _notify_effective(session_factory, user_id, repo_key)
    overridden = _leaf_paths(ps_override or {})
    overridden.extend(_leaf_paths(notify_override or {}, "notify."))
    updated_at, updated_by = _global_row_meta(session_factory, user_id)
    return merged, sorted(set(overridden)), updated_at, updated_by


def _do_get_global(
    session_factory: sessionmaker[Session], user_id: str
) -> tuple[dict[str, Any], Optional[datetime], str]:
    merged = _compose_effective(session_factory, user_id, None)
    updated_at, updated_by = _global_row_meta(session_factory, user_id)
    return merged, updated_at, updated_by


def _do_put_global(
    session_factory: sessionmaker[Session],
    user_id: str,
    validated: dict[str, Any],
    updated_by: str,
) -> tuple[dict[str, Any], Optional[datetime], str]:
    rest, notify_diff = _split_notify(validated)
    write_global(session_factory, user_id, rest, updated_by)
    if notify_diff is not None:
        _notify_write_global(session_factory, user_id, notify_diff, updated_by)
    merged = _compose_effective(session_factory, user_id, None)
    at, by = _global_row_meta(session_factory, user_id)
    return merged, at, by


def _do_list_overrides(
    session_factory: sessionmaker[Session], user_id: str
) -> list[tuple[str, str, dict[str, Any], Optional[datetime], str]]:
    """Repos with a project-settings override; the Notify override (if any) for
    each is folded under the ``notify`` key so the returned blob is complete."""
    from sqlalchemy import select

    out: list[tuple[str, str, dict[str, Any], Optional[datetime], str]] = []
    with session_factory() as session:
        rows = session.scalars(
            select(ProjectSettingsOverride).where(
                ProjectSettingsOverride.user_id == user_id
            )
        ).all()
        for r in rows:
            overrides = _loads_blob(r.overrides_json)
            n = session.get(NotifyProjectSettings, (user_id, r.repo_key))
            if n is not None:
                notify_over = _loads_blob(n.overrides_json)
                if notify_over:
                    overrides = dict(overrides)
                    overrides["notify"] = notify_over
            out.append(
                (
                    r.repo_key,
                    r.repo_label,
                    overrides,
                    _as_aware(r.updated_at),
                    r.updated_by,
                )
            )
    return out


def _do_put_override(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: str,
    repo_label: Optional[str],
    validated: dict[str, Any],
    updated_by: str,
) -> tuple[str, str, dict[str, Any], Optional[datetime], str]:
    rest, notify_diff = _split_notify(validated)
    upsert_override(session_factory, user_id, repo_key, rest, repo_label, updated_by)
    if notify_diff is not None:
        _notify_upsert_override(
            session_factory, user_id, repo_key, repo_label, notify_diff, updated_by
        )
    # Re-read the composed override blob + row meta for the response.
    overrides = read_override(session_factory, user_id, repo_key) or {}
    with session_factory() as session:
        row = session.get(ProjectSettingsOverride, (user_id, repo_key))
        label = row.repo_label if row else (repo_label or repo_key)
        at = _as_aware(row.updated_at) if row else None
        by = row.updated_by if row else updated_by
        n = session.get(NotifyProjectSettings, (user_id, repo_key))
        if n is not None:
            notify_over = _loads_blob(n.overrides_json)
            if notify_over:
                overrides = dict(overrides)
                overrides["notify"] = notify_over
            if at is None:
                at = _as_aware(n.updated_at)
                label = label or n.repo_label
    return repo_key, label, overrides, at, by


def _do_delete_override(
    session_factory: sessionmaker[Session], user_id: str, repo_key: str
) -> bool:
    """Revert the repo to global: drop BOTH the project-settings override and the
    delegated Notify override. True if EITHER existed (404 only when neither did)."""
    ps_hit = delete_override(session_factory, user_id, repo_key)
    notify_hit = _notify_delete_override(session_factory, user_id, repo_key)
    return ps_hit or notify_hit


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@project_settings_router.get("", response_model=EffectiveSettingsResponse)
async def get_effective_settings(
    repo_key: Optional[str] = Query(default=None, max_length=64),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> EffectiveSettingsResponse:
    """Return the caller's effective (merged) settings + overridden flags (§4.2).

    ``effective = global ← per-repo override`` for ``repo_key`` (or just the
    global effective when ``repo_key`` is absent). ``overridden`` lists the dotted
    leaf paths supplied by the repo override (including ``notify.*``); every other
    field is inherited. A pure read — it never creates rows.
    """
    merged, overridden, updated_at, updated_by = await asyncio.to_thread(
        _do_get_effective, session_factory, identity.user_id, repo_key
    )
    return EffectiveSettingsResponse(
        settings=merged,
        overridden=overridden,
        repo_key=repo_key,
        updated_at=updated_at,
        updated_by=updated_by,
    )


@project_settings_router.get("/global", response_model=GlobalSettingsResponse)
async def get_global_settings(
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> GlobalSettingsResponse:
    """Return the caller's GLOBAL defaults blob (canonical §3) (§4.2)."""
    merged, updated_at, updated_by = await asyncio.to_thread(
        _do_get_global, session_factory, identity.user_id
    )
    return GlobalSettingsResponse(
        settings=merged, updated_at=updated_at, updated_by=updated_by
    )


@project_settings_router.put("/global", response_model=GlobalSettingsResponse)
async def put_global_settings(
    body: GlobalSettingsPutRequest,
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> GlobalSettingsResponse:
    """Patch the caller's GLOBAL settings blob (partial deep-merge) (§4.2).

    The diff is validated against §3 (unknown key / bad enum → 422) then
    deep-merged over the stored blob; a ``notify`` sub-object is delegated to the
    Notify store. Returns the canonical merged result.
    """
    try:
        validated = validate_settings(body.settings)
    except ProjectSettingsError as exc:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, str(exc))
    updated_by = body.updated_by or identity.source
    merged, at, by = await asyncio.to_thread(
        _do_put_global, session_factory, identity.user_id, validated, updated_by
    )
    return GlobalSettingsResponse(settings=merged, updated_at=at, updated_by=by)


@project_settings_router.get(
    "/projects", response_model=list[ProjectOverrideInfo]
)
async def list_project_overrides(
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> list[ProjectOverrideInfo]:
    """List the caller's repos that hold a project-settings override (§4.2)."""
    rows = await asyncio.to_thread(
        _do_list_overrides, session_factory, identity.user_id
    )
    return [
        ProjectOverrideInfo(
            repo_key=r_key,
            repo_label=r_label,
            overrides=r_overrides,
            updated_at=r_updated_at,
            updated_by=r_updated_by,
        )
        for (r_key, r_label, r_overrides, r_updated_at, r_updated_by) in rows
    ]


@project_settings_router.put(
    "/projects/{repo_key}", response_model=ProjectOverrideInfo
)
async def put_project_override(
    body: ProjectOverridePutRequest,
    repo_key: str = Path(..., max_length=64),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> ProjectOverrideInfo:
    """Upsert a per-repo override for ``repo_key`` (§4.2).

    The diff is validated against §3 (422 on violation) then deep-merged over any
    existing override for this ``(user_id, repo_key)``; a ``notify`` sub-object is
    delegated to the Notify store.
    """
    try:
        validated = validate_settings(body.overrides)
    except ProjectSettingsError as exc:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, str(exc))
    updated_by = body.updated_by or identity.source
    r_key, r_label, r_overrides, r_at, r_by = await asyncio.to_thread(
        _do_put_override,
        session_factory,
        identity.user_id,
        repo_key,
        body.repo_label,
        validated,
        updated_by,
    )
    return ProjectOverrideInfo(
        repo_key=r_key,
        repo_label=r_label,
        overrides=r_overrides,
        updated_at=r_at,
        updated_by=r_by,
    )


@project_settings_router.delete("/projects/{repo_key}")
async def delete_project_override(
    repo_key: str = Path(..., max_length=64),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> dict:
    """Revert the caller's repo to global (drop PS + delegated Notify override) (§4.2).

    Scoped to ``(user_id, repo_key)`` — another user's override is invisible, so a
    cross-user delete gets the same 404 as a non-existent override (no leak).
    """
    deleted = await asyncio.to_thread(
        _do_delete_override, session_factory, identity.user_id, repo_key
    )
    if not deleted:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "override not found")
    return {"ok": True}
