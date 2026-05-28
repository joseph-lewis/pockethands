"""Stripe webhook handler — POST /api/v1/billing/stripe-webhook (PRD §9.3).

Verifies the `Stripe-Signature` header with stdlib HMAC-SHA256 (no
dependency on the `stripe` library — production code reads keys from
env vars and we trust Stripe's documented signing scheme directly).

Dispatches `checkout.session.completed`,
`customer.subscription.updated`, and `customer.subscription.deleted`
events into the local entitlement table. `invoice.payment_failed` is
log-only — Stripe handles retry + dunning emails on its side.

Idempotency: every Stripe event has a unique `id` (`evt_...`). We keep a
small in-memory LRU keyed by event id + receipt timestamp. Duplicate
deliveries (Stripe occasionally re-sends) are accepted with 200 but the
side effect runs at most once.
"""
from __future__ import annotations

import asyncio
import hmac
import json
import logging
import time
from collections import OrderedDict
from datetime import datetime, timezone
from hashlib import sha256
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from openhands.server.billing import storage
from openhands.server.billing.config import (
    WEBHOOK_IDEMPOTENCY_MAX_ENTRIES,
    WEBHOOK_IDEMPOTENCY_TTL_SECONDS,
    WEBHOOK_TOLERANCE_SECONDS,
    stripe_webhook_secret,
)
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_STRIPE,
)

logger = logging.getLogger(__name__)

stripe_router = APIRouter(prefix='/api/v1/billing', tags=['billing'])


# ─── Idempotency LRU ─────────────────────────────────────────────────────────


class _IdempotencyLRU:
    """Tiny insertion-ordered LRU with TTL eviction.

    Stripe events have unique IDs (`evt_...`); we record each one with the
    time it was first accepted so we can both bound memory and time-out
    after the TTL.
    """

    def __init__(self, *, max_entries: int, ttl_seconds: float) -> None:
        self._max = max_entries
        self._ttl = ttl_seconds
        self._seen: OrderedDict[str, float] = OrderedDict()

    def _evict_expired(self, now: float) -> None:
        cutoff = now - self._ttl
        while self._seen:
            oldest_key = next(iter(self._seen))
            if self._seen[oldest_key] < cutoff:
                self._seen.popitem(last=False)
            else:
                break

    def check_and_mark(self, event_id: str, *, now: float | None = None) -> bool:
        """Return True if `event_id` is new (and record it); False if duplicate.

        Side effect: registers `event_id` so a subsequent call returns False.
        """
        ts = now if now is not None else time.time()
        self._evict_expired(ts)
        if event_id in self._seen:
            # Re-mark as recently seen so subsequent expiry-eviction passes
            # don't drop hot entries.
            self._seen.move_to_end(event_id)
            self._seen[event_id] = ts
            return False
        self._seen[event_id] = ts
        if len(self._seen) > self._max:
            self._seen.popitem(last=False)
        return True

    def clear(self) -> None:
        self._seen.clear()


_idempotency = _IdempotencyLRU(
    max_entries=WEBHOOK_IDEMPOTENCY_MAX_ENTRIES,
    ttl_seconds=WEBHOOK_IDEMPOTENCY_TTL_SECONDS,
)


def _reset_idempotency_for_tests() -> None:
    """Hook tests use to clear the module-level LRU between cases."""
    _idempotency.clear()


# ─── Signature verification (stdlib HMAC, matches Stripe's documented scheme) ──


def _parse_signature_header(header: str) -> dict[str, list[str]]:
    """Parse `t=1234,v1=abc,v1=def,v0=...` into a dict of lists.

    Multiple `v1` values are possible during a Stripe secret-rotation
    window; we accept the message if ANY of them matches our computed digest.
    """
    parts: dict[str, list[str]] = {}
    for chunk in header.split(','):
        if '=' not in chunk:
            continue
        key, _, value = chunk.partition('=')
        parts.setdefault(key.strip(), []).append(value.strip())
    return parts


