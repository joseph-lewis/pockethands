"""Thin async HTTP client for the PocketHands→Sentinel sync calls.

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.4 (task P1.4). Wraps the two Sentinel
``/v1/me/*`` routes the sync service drives:

  * ``upsert_me_provider``  → ``POST <base>/v1/me/providers``  (PRD §3.1 step 3)
  * ``put_me_settings``     → ``PUT  <base>/v1/me/settings``   (PRD §3.1 step 4)

Both authenticate as the user via ``Authorization: Bearer <jwt>`` where the JWT
is minted by :func:`..jwt.mint_sentinel_jwt` (P1.3) — the client itself never
mints; ``service.py`` (P1.5) passes the token in. Both call
``raise_for_status()`` so any 4xx/5xx surfaces as an ``httpx.HTTPStatusError``
the sync service catches and records on the user's ``sentinel_sync`` chip
(PRD §5.5); only 2xx returns. ``upsert_me_provider`` parses the body into a
:class:`ProviderResponse` (service.py reads ``.id``); ``put_me_settings``
returns ``None``.

Why a per-call ``async with httpx.AsyncClient(...)`` (PRD §5.4 verbatim): the
sync path is low-frequency (on settings/profile change + admin trigger), so a
short-lived client per call keeps the seam simple and leak-free rather than
managing a long-lived pooled client. ``DEFAULT_TIMEOUT`` bounds both connect
and read so a wedged Sentinel never hangs the sync task.

Testability seam: ``transport`` is an optional keyword-only ctor arg. When
``None`` (production) httpx builds its default transport; the U2 unit test
injects an ``httpx.MockTransport`` so the bearer header, target URL, request
body, and 2xx/4xx/5xx handling are all asserted without a live Sentinel. The
positional signature ``SentinelClient(base_url, timeout)`` stays exactly as
PRD §5.4 specifies, so ``service.py`` constructs it unchanged.

httpx + pydantic (via ``.models``) run in the OpenHands container; the test
guards both imports with ``pytest.importorskip``.
"""

from __future__ import annotations

import os
from typing import Optional

import httpx

from .models import CreateProviderBody, ProviderResponse, UpdateUserSettingsBody

#: Bounds the whole call: 10s overall, 5s to connect (PRD §5.4). Keeps a wedged
#: Sentinel from stalling the fire-and-forget sync task indefinitely.
DEFAULT_TIMEOUT = httpx.Timeout(10.0, connect=5.0)


class SentinelClient:
    """Async client over Sentinel's per-user (``/v1/me/*``) routes (PRD §5.4)."""

    def __init__(
        self,
        base_url: Optional[str] = None,
        timeout: httpx.Timeout = DEFAULT_TIMEOUT,
        *,
        transport: Optional[httpx.BaseTransport] = None,
    ) -> None:
        """Args:

        base_url: Sentinel root, e.g. ``https://sentinel.jeltechsolutions.com``.
            Falls back to the ``SENTINEL_BASE_URL`` env var (PRD §6.2) when not
            passed; a trailing slash is stripped so route joins never double up.
        timeout: Per-call httpx timeout. Defaults to :data:`DEFAULT_TIMEOUT`.
        transport: Optional httpx transport for tests (``httpx.MockTransport``);
            ``None`` uses httpx's default in production.
        """
        self.base_url = (base_url or os.environ["SENTINEL_BASE_URL"]).rstrip("/")
        self.timeout = timeout
        self._transport = transport

    async def upsert_me_provider(
        self,
        jwt: str,
        body: CreateProviderBody,
    ) -> ProviderResponse:
        """POST the user's provider to Sentinel; return the created/updated row.

        Raises ``httpx.HTTPStatusError`` on any non-2xx (4xx/5xx). On 2xx the
        JSON body is parsed into a :class:`ProviderResponse` (service.py reads
        ``.id`` → ``sentinel_provider_id``).
        """
        async with httpx.AsyncClient(
            timeout=self.timeout, transport=self._transport
        ) as client:
            response = await client.post(
                f"{self.base_url}/v1/me/providers",
                headers={"Authorization": f"Bearer {jwt}"},
                json=body.model_dump(by_alias=True),
            )
            response.raise_for_status()
            return ProviderResponse.model_validate(response.json())

    async def put_me_settings(
        self,
        jwt: str,
        body: UpdateUserSettingsBody,
    ) -> None:
        """PUT the user's default model name to Sentinel.

        Raises ``httpx.HTTPStatusError`` on any non-2xx; returns ``None`` on 2xx.
        """
        async with httpx.AsyncClient(
            timeout=self.timeout, transport=self._transport
        ) as client:
            response = await client.put(
                f"{self.base_url}/v1/me/settings",
                headers={"Authorization": f"Bearer {jwt}"},
                json=body.model_dump(by_alias=True),
            )
            response.raise_for_status()


__all__ = ["DEFAULT_TIMEOUT", "SentinelClient"]
