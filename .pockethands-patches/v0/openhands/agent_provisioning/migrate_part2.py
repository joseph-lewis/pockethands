"""T-AP2-S2 — Part 2 settings-file migration (PRD §7.3).

Runs once on first server boot of a Part-2 image. For every per-user
settings JSON in `/data/openhands/settings/`, reverse-maps the user's
`agent_settings.mcp_config.servers` to the new Part 2 fields and writes
the file back atomically.

Per PRD §7.3 the migration:
1. Reads every settings file in the settings dir.
2. For each, reverse-maps `mcp_config.servers` to `mcp_opt_ins` +
   `mcp_resources` + `mcp_opt_in_history`.
3. Mutates the file in-place atomically (write-temp + rename).
4. Writes `MIGRATION_PART2_DONE` marker in the settings dir; further
   runs short-circuit immediately.
5. Logs a per-user migration report.

Idempotency contract:
- Marker file present → whole run is skipped.
- Marker absent but a user already has an opt-in entry for a given MCP
  → that MCP is NOT re-appended (prevents duplicate history entries if
  someone deletes the marker by accident).

This module sits ALONGSIDE upstream openhands; it does not override an
existing file. Importing reuses Part 2's existing normalizer to keep the
default-fields shape in lockstep.
"""
from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from openhands.app_server.agent_settings_part2 import (
    normalize_agent_settings,
    opt_ins_as_strings,
)

logger = logging.getLogger(__name__)


# ─── Constants ────────────────────────────────────────────────────────────────

MARKER_FILENAME = "MIGRATION_PART2_DONE"

# Per PRD §7.3 step 2 — the five Part 1 catalog entries that may be present
# in a pre-Part-2 user's `mcp_config.servers`. Order is the canonical PRD
# order (sentinel, obsidian, mempalace, dbmcp, playwright).
PART1_CATALOG_NAMES: tuple[str, ...] = (
    "sentinel",
    "obsidian",
    "mempalace",
    "dbmcp",
    "playwright",
)

# Placeholder project name for the per-Part-1 dbmcp container. Part 2 lets
# users add/rename DBMCP projects via the UI; the migration just preserves
# that ONE project existed so the reconciler keeps the container alive.
DBMCP_LEGACY_PROJECT_NAME = "legacy"


# ─── Resource builders (PRD §7.3 step 2) ──────────────────────────────────────


def _build_resources_for(name: str, user_safe_id: str) -> dict[str, Any] | None:
    """Build `mcp_resources[name]` for one MCP, mirroring PRD §7 sample."""
    if name == "sentinel":
        return {"project_prefix": user_safe_id}
    if name == "obsidian":
        return {"vault_path": f"{user_safe_id}Default", "size_bytes": 0}
    if name == "mempalace":
        return {
            "palace_path": f"/data/mempalace/{user_safe_id}/palace.db",
            "size_bytes": 0,
        }
    if name == "playwright":
        return {"container": f"oh-mcp-playwright-{user_safe_id}"}
    if name == "dbmcp":
        return {
            "projects": [
                {
                    "name": DBMCP_LEGACY_PROJECT_NAME,
                    "container": (
                        f"oh-mcp-dbmcp-{user_safe_id}-{DBMCP_LEGACY_PROJECT_NAME}"
                    ),
                }
            ]
        }
    return None


# Part 1's sanitizer normalizes user identifiers via regex
# `[^a-zA-Z0-9-]` → `-`, max 32 chars (T-AP-E5 guardrail). A value coming
# out of that sanitizer matches this allowlist exactly. The migration
# enforces the same shape independently so a partially-migrated or hostile
# settings file can't introduce shell-metachar, whitespace, or any other
# value that downstream provisioners (which may shell out) would interpret.
import re as _re

# Leading char must be alphanumeric (no leading hyphen) so the id can never
# be interpreted as a CLI option by downstream provisioners that might pass
# it as an argv element without `--` separator handling (Sentinel #iv98s).
_SAFE_USER_ID_RE = _re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}\Z")


