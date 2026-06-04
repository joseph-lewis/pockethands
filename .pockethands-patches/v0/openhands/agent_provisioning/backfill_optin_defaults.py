"""T21 — backfill default ``mcp_opt_ins`` for pre-Part-2 (None) users.

## Why this exists

`default_seed.default_opt_in_names()` makes every *new* user land with the
curated catalog MCPs opted in (sentinel, obsidian, mempalace, playwright,
marionette — dbmcp excepted). But users created BEFORE the Part-2 opt-in work
have **no** ``mcp_opt_ins`` key at all (``agent_settings.mcp_opt_ins is None``).

`migrate_part2.py` only reverse-maps a user's *existing* ``mcp_config.servers``
into ``mcp_opt_ins``. A user who never had any servers therefore stays
``None``/absent and the Flutter opt-out screen renders **every** integration as
OFF — wrong: the product intent is that the curated defaults are on out of the
box (issue #21).

This module is the missing third leg: a one-shot, idempotent, **data-level**
backfill that seeds ``default_opt_in_names()`` for exactly the users whose
``mcp_opt_ins`` was never set, while leaving a deliberate empty list ``[]``
(an explicit "opt out of everything") untouched.

## The None-vs-[] distinction (the whole point)

We read the **raw** settings JSON and inspect the persisted value BEFORE any
normalization:

* key **absent** or value ``None``  → never set → **seed** defaults.
* value is a **list** (``[]`` included) → a deliberate user state → **leave it**.

This matters because `normalize_agent_settings` coerces a missing/None
``mcp_opt_ins`` to ``[]`` in memory — so by the time the normalizer has run you
can no longer tell "never set" from "explicitly emptied". We therefore decide
from the raw value first, then normalize only when we are going to write.

## Per-user isolation (AGENTS.md §3, non-negotiable)

Each user's own ``settings.json`` is read and (only if it needs seeding)
re-written in place. The backfill never reads one user's file to decide
another's state, and never writes outside the file it is currently processing.

## Idempotency

A marker file ``MIGRATION_OPTIN_BACKFILL_DONE`` is written in the settings root
after a clean pass; subsequent boots short-circuit. Independently of the marker,
a user who already has a list value is skipped — so even a hand-deleted marker
can't double-seed someone.

This module sits ALONGSIDE upstream openhands (it does not override an existing
file). It reuses `agent_settings_part2.normalize_agent_settings` and
`mcp_opt_ins.default_seed.default_opt_in_names` so the persisted shape and the
default set stay in lockstep with the rest of the system.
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

logger = logging.getLogger(__name__)

# ─── Constants ────────────────────────────────────────────────────────────────

MARKER_FILENAME = "MIGRATION_OPTIN_BACKFILL_DONE"

# The per-user settings layout this backfill walks. Part 1's FileSettingsStore
# writes each user's file at ``<settings_root>/users/<safe-id>/settings.json``.
# We glob that shape so we only ever touch real per-user settings files (never
# the top-level ``settings.json`` template, never *.bak snapshots).
USER_GLOB = "users/*/settings.json"


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ─── Default-name resolution (delegates to the single source of truth) ────────

def _resolve_default_names() -> list[str]:
    """The default-ON MCP names, from the opt-in subsystem's own resolver.

    Delegates to `mcp_opt_ins.default_seed.default_opt_in_names`, which derives
    the set from the live catalog minus the exclusion set (``dbmcp``) — exactly
    what a brand-new user is seeded with. Importing lazily keeps this module
    importable in test/CLI contexts where the catalog dir may not be mounted;
    if the import or resolution fails we fall back to the documented legacy
    five-name reference set so a catalog hiccup can never seed an empty list
    (which would look identical to a deliberate opt-out).
    """
    try:
        from openhands.server.mcp_opt_ins.default_seed import (
            DEFAULT_OPT_IN_NAMES,
            default_opt_in_names,
        )
    except Exception as exc:  # pragma: no cover - import-time env issue
        logger.warning(
            "backfill_optin: could not import default_seed (%s: %s) — using "
            "built-in legacy default set",
            type(exc).__name__,
            exc,
        )
        return ["sentinel", "obsidian", "mempalace", "playwright", "marionette"]

    try:
        names = default_opt_in_names()
    except Exception as exc:
        logger.warning(
            "backfill_optin: default_opt_in_names() raised (%s: %s) — using "
            "legacy default set",
            type(exc).__name__,
            exc,
        )
        names = list(DEFAULT_OPT_IN_NAMES)

    # A truly empty result would be indistinguishable from a deliberate opt-out
    # once written, so refuse to seed nothing: fall back to the legacy set.
    if not names:
        logger.warning(
            "backfill_optin: resolved default set is empty — using legacy set "
            "so we never write an empty seed"
        )
        return list(DEFAULT_OPT_IN_NAMES)
    return list(names)


# ─── Raw None-detection (must run BEFORE normalize coerces None → []) ──────────

def _raw_opt_ins_is_unset(settings: dict[str, Any]) -> bool:
    """True iff this user's ``mcp_opt_ins`` was NEVER set.

    "Never set" means: ``agent_settings`` is a dict AND the ``mcp_opt_ins`` key
    is either absent OR explicitly ``None``. Any other value — most importantly
    a list, ``[]`` included — means the user has a deliberate opt-in state we
    must not touch.

    A non-dict ``agent_settings`` (missing / malformed) is treated as NOT
    seedable: we don't synthesize an agent_settings block here (that's Part 1's
    job at sign-in), we only backfill users who already have one but lack the
    opt-in field.
    """
    agent = settings.get("agent_settings")
    if not isinstance(agent, dict):
        return False
    if "mcp_opt_ins" not in agent:
        return True
    return agent["mcp_opt_ins"] is None


def seed_settings(settings: dict[str, Any], default_names: list[str]) -> list[str]:
    """In-place seed of one user's settings dict. Returns names seeded.

    Precondition: caller has confirmed `_raw_opt_ins_is_unset(settings)` — this
    function does NOT re-check the None/[] distinction (it would be lost after
    the normalize step below). It seeds the resolved default names as string
    entries (the same shape `migrate_part2.migrate_settings` appends) plus a
    matching ``mcp_opt_in_history`` entry per name, so the audit trail is
    consistent with the normal opt-in path.

    Idempotent guard retained anyway: a name already present in ``mcp_opt_ins``
    (possible only if a caller bypasses the precondition) is not re-added.
    """
    # Import lazily so the module imports cleanly even if the part2 helper
    # isn't on the path in a bare test context.
    try:
        from openhands.app_server.agent_settings_part2 import (
            normalize_agent_settings,
            opt_ins_as_strings,
        )
    except Exception as exc:  # pragma: no cover
        logger.warning(
            "backfill_optin: could not import agent_settings_part2 (%s: %s) — "
            "seeding with local shape",
            type(exc).__name__,
            exc,
        )
        normalize_agent_settings = None  # type: ignore[assignment]
        opt_ins_as_strings = None  # type: ignore[assignment]

    if normalize_agent_settings is not None:
        normalize_agent_settings(settings)

    agent = settings.get("agent_settings")
    if not isinstance(agent, dict):
        return []

    opt_ins = agent.setdefault("mcp_opt_ins", [])
    history = agent.setdefault("mcp_opt_in_history", [])
    # mcp_resources is part of the normalized shape; ensure it exists so the
    # persisted file matches what new users get (no resource templates needed
    # for a data-level seed — the reconciler provisions on next live toggle).
    agent.setdefault("mcp_resources", {})

    if opt_ins_as_strings is not None:
        existing = {n.lower() for n in opt_ins_as_strings(opt_ins)}
    else:
        existing = {
            (e if isinstance(e, str) else e.get("name", "")).lower()
            for e in opt_ins
            if isinstance(e, (str, dict))
        }

    now = _now_iso()
    seeded: list[str] = []
    for name in default_names:
        if name.lower() in existing:
            continue
        opt_ins.append(name)
        history.append({"name": name, "opted_in_at": now, "opted_out_at": None})
        seeded.append(name)

    return seeded


# ─── File-level helpers ───────────────────────────────────────────────────────

def _atomic_write_text(path: Path, payload: str) -> None:
    """Atomic file write: temp-in-same-dir + os.replace() (mirrors migrate_part2)."""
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


def backfill_settings_file(
    path: Path, default_names: list[str]
) -> tuple[bool, list[str]]:
    """Backfill one user settings file in place.

    Returns ``(changed?, seeded_names)``. The file is only re-written when the
    user's ``mcp_opt_ins`` was unset (None/absent) AND at least one default name
    was seeded. A user with any list value (``[]`` included) is left byte-for-
    byte untouched.

    Raises ValueError if the top-level JSON isn't an object — the directory
    entrypoint records it as a per-file error so one bad file can't abort the run.
    """
    text = path.read_text(encoding="utf-8")
    settings = json.loads(text)
    if not isinstance(settings, dict):
        raise ValueError(
            f"top-level JSON must be an object, got {type(settings).__name__}"
        )

    if not _raw_opt_ins_is_unset(settings):
        return False, []

    seeded = seed_settings(settings, default_names)
    if not seeded:
        return False, []

    _atomic_write_text(path, json.dumps(settings, indent=2))
    return True, seeded


# ─── Directory-level entrypoint ───────────────────────────────────────────────

def backfill_settings_dir(settings_dir: Path) -> dict[str, Any]:
    """Backfill every ``users/*/settings.json`` under ``settings_dir``.

    Idempotent via a marker file in ``settings_dir``. Report shape mirrors
    ``migrate_part2.migrate_settings_dir`` for operator familiarity.
    """
    settings_dir = Path(settings_dir)
    marker = settings_dir / MARKER_FILENAME

    if marker.exists():
        logger.info(
            "backfill_optin marker %s already present — skipping run.", marker
        )
        return {
            "status": "already_done",
            "files_scanned": 0,
            "files_seeded": 0,
            "per_user": {},
            "errors": {},
        }

    default_names = _resolve_default_names()

    per_user: dict[str, list[str]] = {}
    errors: dict[str, str] = {}
    files_scanned = 0
    files_seeded = 0

    for json_file in sorted(settings_dir.glob(USER_GLOB)):
        files_scanned += 1
        # The user's safe-id is the parent dir name (users/<safe-id>/settings.json).
        user_label = json_file.parent.name
        try:
            changed, seeded = backfill_settings_file(json_file, default_names)
        except (json.JSONDecodeError, OSError, ValueError, TypeError) as exc:
            logger.warning(
                "backfill_optin: skipping %s — %s: %s",
                json_file,
                type(exc).__name__,
                exc,
            )
            errors[user_label] = f"{type(exc).__name__}: {exc}"
            continue
        if changed:
            files_seeded += 1
            per_user[user_label] = seeded
            logger.info(
                "backfill_optin: user=%s seeded=%s", user_label, seeded
            )
        else:
            logger.info(
                "backfill_optin: user=%s skipped (already set or no agent_settings)",
                user_label,
            )

    # Only write the done-marker on a fully clean pass — a marker over a partial
    # run would suppress retries AND hide the error signal (same discipline as
    # migrate_part2).
    if errors:
        status = "completed_with_errors"
    else:
        try:
            marker.write_text(_now_iso() + "\n", encoding="utf-8")
            status = "completed"
        except OSError as exc:
            logger.error(
                "backfill_optin: marker write failed at %s — %s: %s",
                marker,
                type(exc).__name__,
                exc,
            )
            errors["<marker>"] = f"{type(exc).__name__}: {exc}"
            status = "completed_marker_failed"

    logger.info(
        "backfill_optin: %s scanned=%d seeded=%d errors=%d dir=%s defaults=%s",
        status,
        files_scanned,
        files_seeded,
        len(errors),
        settings_dir,
        default_names,
    )

    return {
        "status": status,
        "files_scanned": files_scanned,
        "files_seeded": files_seeded,
        "per_user": per_user,
        "errors": errors,
    }


# ─── CLI entrypoint ───────────────────────────────────────────────────────────

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="T21 backfill: seed default mcp_opt_ins for None users."
    )
    parser.add_argument(
        "settings_dir",
        help="Settings root containing users/<id>/settings.json files.",
    )
    parser.add_argument(
        "-v", "--verbose", action="store_true", help="Enable debug logging."
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Scan + report what WOULD be seeded without writing files or marker.",
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(levelname)s: %(message)s",
    )

    if args.dry_run:
        report = _dry_run_report(Path(args.settings_dir))
    else:
        report = backfill_settings_dir(Path(args.settings_dir))
    sys.stdout.write(json.dumps(report, indent=2) + "\n")
    return 0


def _dry_run_report(settings_dir: Path) -> dict[str, Any]:
    """Report which users WOULD be seeded — no writes, no marker."""
    settings_dir = Path(settings_dir)
    default_names = _resolve_default_names()
    would_seed: dict[str, list[str]] = {}
    skipped: list[str] = []
    errors: dict[str, str] = {}
    for json_file in sorted(settings_dir.glob(USER_GLOB)):
        user_label = json_file.parent.name
        try:
            settings = json.loads(json_file.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError) as exc:
            errors[user_label] = f"{type(exc).__name__}: {exc}"
            continue
        if isinstance(settings, dict) and _raw_opt_ins_is_unset(settings):
            would_seed[user_label] = list(default_names)
        else:
            skipped.append(user_label)
    return {
        "status": "dry_run",
        "default_names": default_names,
        "would_seed": would_seed,
        "skipped_already_set": skipped,
        "errors": errors,
    }


if __name__ == "__main__":
    raise SystemExit(main())
