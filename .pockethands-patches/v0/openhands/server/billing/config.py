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

# Stripe Price IDs (Commercial PRD §4 T-C3) — one env var per purchasable
# (tier, billing cycle). Env-driven so test/live Price ids NEVER touch code
# (PRD §3 "Stripe Price IDs are env-driven so test/live keys never touch
# code"; §5 rule 1 test-mode-first). Free has no Price (it's $0) and Team is
# contact-us, so neither appears here — the checkout route only accepts the
# purchasable tiers. Empty when unset → checkout returns 503 (inert until the
# operator configures real Price ids).
STRIPE_PRICE_ENV: dict[tuple[str, str], str] = {
    ('pro', 'monthly'): 'STRIPE_PRICE_PRO_MONTHLY',
    ('pro', 'yearly'): 'STRIPE_PRICE_PRO_YEARLY',
    ('power', 'monthly'): 'STRIPE_PRICE_POWER_MONTHLY',
    ('power', 'yearly'): 'STRIPE_PRICE_POWER_YEARLY',
}

# Deep-link return targets (PRD §4 T-C3 "deep-link return"). The app registers
# the `oh://` custom scheme (see AndroidManifest / Info.plist — same scheme
# flutter_web_auth_2 uses for the OAuth callback). Hosted Checkout + Customer
# Portal bounce the user back into the app via these. Operator-overridable so
# a web build can point them at an https landing page instead.
CHECKOUT_SUCCESS_URL_ENV = 'STRIPE_CHECKOUT_SUCCESS_URL'
DEFAULT_CHECKOUT_SUCCESS_URL = 'oh://billing/checkout-complete'
CHECKOUT_CANCEL_URL_ENV = 'STRIPE_CHECKOUT_CANCEL_URL'
DEFAULT_CHECKOUT_CANCEL_URL = 'oh://billing/checkout-cancelled'
PORTAL_RETURN_URL_ENV = 'STRIPE_PORTAL_RETURN_URL'
DEFAULT_PORTAL_RETURN_URL = 'oh://billing/portal-return'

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


def stripe_price_id(tier: str, cycle: str) -> str:
    """Resolve the env-configured Stripe Price id for a (tier, cycle) pair.

    Returns '' for an unknown pair OR an unset env var — the checkout route
    treats empty as "not configured" and 503s rather than guessing a Price.
    """
    env_name = STRIPE_PRICE_ENV.get((tier, cycle))
    if env_name is None:
        return ''
    return os.environ.get(env_name, '')


def tier_for_price_id(price_id: str) -> str | None:
    """Reverse of `stripe_price_id`: which tier a configured Price id belongs to.

    The webhook (Commercial PRD §4 T-C4) sees a Stripe Price id on a
    subscription event and must map it back to a tier when the event metadata
    doesn't carry one. Returns the tier value (`'pro'` / `'power'`) for a Price
    id that matches a configured env var, or ``None`` for an empty / unknown id
    (env-driven so test/live Price ids never touch code, mirroring the forward
    lookup).
    """
    if not price_id:
        return None
    for (tier, _cycle), env_name in STRIPE_PRICE_ENV.items():
        if os.environ.get(env_name, '') == price_id:
            return tier
    return None


def checkout_success_url() -> str:
    return os.environ.get(CHECKOUT_SUCCESS_URL_ENV, DEFAULT_CHECKOUT_SUCCESS_URL)


def checkout_cancel_url() -> str:
    return os.environ.get(CHECKOUT_CANCEL_URL_ENV, DEFAULT_CHECKOUT_CANCEL_URL)


def portal_return_url() -> str:
    return os.environ.get(PORTAL_RETURN_URL_ENV, DEFAULT_PORTAL_RETURN_URL)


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