def _is_safe_user_id(value: str) -> bool:
    """Reject anything outside Part 1's canonical sanitized shape.

    Allowed: 1–32 chars of `[A-Za-z0-9-]`, leading char alphanumeric only.
    Rejected: empty, `.`, `..`, leading-hyphen (CLI-option-confusable),
    anything with `/`, `\\`, whitespace, `$`, `;`, `:`, backticks, quotes,
    Unicode, etc. — none of which Part 1's sanitizer would have produced.
    Carried forward from T-AP-E5 hardening + Sentinel #xbtdu4 + #iv98s.
    """
    if value in (".", ".."):
        return False
    return _SAFE_USER_ID_RE.fullmatch(value) is not None


def _detect_user_safe_id(settings: dict[str, Any]) -> str:
    """Stable per-user id for resource templates.

    The settings file's top-level `user_id` is already the sanitized safe-id
    (per Part 1's FileSettingsStore). Fall back to other id-shaped keys, and
    finally to `unknown` so resource templates remain well-formed even if
    a malformed file reaches the migration. Each candidate is re-validated
    here as defense-in-depth — Part 1's sanitizer might have changed and a
    hostile or partially-migrated settings file must not yield a traversal
    id like `../../other-user` or a shell-metachar id like `foo$(id)`.
    """
    for key in ("user_id", "user_safe_id", "github_id"):
        v = settings.get(key)
        if v is None:
            continue
        if not isinstance(v, str):
            # Structurally invalid (number, list, dict, ...) — log so an
            # operator debugging a fallback `unknown` can trace why the
            # primary identifier was ignored (Sentinel #qekol).
            logger.warning(
                "migrate_part2: rejecting non-string %s of type %s; "
                "falling back",
                key,
                type(v).__name__,
            )
            continue
        if _is_safe_user_id(v):
            return v
        logger.warning(
            "migrate_part2: rejecting unsafe %s=%r (outside the Part 1 "
            "sanitized allowlist [A-Za-z0-9-]{1,32}, leading char "
            "alphanumeric); falling back",
            key,
            v,
        )
    return "unknown"


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ─── Per-settings-dict migration ──────────────────────────────────────────────


def migrate_settings(settings: dict[str, Any]) -> list[str]:
    """In-place migrate one user's settings dict. Returns names added.

    Idempotent: an MCP already present in `mcp_opt_ins` is not re-added.
    """
    normalize_agent_settings(settings)

    agent = settings.get("agent_settings")
    if not isinstance(agent, dict):
        return []

    opt_ins = agent.setdefault("mcp_opt_ins", [])
    resources = agent.setdefault("mcp_resources", {})
    history = agent.setdefault("mcp_opt_in_history", [])

    mcp_config = agent.get("mcp_config")
    servers = mcp_config.get("servers") if isinstance(mcp_config, dict) else None
    if not isinstance(servers, dict):
        return []

    existing = {n.lower() for n in opt_ins_as_strings(opt_ins)}
    user_safe_id = _detect_user_safe_id(settings)
    added: list[str] = []
    now = _now_iso()

    for name in PART1_CATALOG_NAMES:
        if name not in servers or name in existing:
            continue
        opt_ins.append(name)
        res = _build_resources_for(name, user_safe_id)
        if res is not None and name not in resources:
            resources[name] = res
        history.append(
            {"name": name, "opted_in_at": now, "opted_out_at": None}
        )
        added.append(name)

    return added


# ─── File-level helpers ───────────────────────────────────────────────────────


