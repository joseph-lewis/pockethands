"""Stripe Checkout + Customer Portal session routes (Commercial PRD §4 T-C3).

Mounts two authenticated POST endpoints under ``/api/billing``:

  * ``POST /api/billing/checkout`` — body ``{tier, cycle}``. Resolves the
    env-configured Stripe Price id for that (tier, cycle), creates a hosted
    Checkout Session bound to the caller's identity, and returns its URL.
  * ``POST /api/billing/portal`` — creates a Customer Portal session for the
    caller's existing Stripe customer and returns its URL.

Both bounce the user back into the app via the `oh://` deep-link return URLs
from `config` (PRD §4 T-C3 "deep-link return").

Design rules from the PRD:
  * **Server-side truth / no secret leakage** (§5 rules 2-3): the client sends
    only a (tier, cycle); the server maps it to a Price id and never returns
    the Stripe secret or ids — only the hosted URL.
  * **Per-user isolation** (§5 rule 4): every session is bound to the caller's
    own ``user_safe_id`` (via `client_reference_id` + metadata) and, for the
    portal, the caller's own stored Stripe customer.
  * **Test-mode-first / unattended-safe** (§5 rule 1): with no Price id / secret
    configured the routes 503 instead of erroring out — no real Stripe account
    is needed to deploy. The Stripe client is fetched via a factory so unit
    tests inject a fake (PRD §7 — mocked Stripe client, no live network).

Mirrors `tier_routes.py`: same auth + path-safe sanitisation, and the blocking
SQLite read of the caller's Stripe customer is pushed onto a thread.
"""
from __future__ import annotations

import asyncio
import logging
import re

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.billing import config, tier_store
from openhands.server.billing.schemas import (
    CheckoutRequest,
    CheckoutSessionOut,
    PortalSessionOut,
)
from openhands.server.billing.stripe_client import (
    StripeClientError,
    get_stripe_client,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

checkout_router = APIRouter(
    prefix='/api/billing',
    tags=['billing-checkout'],
)


def _sanitize_user_safe_id(user_id: str) -> str | None:
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


async def _require_user_safe_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    safe = _sanitize_user_safe_id(user_id)
    if safe is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')
    return safe


@checkout_router.post('/checkout')
async def create_checkout_session(
    body: CheckoutRequest,
    request: Request,
) -> CheckoutSessionOut:
    user_safe_id = await _require_user_safe_id(request)

    price_id = config.stripe_price_id(body.tier, body.cycle)
    if not price_id:
        # No Price configured for this plan → operator hasn't wired Stripe yet.
        raise HTTPException(503, 'billing not configured for the requested plan')

    try:
        client = get_stripe_client()
    except StripeClientError as exc:
        logger.warning('billing: checkout requested but Stripe not configured: %s', exc)
        raise HTTPException(503, 'billing not configured') from exc

    # Reuse an existing Stripe customer if the caller already has one so a
    # repeat purchase doesn't fork a duplicate customer (isolation: their row).
    row = await asyncio.to_thread(tier_store.current_tier, user_safe_id)
    existing_customer = row.get('stripe_customer_id')
    customer_id = existing_customer if isinstance(existing_customer, str) else None

    try:
        session = await client.create_checkout_session(
            price_id=price_id,
            success_url=config.checkout_success_url(),
            cancel_url=config.checkout_cancel_url(),
            client_reference_id=user_safe_id,
            customer_id=customer_id,
            metadata={
                'user_safe_id': user_safe_id,
                'tier': body.tier,
                'cycle': body.cycle,
            },
        )
    except StripeClientError as exc:
        logger.warning('billing: checkout session creation failed: %s', exc)
        raise HTTPException(502, 'failed to create checkout session') from exc

    return CheckoutSessionOut(url=session.url)


@checkout_router.post('/portal')
async def create_portal_session(request: Request) -> PortalSessionOut:
    user_safe_id = await _require_user_safe_id(request)

    row = await asyncio.to_thread(tier_store.current_tier, user_safe_id)
    customer = row.get('stripe_customer_id')
    if not isinstance(customer, str) or not customer:
        # No Stripe customer yet — the user has never checked out. The app
        # should route them to checkout instead of the portal.
        raise HTTPException(409, 'no billing account yet; subscribe first')

    try:
        client = get_stripe_client()
    except StripeClientError as exc:
        logger.warning('billing: portal requested but Stripe not configured: %s', exc)
        raise HTTPException(503, 'billing not configured') from exc

    try:
        session = await client.create_portal_session(
            customer_id=customer,
            return_url=config.portal_return_url(),
        )
    except StripeClientError as exc:
        logger.warning('billing: portal session creation failed: %s', exc)
        raise HTTPException(502, 'failed to create portal session') from exc

    return PortalSessionOut(url=session.url)


__all__ = ['checkout_router', 'create_checkout_session', 'create_portal_session']
