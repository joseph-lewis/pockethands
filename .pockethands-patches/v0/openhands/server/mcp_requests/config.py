"""Env-driven configuration for the Request-an-MCP subsystem (PRD §6.2).

All knobs live here so `storage` / the routers never read `os.environ`
directly. Accessors return freshly-evaluated values so tests can
`monkeypatch.setenv(...)` between calls.

The admin allowlist intentionally reuses the SAME env var
(`OH_ADMIN_USER_SAFE_IDS`) the billing / `admin_mcp_state` gates already
use — PRD §6.2 says the admin list endpoint reuses that allowlist.
"""
from __future__ import annotations

import os
from pathlib import Path

# ─── Env var names + defaults ────────────────────────────────────────────────

DB_PATH_ENV = 'OH_MCP_REQUESTS_DB_PATH'
DEFAULT_DB_PATH = Path('/data/openhands/mcp_requests/mcp_requests.db')

# Same allowlist billing / mcp_community / mcp_opt_ins / admin_mcp_state use
# (PRD §6.2: "reuse the OH_ADMIN_USER_SAFE_IDS allowlist").
ADMIN_IDS_ENV = 'OH_ADMIN_USER_SAFE_IDS'
DEFAULT_ADMIN_IDS = 'joseph-lewis'

# PRD §6.2 — "rate-limited, e.g. ≤10/day/user".
RATE_LIMIT_ENV = 'OH_MCP_REQUESTS_RATE_LIMIT_PER_DAY'
RATE_LIMIT_PER_DAY = 10

# Sliding window the rate limit is measured over (PRD §6.2 "per day").
RATE_LIMIT_WINDOW_SECONDS = 24 * 60 * 60

# Database directory mode (mirrors billing/mcp_community — defence in depth).
DB_DIR_MODE = 0o700


# ─── Accessors ───────────────────────────────────────────────────────────────


def _csv_set(raw: str) -> set[str]:
    return {part.strip() for part in raw.split(',') if part.strip()}


def db_path() -> Path:
    return Path(os.environ.get(DB_PATH_ENV, str(DEFAULT_DB_PATH)))


def admin_user_safe_ids() -> set[str]:
    return _csv_set(os.environ.get(ADMIN_IDS_ENV, DEFAULT_ADMIN_IDS))


def rate_limit_per_day() -> int:
    """Max requests one user may submit per rolling 24h window (PRD §6.2).

    Env-overridable (`OH_MCP_REQUESTS_RATE_LIMIT_PER_DAY`) so deploys can
    retune and tests can dial it low. A non-int / non-positive value falls
    back to the default rather than disabling the limit.
    """
    raw = os.environ.get(RATE_LIMIT_ENV)
    if raw is None:
        return RATE_LIMIT_PER_DAY
    try:
        value = int(raw)
    except (TypeError, ValueError):
        return RATE_LIMIT_PER_DAY
    return value if value > 0 else RATE_LIMIT_PER_DAY
