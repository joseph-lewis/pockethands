"""Tests for sentinel_sync.hooks.SentinelSyncHooks (PRD §5.6, §8.1; task P1.6).

Acceptance (verbatim from the tracker line P1.6):
    U6 (skips when field unchanged, fires async sync when it changes),
    U7 (skips when edited profile isn't the linked one).

The hooks are the change-detection gate in front of ``SentinelSyncService``: they
decide whether a sync is worth firing, then launch it fire-and-forget. These
tests inject a fake service that RECORDS calls to ``sync_user`` (and exposes the
``settings_repo`` the profile-hook reads), so we assert the gating logic and the
fire-and-forget spawn without a live Sentinel.

The sync is launched via ``asyncio.create_task``; the hook tracks each in-flight
task in ``hooks._pending``. The tests drive everything inside a single
``asyncio.run`` event loop and then ``await`` the pending set so the assertions
are deterministic (no ``sleep``-and-hope). A skip path leaves ``_pending`` empty,
so awaiting it is a clean no-op.

Importing the hooks transitively imports the service → pydantic
(``settings.schema`` + ``models``), httpx (``client``), and PyJWT (``jwt``); on a
bare host without any of them this module SKIPS cleanly at collection.

    python3 -m pytest tests/sentinel_sync/test_hooks.py
"""

from __future__ import annotations

import asyncio
import types
from typing import Any, Optional

import pytest

pytest.importorskip("pydantic")  # backs SentinelSyncStatus + the wire models
pytest.importorskip("httpx")  # imported by client.py at module load
pytest.importorskip("jwt")  # PyJWT, imported by jwt.py at module load

from openhands.server.sentinel_sync.hooks import SentinelSyncHooks  # noqa: E402

USER_ID = "github:1234567"
LOGIN = "octocat"
LINKED_KEY = "default_sentinel_review_profile"


# ─── fakes ───────────────────────────────────────────────────────────────────


class _FakeSettingsRepo:
    """Returns a settings object exposing ``default_sentinel_review_profile``."""

    def __init__(self, linked_profile: Optional[str]) -> None:
        self._linked = linked_profile

    async def get(self, user_id: str) -> Any:
        return types.SimpleNamespace(default_sentinel_review_profile=self._linked)


class _FakeService:
    """Stand-in for SentinelSyncService: records sync_user calls, exposes repo."""

    def __init__(
        self, linked_profile: Optional[str] = None, raise_in_sync: bool = False
    ) -> None:
        self.settings_repo = _FakeSettingsRepo(linked_profile)
        self.raise_in_sync = raise_in_sync
        self.sync_calls: list[tuple[str, str]] = []

    async def sync_user(self, user_id: str, login: str) -> None:
        self.sync_calls.append((user_id, login))
        if self.raise_in_sync:
            raise RuntimeError("boom inside sync_user")


async def _drain(hooks: SentinelSyncHooks) -> None:
    """Await any fire-and-forget tasks the hook spawned (empty set = no-op)."""
    pending = list(hooks._pending)
    if pending:
        await asyncio.gather(*pending)


# ─── U6 — on_settings_updated: gate on the selection actually changing ───────


def test_u6_skips_when_selection_unchanged():
    service = _FakeService()
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID,
            LOGIN,
            old={LINKED_KEY: "gpt-4o"},
            new={LINKED_KEY: "gpt-4o"},
        )
        # No task spawned at all (U6 skip).
        assert hooks._pending == set()
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == []  # no sync fired


def test_u6_skips_when_unrelated_setting_changes():
    """An edit to some OTHER setting (linked key untouched) must not sync."""
    service = _FakeService()
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID,
            LOGIN,
            old={LINKED_KEY: "gpt-4o", "some_other_field": 1},
            new={LINKED_KEY: "gpt-4o", "some_other_field": 2},
        )
        assert hooks._pending == set()
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == []


def test_u6_fires_async_sync_when_selection_changes():
    service = _FakeService()
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID,
            LOGIN,
            old={LINKED_KEY: "gpt-4o-mini"},
            new={LINKED_KEY: "gpt-4o"},
        )
        # A fire-and-forget task was spawned (tracked so it can't be GC'd).
        assert len(hooks._pending) == 1
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == [(USER_ID, LOGIN)]


def test_u6_fires_when_selection_set_from_none():
    """Going from no selection (key absent) → a profile is a change → sync."""
    service = _FakeService()
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID, LOGIN, old={}, new={LINKED_KEY: "gpt-4o"}
        )
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == [(USER_ID, LOGIN)]


def test_u6_fires_when_selection_cleared():
    """Clearing the selection (profile → None) is also a change → sync.

    sync_user then short-circuits to ok with no HTTP (service U3); the hook's
    only job is to detect the change and fire.
    """
    service = _FakeService()
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID, LOGIN, old={LINKED_KEY: "gpt-4o"}, new={LINKED_KEY: None}
        )
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == [(USER_ID, LOGIN)]


# ─── U7 — on_profile_updated: gate on the edited profile being the linked one ─


def test_u7_skips_when_edited_profile_is_not_linked():
    # User's Sentinel-review default is "gpt-4o"; they edited "claude-opus".
    service = _FakeService(linked_profile="gpt-4o")
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_profile_updated(USER_ID, LOGIN, profile_name="claude-opus")
        assert hooks._pending == set()
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == []


def test_u7_fires_when_edited_profile_is_the_linked_one():
    service = _FakeService(linked_profile="gpt-4o")
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_profile_updated(USER_ID, LOGIN, profile_name="gpt-4o")
        assert len(hooks._pending) == 1
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == [(USER_ID, LOGIN)]


def test_u7_skips_when_no_profile_linked():
    """With no Sentinel-review profile selected, editing any profile is a skip."""
    service = _FakeService(linked_profile=None)
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_profile_updated(USER_ID, LOGIN, profile_name="gpt-4o")
        assert hooks._pending == set()
        await _drain(hooks)

    asyncio.run(_run())
    assert service.sync_calls == []


# ─── defense in depth — a sync_user that raises must not escape the task ─────


def test_safe_sync_swallows_sync_user_exception():
    """If sync_user raises, _safe_sync logs and swallows it — the fire-and-forget
    task completes cleanly (no unobserved-task crash)."""
    service = _FakeService(raise_in_sync=True)
    hooks = SentinelSyncHooks(service)

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID, LOGIN, old={}, new={LINKED_KEY: "gpt-4o"}
        )
        # _drain awaits the task; if the exception escaped, gather would re-raise.
        await _drain(hooks)

    asyncio.run(_run())  # must not raise
    assert service.sync_calls == [(USER_ID, LOGIN)]
