"""Shared per-user settings-dir resolution — single source of truth.

The opt-in WRITE path (`mcp_opt_ins/router._settings_dir`) and the background
reconciler READ path (`background_reconciler._resolve_settings_dir`) MUST resolve
the SAME per-user settings dir, or every opt-in write 404s on prod (the
iter-013/014/015 DEFECT-A class: the WRITE path pointed at the wrong dir because
its copy of the precedence had drifted from the reconciler's). Historically each
module carried its own duplicate of the 4-rung precedence; this module is the
ONE definition both import, so a future deploy-layout change can no longer drift
the two apart (PRD §3.2(b), AC-3 / FOLLOW-UP AC-8 hardening item #3).

Stdlib-only by design: it is imported by BOTH a FastAPI router and a
docker-shelling reconciler, so it must not pull either module's heavy deps.
"""
from __future__ import annotations

import os
from pathlib import Path

# Env vars consulted by the precedence (first non-empty wins). Prod exports
# OPENHANDS_USERS_DIR=/.openhands/users and FILE_STORE_PATH=/.openhands but does
# NOT forward OH_USER_SETTINGS_DIR into the container, so rung 2 is the live path.
SETTINGS_DIR_ENV = 'OH_USER_SETTINGS_DIR'
USERS_DIR_ENV = 'OPENHANDS_USERS_DIR'
FILE_STORE_PATH_ENV = 'FILE_STORE_PATH'
DEFAULT_SETTINGS_DIR = Path('/data/openhands/settings')

# Stable source labels reported by `resolve_settings_dir_with_source` so a
# resolution-miss log can say WHICH rung chose the dir (distinguishes
# "user file absent" from "router pointed at the wrong dir").
SOURCE_EXPLICIT = SETTINGS_DIR_ENV
SOURCE_USERS_DIR = USERS_DIR_ENV
SOURCE_FILE_STORE = FILE_STORE_PATH_ENV
SOURCE_DEFAULT = 'default'

__all__ = [
    'SETTINGS_DIR_ENV',
    'USERS_DIR_ENV',
    'FILE_STORE_PATH_ENV',
    'DEFAULT_SETTINGS_DIR',
    'resolve_settings_dir',
    'resolve_settings_dir_with_source',
]


def resolve_settings_dir_with_source() -> tuple[Path, str]:
    """Resolve the per-user settings dir AND report which rung chose it.

    Returns ``(path, source_label)`` where ``source_label`` is the env-var name
    that selected the dir (or ``'default'`` for the final fallback). Precedence
    (first set + non-empty wins):
      1. ``OH_USER_SETTINGS_DIR`` — explicit override (tests / deploy tuning).
      2. ``OPENHANDS_USERS_DIR`` — the deployment's per-user dir (prod sets this
         to ``/.openhands/users``), making both paths correct-by-default.
      3. ``FILE_STORE_PATH`` + ``/users`` — derived from the file-store root.
      4. ``DEFAULT_SETTINGS_DIR`` (``/data/openhands/settings``) — final fallback.
    """
    explicit = os.environ.get(SETTINGS_DIR_ENV)
    if explicit:
        return Path(explicit), SOURCE_EXPLICIT
    users_dir = os.environ.get(USERS_DIR_ENV)
    if users_dir:
        return Path(users_dir), SOURCE_USERS_DIR
    file_store = os.environ.get(FILE_STORE_PATH_ENV)
    if file_store:
        return Path(file_store) / 'users', SOURCE_FILE_STORE
    return DEFAULT_SETTINGS_DIR, SOURCE_DEFAULT


def resolve_settings_dir() -> Path:
    """Resolve the per-user settings dir by 4-rung precedence (see above)."""
    return resolve_settings_dir_with_source()[0]
