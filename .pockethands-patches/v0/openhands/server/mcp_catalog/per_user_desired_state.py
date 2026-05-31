"""Per-user desired-state builder (T-AP2-RC1, PRD §8.1).

Extends the Part 1 reconciler with a READ-ONLY pass that walks every user's
settings file, looks up each opted-in MCP in the catalog, and produces the
flat list of desired-state entries the PRD pseudocode describes:

    for user in users:
        for mcp_name in user.agent_settings.mcp_opt_ins:
            cat = catalog[mcp_name]
            if cat.isolation.category == "D":
                desired_state.append(SharedContainer(mcp_name))
            elif cat.isolation.category == "A":
                desired_state.append(SharedContainer(mcp_name))
                desired_state.append(PerUserResource(mcp_name, user, cat))
            elif cat.isolation.category == "B":
                for proj in user.agent_settings.mcp_resources[mcp_name].projects:
                    desired_state.append(PerUserPerProjectContainer(mcp_name, user, proj))
            elif cat.isolation.category == "C":
                desired_state.append(PerUserContainer(mcp_name, user, cat))

Scope is strict per RC1: NO docker actions, NO disk mutations, NO writes.
Build + log + return. RC3a/b/c/d will wire the actions on top of this.

The catalog parsing here is intentionally tiny — it only reads the fields
needed to classify an entry (category + per-user-resource type for the log
detail). The full pydantic schema lives in `pockethands/mcp-catalog/
catalog_schema.py` outside this overlay; we don't want a runtime dependency
on that path because the overlay is the only thing layered into the
production image.
"""
from __future__ import annotations

import json
import logging
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from openhands.app_server.agent_settings_part2 import (
    normalize_agent_settings,
    opt_ins_as_strings,
)
from openhands.app_server.memory_setting import (
    MEMORY_MCP_NAMES,
    get_memory_enabled_from_settings,
)

logger = logging.getLogger(__name__)


# ─── Desired-state entry types (mirror PRD §8.1 pseudocode names) ────────────


@dataclass(frozen=True)
class SharedContainerEntry:
    """One per MCP name, shared across users. Categories A and D both have one."""

    mcp_name: str


@dataclass(frozen=True)
class PerUserResourceEntry:
    """Category A — per-user filesystem resource (vault dir / palace dir /
    sentinel project prefix). The shared container is recorded separately."""

    mcp_name: str
    user_safe_id: str
    resource_type: str | None  # e.g. "vault_dir", "sqlite_file", "sentinel_project_prefix"


@dataclass(frozen=True)
class PerUserContainerEntry:
    """Category C — per-user container (Playwright, Marionette)."""

    mcp_name: str
    user_safe_id: str
    resource_type: str | None  # e.g. "container_per_user", "emulator_avd"


@dataclass(frozen=True)
class PerUserPerProjectContainerEntry:
    """Category B — per-user-per-project container (DBMCP)."""

    mcp_name: str
    user_safe_id: str
    project_name: str


DesiredStateEntry = (
    SharedContainerEntry
    | PerUserResourceEntry
    | PerUserContainerEntry
    | PerUserPerProjectContainerEntry
)


@dataclass
class DesiredStateReport:
    """Structured outcome of one build pass."""

    entries: list[DesiredStateEntry] = field(default_factory=list)
    users_scanned: int = 0
    catalog_entries: int = 0
    skipped_unknown_mcps: dict[str, list[str]] = field(default_factory=dict)
    skipped_missing_resources: dict[str, list[str]] = field(default_factory=dict)

    def shared_containers(self) -> list[str]:
        seen: list[str] = []
        for e in self.entries:
            if isinstance(e, SharedContainerEntry) and e.mcp_name not in seen:
                seen.append(e.mcp_name)
        return seen


# ─── Catalog loading (minimal — only fields RC1 needs) ───────────────────────


def _load_catalog_dir(catalog_dir: Path) -> dict[str, dict[str, Any]]:
    """Read every `*.yml` / `*.yaml` in `catalog_dir`. Returns name → minimal info.

    Per-entry shape returned:
        {"category": "A"|"B"|"C"|"D", "per_user_resource_type": str | None}

    Files that fail to parse, lack `name`/`isolation.category`, or set a
    category outside A..D are dropped with a warning. The reconciler runs
    on a 60s timer — we never raise; an operator-controlled YAML mistake
    must not bring down the whole pass.
    """
    out: dict[str, dict[str, Any]] = {}
    if not catalog_dir.exists():
        logger.warning(
            "per_user_desired_state: catalog_dir %s does not exist; "
            "treating as empty",
            catalog_dir,
        )
        return out

    for path in sorted(list(catalog_dir.glob('*.yml')) + list(catalog_dir.glob('*.yaml'))):
        try:
            with path.open() as f:
                raw = yaml.safe_load(f)
        except (yaml.YAMLError, OSError, UnicodeDecodeError, ValueError) as exc:
            # UnicodeDecodeError (a ValueError subclass) fires when a non-UTF8
            # byte sequence is read — e.g. a macOS AppleDouble `._*.yml` sidecar
            # accidentally synced into the catalog mirror. Skip the file with a
            # warning, exactly like the YAML/OS error path; one bad file must
            # never abort the whole 60s reconciler tick.
            logger.warning(
                "per_user_desired_state: skipping catalog file %s — %s: %s",
                path.name, type(exc).__name__, exc,
            )
            continue
        if not isinstance(raw, dict):
            continue

        name = raw.get('name')
        isolation = raw.get('isolation')
        if not isinstance(name, str) or not isinstance(isolation, dict):
            logger.warning(
                "per_user_desired_state: skipping catalog file %s — missing "
                "name or isolation block",
                path.name,
            )
            continue

        category = isolation.get('category')
        if category not in ('A', 'B', 'C', 'D'):
            logger.warning(
                "per_user_desired_state: skipping catalog file %s — invalid "
                "isolation.category %r",
                path.name, category,
            )
            continue

        per_user_resource = isolation.get('per_user_resource')
        resource_type: str | None = None
        if isinstance(per_user_resource, dict):
            rt = per_user_resource.get('type')
            if isinstance(rt, str):
                resource_type = rt

        out[name] = {
            'category': category,
            'per_user_resource_type': resource_type,
        }
    return out


