"""Idempotent PocketHands→Sentinel sync orchestrator.

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.5 (task P1.5). This is the seam that
pushes a user's chosen Sentinel-review ``LlmProfile`` into Sentinel and records
the outcome on the user's settings so the Flutter chip (PRD §7.2) can render
🟢/🟠/🔴. The end-to-end flow it drives (PRD §3.1):

  1. Read the user's settings → the selected ``default_sentinel_review_profile``.
  2. Resolve that profile name → ``{ model, base_url, api_key }``.
  3. Mint a Sentinel-audience JWT for the user (:func:`..jwt.mint_sentinel_jwt`).
  4. ``POST /v1/me/providers``  — upsert the provider (idempotent, see below).
  5. ``PUT  /v1/me/settings``   — set the user's default model name.
  6. Write the ``sentinel_sync`` status record onto the user's settings.

Why ``sync_user`` is idempotent (PRD G2)
----------------------------------------
The provider POST is an UPSERT keyed by ``name`` (``pockethands:<profile>``)
with ``setAsUserDefault=True`` — re-pushing the SAME profile lands the same
provider row and the same default on Sentinel's side, so a repeat ``sync_user``
is a no-op end-state. The orchestrator therefore needs NO local change-detection
of its own (``hooks.py`` (P1.6) handles the "did the selection actually change"
gate before it ever calls here); ``sync_user`` always pushes and lets Sentinel
dedupe. This keeps the service stateless and safe to call from the on-change
hook, the admin escape-hatch (PRD §5.7), or a retry.

Failure handling (acceptance U5)
--------------------------------
``sync_user`` wraps the network steps in a try/except: ANY exception (a 4xx/5xx
from :class:`..client.SentinelClient`, a missing signing key from
:class:`..jwt.SentinelJwtKeyUnavailable`, etc.) is caught, logged, and turned
into ``SentinelSyncStatus(ok=False, error=…)``. The status write
(``settings_repo.merge``) then runs UNCONDITIONALLY — outside the try/except —
so a failed sync STILL records the failure on the chip (U5: "if PUT-step fails,
status write still records the failure and order is preserved"). The provider
POST happens strictly before the settings PUT, and the success-status (carrying
``sentinel_provider_id``) is only constructed once both network calls returned.

Dependency injection / duck typing
-----------------------------------
PRD §5.5 idealises the ctor types as ``SettingsRepo`` / ``LlmProfilesRepo``
imported from ``..settings.repo`` / ``..llm_profiles.repo``. Those overlay
modules do NOT exist yet — they are upstream OpenHands repos this service is
handed at wiring time (``app_server/app.py``, P1.8). To stay importable on a
bare host (and under the unit tests, which inject fakes) this module does NOT
hard-import those classes; the ctor args are typed against the minimal
:class:`SettingsRepoProtocol` / :class:`ProfilesRepoProtocol` structural
contracts declared below — exactly the async methods PRD §5.5 calls. Anything
satisfying those protocols (the real repos, or test fakes) works.

``SentinelSyncStatus`` is imported from the sibling overlay schema
(``..settings.schema``, P1.1) which requires pydantic — so this module, like
its siblings, runs in the OpenHands container. Tests guard the import with
``pytest.importorskip``.
"""

from __future__ import annotations

import logging
from datetime import datetime, timezone
from typing import Any, Optional, Protocol

from ..settings.schema import SentinelSyncStatus
from .client import SentinelClient
from .jwt import mint_sentinel_jwt
from .models import CreateProviderBody, UpdateUserSettingsBody

log = logging.getLogger(__name__)

#: Prefix for the Sentinel-side provider name so PocketHands-managed rows are
#: distinguishable from any the user created directly in Sentinel (PRD §5.5).
PROVIDER_NAME_PREFIX = "pockethands:"

#: Max chars of an error message persisted on the chip (PRD §5.5 ``str(e)[:500]``).
_ERROR_MAX_CHARS = 500


def _utcnow() -> datetime:
    """Timezone-aware UTC now.

    PRD §5.5 writes ``datetime.utcnow()`` (naive + deprecated on py3.12+); this
    overlay's own convention is timezone-aware UTC (``push/fcm_client.py``,
    ``push/routes.py`` both define ``_utcnow() -> datetime.now(timezone.utc)``),
    so we mirror that. ``SentinelSyncStatus.last_at`` is a plain ``datetime``
    field and accepts either, so the chip semantics are unchanged.
    """
    return datetime.now(timezone.utc)


