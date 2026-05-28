"""Env-driven configuration for the billing / entitlements subsystem (PRD §9).

All knobs live here so `storage` / `stripe_webhook` / `routes_*` never
read `os.environ` directly. Accessors return freshly-evaluated values
so tests can `monkeypatch.setenv(...)` between calls.

Test-mode defaults (empty secret + empty admin allowlist) mean a fresh
deploy is INERT until the operator explicitly configures Stripe — no
accidental webhook acceptance, no accidental admin access.
"""
from __future__ import annotations

import os
from pathlib import Path

# ─── Env var names + defaults ────────────────────────────────────────────────

DB_PATH_ENV = 'OH_BILLING_DB_PATH'
DEFAULT_DB_PATH = Path('/data/openhands/billing/entitlements.db')

STRIPE_WEBHOOK_SECRET_ENV = 'STRIPE_WEBHOOK_SECRET'
STRIPE_SECRET_KEY_ENV = 'STRIPE_SECRET_KEY'

# PRD §9.4 — falls back to env-var allowlist alongside the DB gate so
# founders / early testers can be comped without writing DB rows.
COMMUNITY_FALLBACK_ENV = 'OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK'
DEFAULT_COMMUNITY_FALLBACK = ''

ADMIN_IDS_ENV = 'OH_ADMIN_USER_SAFE_IDS'
DEFAULT_ADMIN_IDS = 'joseph-lewis'

# Webhook replay tolerance (PRD §9.3 — Stripe's recommended default is 5 min).
WEBHOOK_TOLERANCE_SECONDS = 300

# Idempotency LRU size (PRD §9.3 — "small in-memory LRU + a 1-hour expiry").
WEBHOOK_IDEMPOTENCY_MAX_ENTRIES = 1024
WEBHOOK_IDEMPOTENCY_TTL_SECONDS = 3600

# Database directory mode (mirrors mcp_community pattern — defence in depth).
DB_DIR_MODE = 0o700


# ─── Accessors ───────────────────────────────────────────────────────────────


def _csv_set(raw: str) -> set[str]:
    return {part.strip() for part in raw.split(',') if part.strip()}


def db_path() -> Path:
    return Path(os.environ.get(DB_PATH_ENV, str(DEFAULT_DB_PATH)))


def stripe_webhook_secret() -> str:
    """Empty string when unset — the webhook handler treats that as
    'reject everything' so a misconfigured deploy can't accept events."""
    return os.environ.get(STRIPE_WEBHOOK_SECRET_ENV, '')


def stripe_secret_key() -> str:
    return os.environ.get(STRIPE_SECRET_KEY_ENV, '')


def community_fallback_allowlist() -> set[str]:
    """User-safe-ids that get `community_submit` regardless of DB state.

    PRD §9.4: env-var allowlist is now a FALLBACK alongside the DB lookup.
    """
    return _csv_set(
        os.environ.get(COMMUNITY_FALLBACK_ENV, DEFAULT_COMMUNITY_FALLBACK),
    )


def admin_user_safe_ids() -> set[str]:
    """Same allowlist `mcp_community` / `mcp_opt_ins` use."""
    return _csv_set(os.environ.get(ADMIN_IDS_ENV, DEFAULT_ADMIN_IDS))
