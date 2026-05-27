"""Settings-/profile-update hooks that trigger a Sentinel sync (PRD §5.6).

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.6 (task P1.6). These hooks are the
change-detection gate that sits in front of :class:`..service.SentinelSyncService`
— they decide *whether* a sync is worth firing, then fire it fire-and-forget so
the PocketHands UI never blocks on the Sentinel round-trip (PRD G2: "Sync
failures don't block the PocketHands UI").

Two seams (registered in ``app_server/app.py`` via the existing hook registry,
task P1.8):

``on_settings_updated`` — invoked after ``SettingsRepo.update_settings()``. It
receives the ``old`` / ``new`` settings dicts and fires a sync ONLY when the
``default_sentinel_review_profile`` selection actually changed (acceptance U6).
Re-saving unrelated settings, or re-saving the same pick, is a no-op here — no
HTTP, no wasted Sentinel call.

``on_profile_updated`` — invoked after ``LlmProfilesRepo.update()``. Editing a
profile's model/base_url/key can change what Sentinel *should* be using, but
only if that profile is the one currently linked as the Sentinel-review default.
So this hook reads the user's settings and fires a sync ONLY when the edited
``profile_name`` equals ``default_sentinel_review_profile`` (acceptance U7);
editing any other profile is skipped.

Why fire-and-forget (and why we still hold a task reference)
------------------------------------------------------------
The sync is launched with :func:`asyncio.create_task` so the caller (the
settings-update request handler) returns immediately — the chip surfaces the
eventual result (PRD §7.2), the request does not wait on it. ``sync_user`` is
already exception-safe (it records ``ok=False`` rather than raising), but we
still wrap it in :meth:`_safe_sync` as defense in depth so a bug in the sync
path can never crash the loop with an unobserved-task exception. We retain each
task in ``_pending`` (clearing it on completion) because the event loop only
keeps a *weak* reference to bare tasks — without a strong ref a sync could be
garbage-collected mid-flight before it runs. This also makes the spawn
observable to the unit tests (they await the pending set deterministically).
"""

from __future__ import annotations

import asyncio
import logging
from typing import Set

from .service import SentinelSyncService

log = logging.getLogger(__name__)

#: The single settings key whose change should trigger a Sentinel sync (PRD §5.6).
_LINKED_SETTING_KEY = "default_sentinel_review_profile"


class SentinelSyncHooks:
    """Change-detection gate in front of :class:`SentinelSyncService` (PRD §5.6)."""

    def __init__(self, service: SentinelSyncService) -> None:
        self.service = service
        # Strong refs to in-flight fire-and-forget syncs so the event loop's weak
        # bookkeeping can't GC a task before it runs (see module docstring).
        self._pending: Set["asyncio.Task[None]"] = set()

    async def on_settings_updated(
        self,
        user_id: str,
        login: str,
        old: dict,
        new: dict,
    ) -> None:
        """Fire a sync iff the Sentinel-review selection changed (U6).

        Triggered after ``SettingsRepo.update_settings()``. ``old``/``new`` are
        the pre-/post-update settings dicts; we compare ONLY the linked key so
        unrelated settings edits don't trigger needless Sentinel calls.
        """
        if old.get(_LINKED_SETTING_KEY) == new.get(_LINKED_SETTING_KEY):
            return  # selection unchanged — nothing to push (U6 skip)
        # Fire-and-forget; the UI doesn't block on the sync result (PRD G2).
        self._spawn_sync(user_id, login)

    async def on_profile_updated(
        self,
        user_id: str,
        login: str,
        profile_name: str,
    ) -> None:
        """Fire a sync iff the edited profile is the linked one (U7).

        Triggered after ``LlmProfilesRepo.update()``. Editing a profile only
        matters to Sentinel when it's the profile currently selected as the
        Sentinel-review default; any other profile edit is skipped.
        """
        settings = await self.service.settings_repo.get(user_id)
        if getattr(settings, _LINKED_SETTING_KEY, None) != profile_name:
            return  # edited a profile that isn't linked — skip (U7)
        self._spawn_sync(user_id, login)

    def _spawn_sync(self, user_id: str, login: str) -> "asyncio.Task[None]":
        """Launch :meth:`_safe_sync` as a tracked fire-and-forget task."""
        task = asyncio.create_task(self._safe_sync(user_id, login))
        self._pending.add(task)
        task.add_done_callback(self._pending.discard)
        return task

    async def _safe_sync(self, user_id: str, login: str) -> None:
        """Run the sync, swallowing any unexpected error (defense in depth)."""
        try:
            await self.service.sync_user(user_id, login)
        except Exception:  # noqa: BLE001 - background task must never crash the loop
            log.exception("background sentinel sync raised for user=%s", user_id)


__all__ = ["SentinelSyncHooks"]
