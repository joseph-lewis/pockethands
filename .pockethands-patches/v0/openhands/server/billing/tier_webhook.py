"""Stripe webhook → per-user tier transitions (Commercial PRD §4 T-C4 / G2).

Mounts ``POST /api/billing/webhook`` — the **source of truth** for a user's
subscription tier. Stripe is the only writer in production; the app merely
reflects what this drives into `tier_store` (PRD §5 rule 3).

Events handled (PRD §4 T-C4):
  * ``checkout.session.completed``    → activate the purchased tier (status active)
  * ``customer.subscription.updated`` → refresh tier + status from Stripe state
  * ``customer.subscription.deleted`` → downgrade to **Free** (status canceled)
  * ``invoice.payment_failed``        → mark the existing plan ``past_due``

Security + reliability primitives are **reused** from the existing
`stripe_webhook` module (the community-MCP webhook, a separate subsystem):
its `verify_signature` (stdlib HMAC-SHA256, Stripe's documented scheme) and
its TTL-bounded `_IdempotencyLRU` are generic Stripe machinery, so this module
imports them rather than re-implementing security-critical code. The two
endpoints stay independent (distinct idempotency caches, distinct stores);
consolidating onto a single Stripe endpoint is a later wiring/hardening step
(T-C9) — neither router is mounted in `app.py` yet.

Idempotency: Stripe assigns every event a unique ``evt_...`` id and may
re-deliver. A duplicate id is accepted with 200 but its side effect runs at
most once.
"""
from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from openhands.server.billing import config, tier_store
from openhands.server.billing.tiers import Status, Tier, normalize_tier
from openhands.server.billing.stripe_webhook import (
    SignatureVerificationError,
    _IdempotencyLRU,
    verify_signature,
)

logger = logging.getLogger(__name__)

tier_webhook_router = APIRouter(prefix='/api/billing', tags=['billing-webhook'])


# Independent idempotency cache for the tier webhook (sized from the same
# config knobs as the community webhook).
_idempotency = _IdempotencyLRU(
    max_entries=config.WEBHOOK_IDEMPOTENCY_MAX_ENTRIES,
    ttl_seconds=config.WEBHOOK_IDEMPOTENCY_TTL_SECONDS,
)


def _reset_idempotency_for_tests() -> None:
    """Hook tests use to clear the module-level LRU between cases."""
    _idempotency.clear()


# ─── Field extraction ────────────────────────────────────────────────────────


# Stripe subscription `status` → our coarse `Status`. Anything unrecognised is
# treated as active (a conservative default — a webhook can't silently demote
# a paying user on an unknown status string).
_STRIPE_STATUS_MAP: dict[str, Status] = {
    'active': Status.ACTIVE,
    'trialing': Status.ACTIVE,
    'incomplete': Status.ACTIVE,
    'past_due': Status.PAST_DUE,
    'unpaid': Status.PAST_DUE,
    'canceled': Status.CANCELED,
    'incomplete_expired': Status.CANCELED,
}


def _to_aware_dt(unix_ts: int | float | None) -> datetime | None:
    """Stripe period boundaries arrive as unix seconds; the store keeps
    timezone-aware UTC datetimes."""
    if unix_ts is None:
        return None
    try:
        return datetime.fromtimestamp(float(unix_ts), tz=timezone.utc)
    except (TypeError, ValueError, OSError, OverflowError):
        return None


def _extract_user_safe_id(obj: dict[str, Any]) -> str | None:
    """Pull the caller identity that checkout bound to the Stripe objects.

    Checkout sets ``client_reference_id`` + ``metadata.user_safe_id`` on the
    session and mirrors the metadata onto ``subscription_data`` (T-C3), so it
    rides every later ``customer.subscription.*`` event. Invoices carry it on
    ``subscription_details.metadata``.
    """
    meta = obj.get('metadata')
    if isinstance(meta, dict):
        uid = meta.get('user_safe_id')
        if isinstance(uid, str) and uid:
            return uid
    sub_details = obj.get('subscription_details')
    if isinstance(sub_details, dict):
        sd_meta = sub_details.get('metadata')
        if isinstance(sd_meta, dict):
            uid = sd_meta.get('user_safe_id')
            if isinstance(uid, str) and uid:
                return uid
    crid = obj.get('client_reference_id')
    if isinstance(crid, str) and crid:
        return crid
    return None


