"""Default MCP opt-in seeding on first settings-file creation (T16, PRD §5.2).

PRD §5.1/§5.2: a brand-new user should land with the five general-purpose
catalog MCPs already opted in (sentinel, obsidian, mempalace, playwright,
marionette), each provisioned through the SAME `_do_opt_in` path a manual toggle
uses — so there is exactly one provisioning code path (PRD §5.2: "Each seeded
opt-in runs the normal `_do_opt_in` path ... so there's exactly one provisioning
code path").

dbmcp is deliberately ABSENT from the default set (PRD §5.1.1): it is inert
without a connected SQL Server database, so default-opting a user into it would
attach a usage rule for a tool with nothing behind it.

The default set is env-overridable via `OH_DEFAULT_MCP_OPT_INS` (a comma list —
PRD §5.2). Adding/removing a name there is the ONLY change needed to alter the
default set; no MCP is special-cased (PRD §5.2 + §9, expandability D7).

Seeding routes every name through `_do_opt_in`, which is idempotent: opting into
an MCP a user already holds is a no-op (no duplicate opt-in/history rows, no
second reconciler job). So calling `seed_default_opt_ins` again on a later
sign-in never duplicates state. Seeding is best-effort: a name absent from the
catalog (e.g. its YAML hasn't been built/deployed yet) or an opt-in that raises
is logged and skipped — a seeding hiccup must never break the user's sign-in.

This module sits ALONGSIDE the opt-in router (it does not override an upstream
file). Part 1's first-sign-in settings-file creation calls `seed_default_opt_ins`
once after the file exists; `_do_opt_in` requires the file (it 404s otherwise),
which is exactly the post-creation moment.
"""
from __future__ import annotations

import logging
import os
from typing import Any

from openhands.server.mcp_opt_ins.router import (
    NAME_RE,
    _catalog_dir,
    _do_opt_in,
    _load_catalog_entry,
)

logger = logging.getLogger(__name__)

# Comma-separated default set, env-overridable (PRD §5.2). Unset → the built-in
# five below; set-but-empty → no seeding (an operator off-switch).
DEFAULT_OPT_INS_ENV = 'OH_DEFAULT_MCP_OPT_INS'

# PRD §5.1/§5.2 — the five general-purpose catalog MCPs default-ON for every new
# user. dbmcp is deliberately absent (PRD §5.1.1 — opt-in only).
DEFAULT_OPT_IN_NAMES: tuple[str, ...] = (
    'sentinel',
    'obsidian',
    'mempalace',
    'playwright',
    'marionette',
)


def default_opt_in_names() -> list[str]:
    """The default-ON MCP names, from `OH_DEFAULT_MCP_OPT_INS` or the built-in set.

    The env var is a comma-separated list (PRD §5.2). Whitespace around each
    name is stripped, empties dropped, duplicates collapsed (first wins), and
    each name validated against the catalog `NAME_RE` — a malformed entry is
    skipped with a warning rather than poisoning the whole list. An unset env
    var yields `DEFAULT_OPT_IN_NAMES`; an env var set to an empty / all-blank
    string yields an empty list, which disables default seeding entirely.
    """
    raw = os.environ.get(DEFAULT_OPT_INS_ENV)
    if raw is None:
        return list(DEFAULT_OPT_IN_NAMES)
    names: list[str] = []
    for part in raw.split(','):
        name = part.strip()
        if not name:
            continue
        if not NAME_RE.match(name):
            logger.warning(
                'default_seed: skipping invalid MCP name %r in %s',
                name, DEFAULT_OPT_INS_ENV,
            )
            continue
        if name not in names:
            names.append(name)
    return names


def seed_default_opt_ins(user_safe_id: str) -> dict[str, Any]:
    """Opt `user_safe_id` into each default MCP via the existing `_do_opt_in` path.

    Intended to be called once, right after a user's settings file is first
    created on sign-in (PRD §5.2). Idempotent + best-effort: each name is opted
    in through `_do_opt_in` (a no-op for any the user already holds), a name
    missing from the catalog is skipped, and an opt-in that raises is logged and
    skipped so a seeding failure never breaks sign-in.

    Returns a summary: which names were newly seeded, which were already opted
    in, which were skipped (no catalog entry), and which errored.
    """
    catalog_dir = _catalog_dir()
    seeded: list[str] = []
    already: list[str] = []
    skipped: list[str] = []
    errored: list[str] = []

    for name in default_opt_in_names():
        catalog_entry = _load_catalog_entry(catalog_dir, name)
        if catalog_entry is None:
            logger.warning(
                'default_seed: user=%s default MCP %r not in catalog — skipping',
                user_safe_id, name,
            )
            skipped.append(name)
            continue
        try:
            result = _do_opt_in(user_safe_id, name, catalog_entry)
        except Exception as exc:  # best-effort — a seeding hiccup never breaks sign-in
            logger.warning(
                'default_seed: user=%s opt-in of %r failed (%s: %s) — skipping',
                user_safe_id, name, type(exc).__name__, exc,
            )
            errored.append(name)
            continue
        if result.get('already_opted_in'):
            already.append(name)
        else:
            seeded.append(name)

    logger.info(
        'default_seed: user=%s seeded=%s already=%s skipped=%s errored=%s',
        user_safe_id, seeded, already, skipped, errored,
    )
    return {
        'seeded': seeded,
        'already_opted_in': already,
        'skipped_unknown': skipped,
        'errored': errored,
    }