# ─── User settings loading ───────────────────────────────────────────────────


def _detect_user_safe_id(settings: dict[str, Any], fallback: str) -> str:
    """Mirror `migrate_part2._detect_user_safe_id` semantics but lenient.

    Returns the first of `user_id`/`user_safe_id`/`github_id` that's a
    non-empty string, else falls back to the filename stem. RC1 is
    read-only — we don't enforce the safe-id allowlist here (that's
    Part 1's sanitizer + the migration's job); we just emit the value
    seen in the file. The reconciler's later create() paths reject
    unsafe ids before they touch disk.
    """
    for key in ('user_id', 'user_safe_id', 'github_id'):
        v = settings.get(key)
        if isinstance(v, str) and v:
            return v
    return fallback


def _load_settings_dir(settings_dir: Path) -> list[tuple[str, dict[str, Any]]]:
    """Read user settings under `settings_dir`. Returns [(user_safe_id, settings)].

    Discovers BOTH layouts (DEFECT A, PRD §3.1):
      * flat (legacy / test fixtures): ``settings_dir/<user>.json``
      * nested per-user (production):  ``settings_dir/<user>/settings.json``

    Each file is loaded at most once even if both passes would reach it. The
    fallback id is the filename stem for flat files and the containing
    directory name for nested files; either way `_detect_user_safe_id` prefers
    the settings CONTENT over the fallback (the nested prod dirs are named with
    the colon-form raw identity, which is NOT a valid safe-id — see PRD §1.5).
    Existing JSON-error / non-dict skipping and the `normalize_agent_settings`
    call are preserved unchanged.
    """
    out: list[tuple[str, dict[str, Any]]] = []
    if not settings_dir.exists():
        logger.warning(
            "per_user_desired_state: settings_dir %s does not exist; "
            "treating as empty",
            settings_dir,
        )
        return out

    # Build the candidate (path, fallback_id) list — flat first, then nested —
    # de-duped by resolved path so a file is never loaded twice.
    candidates: list[tuple[Path, str]] = []
    seen_paths: set[Path] = set()

    def _add(path: Path, fallback: str) -> None:
        # resolve() is best-effort de-dup only — a filesystem/symlink-loop
        # error here must NOT abort the whole scan (the per-file try/except
        # below still guards the actual read). Fall back to the raw path.
        try:
            resolved = path.resolve()
        except OSError:
            resolved = path
        if resolved in seen_paths:
            return
        seen_paths.add(resolved)
        candidates.append((path, fallback))

    # Flat layout: settings_dir/*.json
    for path in sorted(settings_dir.glob('*.json')):
        _add(path, path.stem)

    # Nested per-user layout: settings_dir/<user>/settings.json
    for child in sorted(settings_dir.glob('*')):
        if not child.is_dir():
            continue
        nested = child / 'settings.json'
        if nested.is_file():
            _add(nested, child.name)

    for path, fallback in candidates:
        try:
            with path.open() as f:
                data = json.load(f)
        except (json.JSONDecodeError, OSError) as exc:
            logger.warning(
                "per_user_desired_state: skipping settings file %s — %s: %s",
                path.name, type(exc).__name__, exc,
            )
            continue
        if not isinstance(data, dict):
            continue

        normalize_agent_settings(data)
        user_safe_id = _detect_user_safe_id(data, fallback=fallback)
        out.append((user_safe_id, data))
    return out


# ─── Main entrypoint ─────────────────────────────────────────────────────────


