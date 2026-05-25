"""Env-driven configuration for the community MCP catalog submission flow.

All knobs live here so the routes / storage / validator code never reads
`os.environ` directly. Each accessor returns a freshly-evaluated value so
tests can `monkeypatch.setenv(...)` between calls.

Defaults are tuned for the v1 closed-beta deploy described in PRD §1 and
§2.4: nobody can submit until `OH_MCP_COMMUNITY_SUBMITTERS` is set (empty
allowlist = closed beta), and only the existing admin allowlist
(`OH_ADMIN_USER_SAFE_IDS`, default `joseph-lewis`) can review.
"""
from __future__ import annotations

import os
from pathlib import Path

# ─── Env var names + defaults ────────────────────────────────────────────────

SUBMITTERS_ENV = 'OH_MCP_COMMUNITY_SUBMITTERS'
DEFAULT_SUBMITTERS = ''  # closed beta — empty list = nobody can submit

IMAGE_REGISTRIES_ENV = 'OH_MCP_COMMUNITY_IMAGE_REGISTRIES'
DEFAULT_IMAGE_REGISTRIES = (
    'ghcr.io/,'
    'mcr.microsoft.com/,'
    'docker.io/,'
    'registry-1.docker.io/'
)

DB_PATH_ENV = 'OH_MCP_COMMUNITY_DB_PATH'
DEFAULT_DB_PATH = Path('/data/openhands/mcp_community/submissions.db')

CATALOG_DIR_ENV = 'OH_MCP_COMMUNITY_CATALOG_DIR'
DEFAULT_CATALOG_DIR = Path('/workspace/pockethands/mcp-catalog')

LOCKS_DIR_ENV = 'OH_MCP_COMMUNITY_LOCKS_DIR'
DEFAULT_LOCKS_DIR = Path('/data/openhands/.locks')

ADMIN_IDS_ENV = 'OH_ADMIN_USER_SAFE_IDS'
DEFAULT_ADMIN_IDS = 'joseph-lewis'

# PRD §4.1 — 3 pending per user. PRD §12 — 16 KB max yaml_body.
MAX_PENDING_PER_USER = 3
MAX_YAML_BYTES = 16 * 1024

# Database directory mode (PRD §2.3 — "parent dir created mode 0700").
DB_DIR_MODE = 0o700
CATALOG_FILE_MODE = 0o644
LOCK_FILE_MODE = 0o600


# ─── Accessors ───────────────────────────────────────────────────────────────


def _csv_set(raw: str) -> set[str]:
    return {part.strip() for part in raw.split(',') if part.strip()}


def submitter_allowlist() -> set[str]:
    """Parse `OH_MCP_COMMUNITY_SUBMITTERS`. Empty = closed beta. `*` is
    handled as the magic "anyone signed-in" token by `can_submit`."""
    return _csv_set(os.environ.get(SUBMITTERS_ENV, DEFAULT_SUBMITTERS))


def can_submit(user_safe_id: str) -> bool:
    """True iff `user_safe_id` may POST a new submission.

    Precedence (commercial-launch PRD §9.4 added a DB gate above the env
    gate so Stripe subscriptions can unlock submission rights):
      1. `billing.storage.has_entitlement(uid, 'community_submit')` — the
         Stripe-driven DB gate. Errors (DB absent, schema not built) fall
         through silently so test envs that don't provision billing still
         exercise the env-var path.
      2. `OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK` — comp founders + early
         testers regardless of DB state.
      3. `OH_MCP_COMMUNITY_SUBMITTERS` — original closed-beta env gate
         (empty = nobody; `*` = any signed-in user; CSV = strict list).
    """
    if not isinstance(user_safe_id, str) or not user_safe_id:
        return False
    # 1. DB gate (Stripe entitlements). Best-effort — never raises.
    try:
        from openhands.server.billing.storage import has_entitlement
        if has_entitlement(user_safe_id, 'community_submit'):
            return True
    except Exception:  # noqa: BLE001 — DB absent / not provisioned in test envs
        pass
    # 2. Fallback allowlist (founders, early testers).
    try:
        from openhands.server.billing.config import community_fallback_allowlist
        if user_safe_id in community_fallback_allowlist():
            return True
    except Exception:  # noqa: BLE001 — billing package not importable
        pass
    # 3. Original env gate.
    allow = submitter_allowlist()
    if '*' in allow:
        return True
    return user_safe_id in allow


def image_registry_allowlist() -> tuple[str, ...]:
    """Prefixes the submitted YAML's `image` field MUST start with (PRD §2.5
    rule 1). `built-locally` is handled separately by the community
    validator (rule 2 forbids it for v1)."""
    raw = os.environ.get(IMAGE_REGISTRIES_ENV, DEFAULT_IMAGE_REGISTRIES)
    return tuple(part.strip() for part in raw.split(',') if part.strip())


def db_path() -> Path:
    return Path(os.environ.get(DB_PATH_ENV, str(DEFAULT_DB_PATH)))


def catalog_dir() -> Path:
    return Path(os.environ.get(CATALOG_DIR_ENV, str(DEFAULT_CATALOG_DIR)))


def locks_dir() -> Path:
    return Path(os.environ.get(LOCKS_DIR_ENV, str(DEFAULT_LOCKS_DIR)))


def admin_user_safe_ids() -> set[str]:
    """Mirrors `mcp_opt_ins.router._admin_user_safe_ids` — same env var, same
    default — so the admin allowlist is consistent across the router family.
    """
    return _csv_set(os.environ.get(ADMIN_IDS_ENV, DEFAULT_ADMIN_IDS))