def _atomic_write_text(path: Path, payload: str) -> None:
    """Atomic file write: temp-in-same-dir + os.replace()."""
    fd, tmp_path = tempfile.mkstemp(
        dir=str(path.parent),
        prefix=path.name + ".",
        suffix=".tmp",
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(payload)
        os.replace(tmp_path, path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def migrate_settings_file(path: Path) -> tuple[bool, list[str]]:
    """Migrate one user settings file in-place.

    Returns (changed?, list-of-added-opt-in-names). The file is re-written
    whenever migration produced any change — that includes the case where
    normalize_agent_settings() added empty default Part 2 keys but the
    user had no Part 1 servers to opt-in. PRD §7.3 requires "all new Part 2
    fields" be present in the persisted JSON, not just the in-memory dict.

    Raises ValueError if the file's top-level JSON value isn't a dict —
    the directory entrypoint catches this and records it as a per-file
    error so one malformed file can't abort the whole run.
    """
    text = path.read_text(encoding="utf-8")
    settings = json.loads(text)
    if not isinstance(settings, dict):
        raise ValueError(
            f"top-level JSON must be an object, got {type(settings).__name__}"
        )
    before = json.dumps(settings, sort_keys=True)
    added = migrate_settings(settings)
    after = json.dumps(settings, sort_keys=True)
    if before == after:
        return False, []
    _atomic_write_text(path, json.dumps(settings, indent=2))
    return True, added


# ─── Directory-level entrypoint ───────────────────────────────────────────────


def migrate_settings_dir(settings_dir: Path) -> dict[str, Any]:
    """Migrate every `*.json` in `settings_dir`. Idempotent via marker file.

    Report shape:
        {
          "status": "completed"               # all files OK, marker written
                  | "completed_with_errors"   # some files errored, marker NOT written
                  | "already_done"            # marker was present at entry
                  | "completed_marker_failed",# files OK but marker write raised
          "files_scanned": int,
          "files_migrated": int,
          "per_user": {filename_stem: [added_opt_in_names]},
          "errors": {filename or "<marker>": error_message},
        }
    """
    settings_dir = Path(settings_dir)
    marker = settings_dir / MARKER_FILENAME

    if marker.exists():
        logger.info(
            "Part 2 migration marker %s already present — skipping run.", marker
        )
        return {
            "status": "already_done",
            "files_scanned": 0,
            "files_migrated": 0,
            "per_user": {},
            "errors": {},
        }

    per_user: dict[str, list[str]] = {}
    errors: dict[str, str] = {}
    files_scanned = 0
    files_migrated = 0

    for json_file in sorted(settings_dir.glob("*.json")):
        files_scanned += 1
        try:
            changed, added = migrate_settings_file(json_file)
        except (json.JSONDecodeError, OSError, ValueError, TypeError) as exc:
            logger.warning(
                "migrate_part2: skipping %s — %s: %s",
                json_file.name,
                type(exc).__name__,
                exc,
            )
            errors[json_file.name] = f"{type(exc).__name__}: {exc}"
            continue
        if changed:
            files_migrated += 1
            per_user[json_file.stem] = added
            logger.info(
                "migrate_part2: %s — opted in: %s", json_file.name, added
            )
        else:
            logger.debug(
                "migrate_part2: %s — no changes (already migrated or no Part 1 "
                "servers).",
                json_file.name,
            )

    # Per PRD §7.3 step 4 — write marker so subsequent boots don't rescan
    # a known-clean directory. Skip the marker if any file errored: a
    # done-marker on a partial migration would suppress retries and the
    # error signal that operators rely on.
    if errors:
        status = "completed_with_errors"
    else:
        try:
            marker.write_text(_now_iso() + "\n", encoding="utf-8")
            status = "completed"
        except OSError as exc:
            # Files were rewritten successfully but the marker couldn't be
            # persisted (e.g. read-only mount, ENOSPC mid-write). Surface
            # this distinctly so the next boot retries the (now-idempotent)
            # migration and operators see why no marker exists.
            logger.error(
                "migrate_part2: marker write failed at %s — %s: %s",
                marker,
                type(exc).__name__,
                exc,
            )
            errors["<marker>"] = f"{type(exc).__name__}: {exc}"
            status = "completed_marker_failed"

    # Single aggregate completion line — library callers that don't print
    # the returned report (boot-time invocations) still get one structured
    # summary in the log stream (Sentinel #kellwt).
    logger.info(
        "migrate_part2: %s scanned=%d migrated=%d errors=%d dir=%s",
        status,
        files_scanned,
        files_migrated,
        len(errors),
        settings_dir,
    )

    return {
        "status": status,
        "files_scanned": files_scanned,
        "files_migrated": files_migrated,
        "per_user": per_user,
        "errors": errors,
    }


# ─── CLI entrypoint ───────────────────────────────────────────────────────────


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Part 2 settings migration (PRD §7.3)."
    )
    parser.add_argument(
        "settings_dir",
        help="Directory containing per-user *.json settings files.",
    )
    parser.add_argument(
        "-v", "--verbose", action="store_true", help="Enable debug logging."
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(levelname)s: %(message)s",
    )
    report = migrate_settings_dir(Path(args.settings_dir))
    sys.stdout.write(json.dumps(report, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
