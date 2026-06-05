"""Minimal Stripe REST client for Checkout + Customer Portal sessions (T-C3).

Like `stripe_webhook.py`, this deliberately does NOT depend on the `stripe`
library — we talk Stripe's documented REST API directly over `httpx` (already
a server dependency) to keep the dependency surface small. Only two calls are
needed for the purchase + manage flow:

  * ``POST /v1/checkout/sessions``       → hosted purchase page
  * ``POST /v1/billing_portal/sessions`` → hosted manage/cancel page

Both return JSON whose ``url`` the app opens in a browser. The secret key is
sent as a Bearer token and is NEVER logged or returned to the caller
(PRD §5 rule 2 — secrets are env-only and must not leak).

The client is obtained via `get_stripe_client()` so the routes can be tested
with a fake (the route module monkeypatches the factory) and no real network
call ever runs in unit tests (PRD §7 — mocked Stripe client, no live network).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Mapping

import httpx

from openhands.server.billing import config

# Stripe's API root. Overridable per-client only so tests could point at a
# local stub if they ever exercised the real `_post` path (they don't —
# `get_stripe_client` is monkeypatched to a fake instead).
STRIPE_API_BASE = 'https://api.stripe.com'

# Default per-request timeout. Session creation is a single quick round-trip;
# 20s is generous and bounds a hung Stripe call so the event loop thread frees.
_DEFAULT_TIMEOUT_SECONDS = 20.0


class StripeClientError(Exception):
    """Raised when a Stripe API call cannot be made or returns a non-2xx.

    The message deliberately never includes the secret key or the raw
    Authorization header — only the path + status code + Stripe's own error
    message (which is safe to surface).
    """


@dataclass(frozen=True)
class CheckoutSession:
    """The subset of a Stripe Checkout Session the app needs."""

    id: str
    url: str


@dataclass(frozen=True)
class PortalSession:
    """The subset of a Stripe Customer Portal Session the app needs."""

    id: str
    url: str


class StripeClient:
    """Thin async wrapper over the two Stripe endpoints T-C3 needs."""

    def __init__(
        self,
        *,
        secret_key: str,
        api_base: str = STRIPE_API_BASE,
        timeout_seconds: float = _DEFAULT_TIMEOUT_SECONDS,
    ) -> None:
        if not secret_key:
            # A misconfigured deploy must not silently build a keyless client.
            raise StripeClientError('Stripe secret key not configured')
        self._secret_key = secret_key
        self._api_base = api_base.rstrip('/')
        self._timeout_seconds = timeout_seconds

    async def _post(self, path: str, form: Mapping[str, str]) -> dict[str, object]:
        headers = {'Authorization': f'Bearer {self._secret_key}'}
        try:
            async with httpx.AsyncClient(timeout=self._timeout_seconds) as client:
                resp = await client.post(
                    f'{self._api_base}{path}',
                    data=dict(form),
                    headers=headers,
                )
        except httpx.HTTPError as exc:
            # Network-layer failure — never echoes the key (exc is a transport
            # error, not the request body).
            raise StripeClientError(f'Stripe {path} request failed') from exc

        if resp.status_code // 100 != 2:
            detail = ''
            try:
                err = resp.json().get('error') or {}
                if isinstance(err, dict):
                    detail = str(err.get('message') or '')
            except ValueError:
                pass
            raise StripeClientError(
                f'Stripe {path} returned {resp.status_code}'
                + (f': {detail}' if detail else '')
            )
        body = resp.json()
        return body if isinstance(body, dict) else {}

    async def create_checkout_session(
        self,
        *,
        price_id: str,
        success_url: str,
        cancel_url: str,
        client_reference_id: str,
        customer_id: str | None = None,
        metadata: Mapping[str, str] | None = None,
    ) -> CheckoutSession:
        """Create a subscription Checkout Session for ``price_id``.

        ``client_reference_id`` + ``metadata['user_safe_id']`` carry the
        caller's identity so the webhook (T-C4) can map the resulting Stripe
        customer back to ``github:<id>``. Metadata is mirrored onto
        ``subscription_data`` so later ``customer.subscription.*`` events also
        carry it. ``customer_id`` is passed when the user already has a Stripe
        customer (repeat purchase) so a duplicate customer isn't created.
        """
        form: dict[str, str] = {
            'mode': 'subscription',
            'line_items[0][price]': price_id,
            'line_items[0][quantity]': '1',
            'success_url': success_url,
            'cancel_url': cancel_url,
            'client_reference_id': client_reference_id,
        }
        if customer_id:
            form['customer'] = customer_id
        for key, value in (metadata or {}).items():
            form[f'metadata[{key}]'] = value
            form[f'subscription_data[metadata][{key}]'] = value
        data = await self._post('/v1/checkout/sessions', form)
        return CheckoutSession(
            id=str(data.get('id', '')),
            url=str(data.get('url', '')),
        )

    async def create_portal_session(
        self,
        *,
        customer_id: str,
        return_url: str,
    ) -> PortalSession:
        """Create a Customer Portal session for an existing Stripe customer."""
        form = {'customer': customer_id, 'return_url': return_url}
        data = await self._post('/v1/billing_portal/sessions', form)
        return PortalSession(
            id=str(data.get('id', '')),
            url=str(data.get('url', '')),
        )


def get_stripe_client() -> StripeClient:
    """Build a client from the env-configured secret key.

    Raises `StripeClientError` when `STRIPE_SECRET_KEY` is unset so the route
    can map that to a 503 (billing not configured) without a real Stripe
    account ever being required to deploy.
    """
    return StripeClient(secret_key=config.stripe_secret_key())


__all__ = [
    'CheckoutSession',
    'PortalSession',
    'STRIPE_API_BASE',
    'StripeClient',
    'StripeClientError',
    'get_stripe_client',
]