class SettingsRepoProtocol(Protocol):
    """The slice of the per-user settings repo this service needs (PRD §5.5).

    ``get`` returns the user's settings object exposing
    ``default_sentinel_review_profile``; ``merge`` does a diff-aware write of the
    given patch (here always ``{"sentinel_sync": <status>}``).
    """

    async def get(self, user_id: str) -> Any:  # pragma: no cover - structural
        ...

    async def merge(self, user_id: str, patch: dict) -> Any:  # pragma: no cover
        ...


class ProfilesRepoProtocol(Protocol):
    """The slice of the LlmProfiles repo this service needs (PRD §5.5).

    ``get`` returns the named profile exposing ``name`` / ``base_url`` /
    ``api_key`` / ``model``, or ``None`` when the user has no such profile.
    """

    async def get(
        self, user_id: str, profile_name: str
    ) -> Optional[Any]:  # pragma: no cover - structural
        ...


class SentinelSyncService:
    """Push a user's selected Sentinel-review profile to Sentinel (PRD §5.5)."""

    def __init__(
        self,
        settings_repo: SettingsRepoProtocol,
        profiles_repo: ProfilesRepoProtocol,
        client: SentinelClient,
    ) -> None:
        self.settings_repo = settings_repo
        self.profiles_repo = profiles_repo
        self.client = client

    async def sync_user(self, user_id: str, login: str) -> SentinelSyncStatus:
        """Push the user's selected Sentinel-review profile to Sentinel.

        Idempotent and exception-safe: any failure in the network steps is
        caught and recorded as ``ok=False``; the status is then written to the
        user's settings UNCONDITIONALLY so the chip always reflects the latest
        attempt (acceptance U5).
        """
        try:
            status = await self._do_sync(user_id, login)
        except Exception as exc:  # noqa: BLE001 - record-and-surface, never raise
            log.exception("sentinel sync failed for user=%s", user_id)
            status = SentinelSyncStatus(
                ok=False,
                last_at=_utcnow(),
                error=str(exc)[:_ERROR_MAX_CHARS],
            )
        # Always persist the outcome (success OR failure) — outside the try so a
        # failed sync still records the failure on the chip (U5).
        await self.settings_repo.merge(user_id, {"sentinel_sync": status})
        return status

    async def _do_sync(self, user_id: str, login: str) -> SentinelSyncStatus:
        """Perform the actual push. Raises on any HTTP / key error (caught above).

        Order is fixed (acceptance U5): resolve profile → POST provider →
        PUT settings → build success status. If the PUT raises, the success
        status is never constructed and the caller records the failure.
        """
        settings = await self.settings_repo.get(user_id)
        profile_name = settings.default_sentinel_review_profile
        if not profile_name:
            # Nothing selected — Sentinel falls back to the operator default
            # (PRD §3.3). No HTTP, clean status (acceptance U3).
            return SentinelSyncStatus(ok=True, last_at=_utcnow())

        profile = await self.profiles_repo.get(user_id, profile_name)
        if profile is None:
            # Selection points at a profile the user deleted/renamed (PRD §7.2
            # 🔴 state, acceptance U4). Surface the cause; no HTTP.
            return SentinelSyncStatus(
                ok=False,
                last_at=_utcnow(),
                error=f"profile_not_found:{profile_name}",
            )

        jwt = mint_sentinel_jwt(user_id, login)
        provider = await self.client.upsert_me_provider(
            jwt,
            CreateProviderBody(
                name=f"{PROVIDER_NAME_PREFIX}{profile.name}",
                base_url=profile.base_url,
                api_token=profile.api_key,
                kind="openai_compatible",
                models=[{"name": profile.model}],
                set_as_user_default=True,
            ),
        )
        await self.client.put_me_settings(
            jwt,
            UpdateUserSettingsBody(default_model_name=profile.model),
        )
        return SentinelSyncStatus(
            ok=True,
            last_at=_utcnow(),
            sentinel_provider_id=provider.id,
        )


__all__ = [
    "PROVIDER_NAME_PREFIX",
    "SettingsRepoProtocol",
    "ProfilesRepoProtocol",
    "SentinelSyncService",
]
