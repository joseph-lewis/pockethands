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
    _load_catalog_entries,
    _load_catalog_entry,
    _sanitize_user_safe_id,
)

logger = logging.getLogger(__name__)

# Comma-separated EXPLICIT default set (env-overridable). When SET, this is the
# authoritative default-ON list and the catalog is NOT consulted — set it to
# pin an exact set (or to an empty/all-blank string to disable seeding entirely,
# an operator off-switch). When UNSET (the normal production case) the default
# set is DERIVED from the live catalog minus the exclusion set below.
DEFAULT_OPT_INS_ENV = 'OH_DEFAULT_MCP_OPT_INS'

# Comma-separated catalog names to EXCLUDE from the catalog-derived default set.
# Unset → the built-in exclusion (`dbmcp`): it is inert without a connected SQL
# Server DB, so default-opting users into it would attach a usage rule for a
# tool with nothing behind it (PRD §5.1.1 — dbmcp is opt-in only). Set it to a
# different comma list to change which MCPs are opt-in-only; set it to an
# empty/all-blank string to make EVERY catalog MCP default-ON (including dbmcp).
DEFAULT_OPT_IN_EXCLUDE_ENV = 'OH_DEFAULT_MCP_EXCLUDE'

# Built-in exclusion when OH_DEFAULT_MCP_EXCLUDE is unset.
DEFAULT_EXCLUDE_NAMES: tuple[str, ...] = ('dbmcp',)

# Legacy/back-compat reference set — the five general-purpose catalog MCPs that
# were hardcoded before the default became catalog-derived. Retained ONLY so
# older tests / callers that import this symbol keep working; production no
# longer uses it (the default now derives from the catalog minus dbmcp, which
# yields exactly these five for the current 6-entry catalog). Do NOT add new
# MCPs here — add their YAML to the catalog and they become default-ON
# automatically.
DEFAULT_OPT_IN_NAMES: tuple[str, ...] = (
    'sentinel',
    'obsidian',
    'mempalace',
    'playwright',
    'marionette',
)


def _parse_env_name_list(env_var: str) -> list[str] | None:
    """Parse a comma-separated, NAME_RE-validated env list.

    Returns ``None`` when the env var is UNSET (caller falls back to a default);
    returns a possibly-empty list when it is set. Whitespace is stripped,
    empties dropped, duplicates collapsed (first wins), and each name validated
    against the catalog ``NAME_RE`` — a malformed entry is skipped with a
    warning rather than poisoning the whole list.
    """
    raw = os.environ.get(env_var)
    if raw is None:
        return None
    names: list[str] = []
    for part in raw.split(','):
        name = part.strip()
        if not name:
            continue
        if not NAME_RE.match(name):
            logger.warning(
                'default_seed: skipping invalid MCP name %r in %s', name, env_var,
            )
            continue
        if name not in names:
            names.append(name)
    return names


def _exclude_names() -> set[str]:
    """The set of catalog names excluded from the catalog-derived default.

    From ``OH_DEFAULT_MCP_EXCLUDE`` when set (an explicit empty string ⇒ exclude
    nothing ⇒ every catalog MCP default-ON, including dbmcp), else the built-in
    ``DEFAULT_EXCLUDE_NAMES`` (``dbmcp``).
    """
    parsed = _parse_env_name_list(DEFAULT_OPT_IN_EXCLUDE_ENV)
    if parsed is None:
        return set(DEFAULT_EXCLUDE_NAMES)
    return set(parsed)


def _catalog_default_names() -> list[str]:
    """Every catalog MCP name (sorted, deduped) minus the exclusion set.

    This is the production default: a brand-new MCP added to the catalog becomes
    default-ON for new users with NO code change (just commit its YAML + reload),
    which is the admin requirement — all global catalog MCPs ON by default,
    dbmcp the sole built-in exception. Reads the same catalog the opt-in router
    serves, so the default set can never drift from what the UI shows.
    """
    exclude = _exclude_names()
    names: list[str] = []
    for entry in _load_catalog_entries(_catalog_dir()):
        name = entry.get('name')
        if not isinstance(name, str) or not NAME_RE.match(name):
            continue
        if name in exclude or name in names:
            continue
        names.append(name)
    return sorted(names)


def default_opt_in_names() -> list[str]:
    """The default-ON MCP names for a brand-new user.

    Resolution order:
      1. ``OH_DEFAULT_MCP_OPT_INS`` SET → use that explicit, validated list
         verbatim (the catalog is not consulted). An empty/all-blank value
         yields ``[]`` which disables seeding (operator off-switch).
      2. ``OH_DEFAULT_MCP_OPT_INS`` UNSET (normal production) → DERIVE from the
         live catalog minus ``OH_DEFAULT_MCP_EXCLUDE`` (default: ``dbmcp``).

    Deriving from the catalog (rather than a hardcoded list) means every global
    catalog MCP is default-ON for new + existing users, dbmcp excepted, and a
    future catalog addition auto-enrolls with no code change.
    """
    explicit = _parse_env_name_list(DEFAULT_OPT_INS_ENV)
    if explicit is not None:
        return explicit
    return _catalog_default_names()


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


def seed_default_opt_ins_for_user(raw_user_id: str) -> dict[str, Any]:
    """Seed defaults from a RAW identity (e.g. ``github:42229769``).

    The first-sign-in settings hook (``FileSettingsStore.store``) only knows the
    raw canonical user id; the opt-in subsystem keys its per-user store on a
    *sanitised* id (``github:42229769`` → ``github-42229769``). This wrapper
    applies the opt-in router's OWN ``_sanitize_user_safe_id`` — the single
    source of truth for that transform — then delegates to
    :func:`seed_default_opt_ins`, so seeded opt-ins land in exactly the file the
    toggle API reads. A raw id that sanitises to ``None`` (anonymous, malformed)
    is a no-op (returns an empty summary with ``skipped_unknown=['<bad-id>']``)
    rather than touching disk.
    """
    safe_id = _sanitize_user_safe_id(raw_user_id)
    if not safe_id:
        logger.info(
            'default_seed: raw user id %r did not sanitise to a user_safe_id — '
            'skipping seeding (anonymous / malformed)',
            raw_user_id,
        )
        return {
            'seeded': [],
            'already_opted_in': [],
            'skipped_unknown': [raw_user_id],
            'errored': [],
        }
    return seed_default_opt_ins(safe_id)