def _first_price_id(obj: dict[str, Any]) -> str | None:
    """The Price id off a subscription object's first line item, if present."""
    items = obj.get('items')
    if isinstance(items, dict):
        data = items.get('data')
        if isinstance(data, list) and data:
            first = data[0]
            if isinstance(first, dict):
                price = first.get('price')
                if isinstance(price, dict):
                    pid = price.get('id')
                    if isinstance(pid, str) and pid:
                        return pid
    return None


def _extract_tier(obj: dict[str, Any]) -> str | None:
    """Resolve the tier for an event object.

    Prefers the ``metadata.tier`` checkout stamped on the session +
    subscription (T-C3); falls back to reverse-mapping the subscription's
    Price id through `config.tier_for_price_id`. Returns ``None`` when neither
    yields a known tier (the handler then skips rather than guessing a plan).
    """
    meta = obj.get('metadata')
    if isinstance(meta, dict):
        raw = meta.get('tier')
        if isinstance(raw, str) and raw:
            try:
                return normalize_tier(raw).value
            except ValueError:
                logger.warning('billing: webhook metadata.tier=%r unknown', raw)
    price_id = _first_price_id(obj)
    if price_id:
        return config.tier_for_price_id(price_id)
    return None


def _map_status(stripe_status: Any) -> Status:
    if isinstance(stripe_status, str):
        return _STRIPE_STATUS_MAP.get(stripe_status, Status.ACTIVE)
    return Status.ACTIVE


# ─── Event handlers ──────────────────────────────────────────────────────────