def verify_signature(
    *,
    payload: bytes,
    signature_header: str,
    secret: str,
    tolerance_seconds: int = WEBHOOK_TOLERANCE_SECONDS,
    now: float | None = None,
) -> None:
    """Raise `SignatureVerificationError` if `signature_header` does NOT
    authenticate `payload` against `secret`.

    Implements Stripe's documented scheme: HMAC-SHA256 over
    `f"{t}.{payload}"` (t is the unix timestamp from the header). The
    `v1` digest list is checked with `hmac.compare_digest` (constant-time).
    The timestamp is required to be within `tolerance_seconds` of `now`
    so replayed payloads from cold storage can't be re-injected.

    `secret` must be non-empty. Production reads it from the
    `STRIPE_WEBHOOK_SECRET` env var; if that var is unset the handler
    rejects every event (a misconfigured deploy can't accidentally
    accept webhooks).
    """
    if not secret:
        raise SignatureVerificationError('webhook secret not configured')
    if not signature_header:
        raise SignatureVerificationError('missing Stripe-Signature header')

    parts = _parse_signature_header(signature_header)
    timestamps = parts.get('t', [])
    v1_digests = parts.get('v1', [])
    if not timestamps or not v1_digests:
        raise SignatureVerificationError(
            'malformed Stripe-Signature: missing t= or v1=',
        )
    try:
        t_int = int(timestamps[0])
    except ValueError as exc:
        raise SignatureVerificationError('non-integer t= timestamp') from exc

    current = now if now is not None else time.time()
    if abs(current - t_int) > tolerance_seconds:
        raise SignatureVerificationError('timestamp outside tolerance window')

    signed_payload = f'{t_int}.'.encode('utf-8') + payload
    expected = hmac.new(secret.encode('utf-8'), signed_payload, sha256).hexdigest()
    for candidate in v1_digests:
        if hmac.compare_digest(expected, candidate):
            return
    raise SignatureVerificationError('no v1 signature matched')


class SignatureVerificationError(Exception):
    """Raised when `verify_signature` rejects a payload."""


# ─── Event dispatch ──────────────────────────────────────────────────────────


def _to_aware_dt(unix_ts: int | float | None) -> datetime | None:
    """Stripe period boundaries arrive as unix seconds; storage stores
    timezone-aware UTC datetimes."""
    if unix_ts is None:
        return None
    return datetime.fromtimestamp(float(unix_ts), tz=timezone.utc)


def _extract_user_safe_id(obj: dict[str, Any]) -> str | None:
    """Pull `user_safe_id` from the event object's `metadata.user_safe_id`
    OR `client_reference_id` (PRD §7.4 — the landing page passes it via
    Checkout's `client_reference_id`)."""
    meta = obj.get('metadata') or {}
    user_id = meta.get('user_safe_id') if isinstance(meta, dict) else None
    if isinstance(user_id, str) and user_id:
        return user_id
    crid = obj.get('client_reference_id')
    if isinstance(crid, str) and crid:
        return crid
    return None