def build_desired_state(
    settings_dir: Path,
    catalog_dir: Path,
) -> DesiredStateReport:
    """Build the flat per-user desired-state list (PRD §8.1).

    Logging contract (structured single-line records):
      - per entry: `INFO desired_state ...`
      - per skipped opt-in (unknown to catalog): `WARNING skipped_unknown_mcp ...`
      - per skipped category-B entry without projects: `WARNING skipped_missing_resources ...`
      - one summary line at the end: `INFO desired_state_summary ...`

    The summary's exact substring `desired_state_summary` is what the
    RC1 unit test asserts against, so do NOT rename it without updating
    the test.
    """
    catalog = _load_catalog_dir(catalog_dir)
    users = _load_settings_dir(settings_dir)

    report = DesiredStateReport()
    report.catalog_entries = len(catalog)
    report.users_scanned = len(users)

    seen_shared: set[str] = set()

    for user_safe_id, settings in users:
        agent = settings.get('agent_settings')
        if not isinstance(agent, dict):
            continue
        opt_ins = opt_ins_as_strings(agent.get('mcp_opt_ins'))

        # T-8 (Issue #9b): the per-user "Memory" toggle governs the memory MCPs
        # (mempalace + obsidian). When the user has memory DISABLED, drop them
        # from the desired state so the reconciler deprovisions their per-user
        # resources — keeping the toggle, the managed memory rule, and the MCP
        # provisioning consistent. ZERO-REGRESSION: the default (key absent) is
        # memory-ON, so any existing settings doc leaves desired state byte-for
        # -byte identical. Per-user isolated — read from THIS user's settings.
        if not get_memory_enabled_from_settings(settings):
            dropped = [m for m in opt_ins if m in MEMORY_MCP_NAMES]
            if dropped:
                opt_ins = [m for m in opt_ins if m not in MEMORY_MCP_NAMES]
                logger.info(
                    "memory_disabled_skip user=%s mcps=%s",
                    user_safe_id, ",".join(sorted(dropped)),
                )

        resources = agent.get('mcp_resources') if isinstance(agent.get('mcp_resources'), dict) else {}

        for mcp_name in opt_ins:
            cat = catalog.get(mcp_name)
            if cat is None:
                report.skipped_unknown_mcps.setdefault(user_safe_id, []).append(mcp_name)
                logger.warning(
                    "skipped_unknown_mcp user=%s mcp=%s",
                    user_safe_id, mcp_name,
                )
                continue

            category = cat['category']
            resource_type = cat.get('per_user_resource_type')

            if category == 'D':
                if mcp_name not in seen_shared:
                    report.entries.append(SharedContainerEntry(mcp_name=mcp_name))
                    seen_shared.add(mcp_name)
                    logger.info(
                        "desired_state kind=shared_container mcp=%s category=D",
                        mcp_name,
                    )
            elif category == 'A':
                if mcp_name not in seen_shared:
                    report.entries.append(SharedContainerEntry(mcp_name=mcp_name))
                    seen_shared.add(mcp_name)
                    logger.info(
                        "desired_state kind=shared_container mcp=%s category=A",
                        mcp_name,
                    )
                report.entries.append(PerUserResourceEntry(
                    mcp_name=mcp_name,
                    user_safe_id=user_safe_id,
                    resource_type=resource_type,
                ))
                logger.info(
                    "desired_state kind=per_user_resource mcp=%s user=%s "
                    "resource_type=%s category=A",
                    mcp_name, user_safe_id, resource_type,
                )
            elif category == 'B':
                projects_blob = resources.get(mcp_name) if isinstance(resources, dict) else None
                projects = (
                    projects_blob.get('projects')
                    if isinstance(projects_blob, dict)
                    else None
                )
                if not isinstance(projects, list) or not projects:
                    report.skipped_missing_resources.setdefault(user_safe_id, []).append(mcp_name)
                    logger.warning(
                        "skipped_missing_resources user=%s mcp=%s category=B "
                        "reason=no_projects_in_mcp_resources",
                        user_safe_id, mcp_name,
                    )
                    continue
                for proj in projects:
                    proj_name = proj.get('name') if isinstance(proj, dict) else None
                    if not isinstance(proj_name, str) or not proj_name:
                        continue
                    report.entries.append(PerUserPerProjectContainerEntry(
                        mcp_name=mcp_name,
                        user_safe_id=user_safe_id,
                        project_name=proj_name,
                    ))
                    logger.info(
                        "desired_state kind=per_user_per_project_container "
                        "mcp=%s user=%s project=%s category=B",
                        mcp_name, user_safe_id, proj_name,
                    )
            elif category == 'C':
                report.entries.append(PerUserContainerEntry(
                    mcp_name=mcp_name,
                    user_safe_id=user_safe_id,
                    resource_type=resource_type,
                ))
                logger.info(
                    "desired_state kind=per_user_container mcp=%s user=%s "
                    "resource_type=%s category=C",
                    mcp_name, user_safe_id, resource_type,
                )

    logger.info(
        "desired_state_summary users_scanned=%d catalog_entries=%d "
        "entries=%d shared_containers=%d skipped_unknown=%d "
        "skipped_missing_resources=%d",
        report.users_scanned,
        report.catalog_entries,
        len(report.entries),
        len(report.shared_containers()),
        sum(len(v) for v in report.skipped_unknown_mcps.values()),
        sum(len(v) for v in report.skipped_missing_resources.values()),
    )
    return report