def _handle_checkout_completed(obj: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(obj)
    if user_safe_id is None:
        logger.warning(
            'billing: checkout.session.completed without user_safe_id; ignored',
        )
        return
    tier = _extract_tier(obj)
    if tier is None:
        logger.warning(
            'billing: checkout.session.completed for user=%s without a '
            'resolvable tier; ignored', user_safe_id,
        )
        return
    subscription_id = obj.get('subscription')
    customer_id = obj.get('customer')
    period_end = _to_aware_dt(obj.get('current_period_end'))
    factory = tier_store.get_session_factory()
    with factory() as session:
        tier_store.set_tier(
            session,
            user_safe_id=user_safe_id,
            tier=tier,
            status=Status.ACTIVE.value,
            current_period_end=period_end,
            stripe_subscription_id=(
                subscription_id if isinstance(subscription_id, str) else None
            ),
            stripe_customer_id=(
                customer_id if isinstance(customer_id, str) else None
            ),
        )
    logger.info('billing: activated tier=%s for user=%s', tier, user_safe_id)


def _handle_subscription_updated(obj: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(obj)
    if user_safe_id is None:
        logger.warning(
            'billing: customer.subscription.updated without user_safe_id; ignored',
        )
        return
    status = _map_status(obj.get('status'))
    tier = _extract_tier(obj)
    # A subscription whose status has flipped to canceled means the plan is
    # gone → fall back to Free even if the line item still names a paid Price.
    if status is Status.CANCELED:
        tier = Tier.FREE.value
        period_end: datetime | None = None
    else:
        if tier is None:
            logger.warning(
                'billing: customer.subscription.updated for user=%s without a '
                'resolvable tier; ignored', user_safe_id,
            )
            return
        period_end = _to_aware_dt(obj.get('current_period_end'))
    subscription_id = obj.get('id')
    customer_id = obj.get('customer')
    factory = tier_store.get_session_factory()
    with factory() as session:
        tier_store.set_tier(
            session,
            user_safe_id=user_safe_id,
            tier=tier,
            status=status.value,
            current_period_end=period_end,
            stripe_subscription_id=(
                subscription_id if isinstance(subscription_id, str) else None
            ),
            stripe_customer_id=(
                customer_id if isinstance(customer_id, str) else None
            ),
        )
    logger.info(
        'billing: subscription.updated user=%s tier=%s status=%s',
        user_safe_id, tier, status.value,
    )


def _handle_subscription_deleted(obj: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(obj)
    if user_safe_id is None:
        logger.warning(
            'billing: customer.subscription.deleted without user_safe_id; ignored',
        )
        return
    customer_id = obj.get('customer')
    factory = tier_store.get_session_factory()
    with factory() as session:
        # Downgrade to Free, recording the cancellation in status. The Stripe
        # customer mapping is retained so a later repurchase reuses it.
        tier_store.set_tier(
            session,
            user_safe_id=user_safe_id,
            tier=Tier.FREE.value,
            status=Status.CANCELED.value,
            current_period_end=None,
            stripe_customer_id=(
                customer_id if isinstance(customer_id, str) else None
            ),
        )
    logger.info('billing: downgraded user=%s to Free (subscription deleted)',
                user_safe_id)


def _handle_invoice_payment_failed(obj: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(obj)
    if user_safe_id is None:
        logger.warning(
            'billing: invoice.payment_failed without user_safe_id; ignored',
        )
        return
    factory = tier_store.get_session_factory()
    with factory() as session:
        row = tier_store.get_tier_row(session, user_safe_id=user_safe_id)
        if row is None:
            # No paid plan on record (default Free) — nothing to mark past_due.
            logger.info(
                'billing: invoice.payment_failed for user=%s with no billing '
                'row; ignored', user_safe_id,
            )
            return
        current_period_end = row.get('current_period_end')
        tier_store.set_tier(
            session,
            user_safe_id=user_safe_id,
            tier=str(row['tier']),
            status=Status.PAST_DUE.value,
            current_period_end=(
                current_period_end
                if isinstance(current_period_end, datetime)
                else None
            ),
            stripe_customer_id=(
                row['stripe_customer_id']
                if isinstance(row.get('stripe_customer_id'), str)
                else None
            ),
            stripe_subscription_id=(
                row['stripe_subscription_id']
                if isinstance(row.get('stripe_subscription_id'), str)
                else None
            ),
        )
    logger.info('billing: marked user=%s past_due (invoice.payment_failed)',
                user_safe_id)


def dispatch_event(event: dict[str, Any]) -> None:
    """Side-effect dispatch for one already-verified Stripe event.

    Public so tests can drive it without re-running signature verification.
    Unknown event types are silently ignored (Stripe sends many; only the four
    subscribed in the dashboard mutate the tier store).
    """
    etype = event.get('type', '')
    obj = (event.get('data') or {}).get('object') or {}
    if not isinstance(obj, dict):
        return
    if etype == 'checkout.session.completed':
        _handle_checkout_completed(obj)
    elif etype == 'customer.subscription.updated':
        _handle_subscription_updated(obj)
    elif etype == 'customer.subscription.deleted':
        _handle_subscription_deleted(obj)
    elif etype == 'invoice.payment_failed':
        _handle_invoice_payment_failed(obj)
    else:
        logger.debug('billing: ignoring unhandled event type %r', etype)


# ─── Route ───────────────────────────────────────────────────────────────────


@tier_webhook_router.post('/webhook')
async def tier_webhook(request: Request) -> dict[str, str]:
    """Stripe webhook receiver for tier transitions (Commercial PRD §4 T-C4).

    Returns 200 on success or duplicate; 400 on signature / body failure.
    Stripe retries on any non-2xx, so genuine transient store errors surface
    as 500 (unhandled) and get re-delivered.
    """
    raw_body = await request.body()
    signature_header = request.headers.get('stripe-signature', '')
    secret = config.stripe_webhook_secret()
    try:
        verify_signature(
            payload=raw_body,
            signature_header=signature_header,
            secret=secret,
        )
    except SignatureVerificationError as exc:
        logger.warning('billing: tier webhook signature rejected: %s', exc)
        raise HTTPException(400, f'invalid signature: {exc}') from exc

    try:
        event = json.loads(raw_body.decode('utf-8'))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        logger.warning('billing: tier webhook body not valid JSON: %s', exc)
        raise HTTPException(400, 'invalid JSON body') from exc
    if not isinstance(event, dict):
        raise HTTPException(400, 'event payload must be a JSON object')

    event_id = event.get('id')
    if not isinstance(event_id, str) or not event_id:
        raise HTTPException(400, 'missing event id')

    if not _idempotency.check_and_mark(event_id):
        logger.info('billing: duplicate tier event %s ignored', event_id)
        return {'status': 'duplicate', 'event_id': event_id}

    await asyncio.to_thread(dispatch_event, event)
    return {'status': 'ok', 'event_id': event_id}


__all__ = [
    'dispatch_event',
    'tier_webhook',
    'tier_webhook_router',
]