def _handle_checkout_session_completed(event_object: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(event_object)
    if user_safe_id is None:
        logger.warning(
            'billing: checkout.session.completed without user_safe_id; '
            'event ignored',
        )
        return
    subscription_id = event_object.get('subscription')
    customer_id = event_object.get('customer')
    # current_period_end may live on the session OR be filled later via
    # subscription.updated. Best-effort grab from any of three shapes.
    period_end = (
        event_object.get('current_period_end')
        or (event_object.get('subscription_details') or {}).get('current_period_end')
        or (event_object.get('lines') or {}).get('current_period_end')
    )
    factory = storage.get_session_factory()
    with factory() as session:
        storage.upsert_entitlement(
            session,
            user_safe_id=user_safe_id,
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=_to_aware_dt(period_end),
            stripe_subscription_id=(
                subscription_id if isinstance(subscription_id, str) else None
            ),
            stripe_customer_id=(
                customer_id if isinstance(customer_id, str) else None
            ),
        )
    logger.info(
        'billing: granted community_submit to user=%s via stripe checkout',
        user_safe_id,
    )


def _handle_subscription_updated(event_object: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(event_object)
    if user_safe_id is None:
        logger.warning(
            'billing: customer.subscription.updated without user_safe_id; '
            'event ignored',
        )
        return
    period_end = event_object.get('current_period_end')
    subscription_id = event_object.get('id')
    customer_id = event_object.get('customer')
    factory = storage.get_session_factory()
    with factory() as session:
        storage.upsert_entitlement(
            session,
            user_safe_id=user_safe_id,
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=_to_aware_dt(period_end),
            stripe_subscription_id=(
                subscription_id if isinstance(subscription_id, str) else None
            ),
            stripe_customer_id=(
                customer_id if isinstance(customer_id, str) else None
            ),
        )
    logger.info(
        'billing: refreshed community_submit for user=%s (period_end=%s)',
        user_safe_id, period_end,
    )


def _handle_subscription_deleted(event_object: dict[str, Any]) -> None:
    user_safe_id = _extract_user_safe_id(event_object)
    if user_safe_id is None:
        logger.warning(
            'billing: customer.subscription.deleted without user_safe_id; '
            'event ignored',
        )
        return
    factory = storage.get_session_factory()
    with factory() as session:
        storage.revoke_entitlement(
            session,
            user_safe_id=user_safe_id,
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    logger.info(
        'billing: revoked community_submit for user=%s (subscription deleted)',
        user_safe_id,
    )


def dispatch_event(event: dict[str, Any]) -> None:
    """Side-effect dispatch for one already-verified Stripe event payload.

    Public so tests can drive it without re-running signature verification.
    Unknown event types are silently ignored (Stripe sends many; we
    subscribe to specific ones in the dashboard).
    """
    etype = event.get('type', '')
    obj = (event.get('data') or {}).get('object') or {}
    if etype == 'checkout.session.completed':
        _handle_checkout_session_completed(obj)
    elif etype == 'customer.subscription.updated':
        _handle_subscription_updated(obj)
    elif etype == 'customer.subscription.deleted':
        _handle_subscription_deleted(obj)
    elif etype == 'invoice.payment_failed':
        # Log only — Stripe handles retry + dunning. The next subscription
        # event will refresh / revoke as appropriate.
        logger.info('billing: invoice.payment_failed received (no-op)')
    else:
        logger.debug('billing: ignoring unhandled event type %r', etype)


# ─── Route ───────────────────────────────────────────────────────────────────


@stripe_router.post('/stripe-webhook')
async def stripe_webhook(request: Request) -> dict[str, str]:
    """Stripe webhook receiver (PRD §9.3).

    Returns 200 on success or duplicate; 400 on signature failure; 500
    only on truly unexpected errors (Stripe will retry).
    """
    raw_body = await request.body()
    signature_header = request.headers.get('stripe-signature', '')
    secret = stripe_webhook_secret()
    try:
        verify_signature(
            payload=raw_body,
            signature_header=signature_header,
            secret=secret,
        )
    except SignatureVerificationError as exc:
        logger.warning('billing: webhook signature rejected: %s', exc)
        raise HTTPException(400, f'invalid signature: {exc}') from exc

    try:
        event = json.loads(raw_body.decode('utf-8'))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        logger.warning('billing: webhook body not valid JSON: %s', exc)
        raise HTTPException(400, 'invalid JSON body') from exc

    event_id = event.get('id')
    if not isinstance(event_id, str) or not event_id:
        raise HTTPException(400, 'missing event id')

    if not _idempotency.check_and_mark(event_id):
        # Already processed — Stripe occasionally re-delivers. Return 200
        # so it stops retrying.
        logger.info('billing: duplicate event %s ignored', event_id)
        return {'status': 'duplicate', 'event_id': event_id}

    await asyncio.to_thread(dispatch_event, event)
    return {'status': 'ok', 'event_id': event_id}


__all__ = [
    'SignatureVerificationError',
    'dispatch_event',
    'stripe_router',
    'stripe_webhook',
    'verify_signature',
]
