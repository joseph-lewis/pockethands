"""Unit tests for the TTL'd `PresenceStore` (PRD §3.4).

Uses an injectable fake clock so freshness/expiry are deterministic — no real
sleeps. Covers: fresh→present, expiry→unknown, per-conversation vs global
buckets, per-user isolation, env-driven TTL, and pruning.
"""
from __future__ import annotations

import pytest

pytest.importorskip('pydantic')  # keep collection consistent with route tests

from openhands.server.presence.store import (  # noqa: E402
    PresenceStore,
    get_presence_store,
    set_presence_store,
)


class _FakeClock:
    def __init__(self) -> None:
        self.t = 1000.0

    def __call__(self) -> float:
        return self.t

    def advance(self, dt: float) -> None:
        self.t += dt


def test_fresh_heartbeat_is_present() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice')
    assert store.is_present('alice') is True


def test_stale_heartbeat_decays_to_unknown() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice')
    clock.advance(61.0)
    assert store.is_present('alice') is False


def test_at_ttl_boundary_still_present() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice')
    clock.advance(60.0)  # exactly TTL → still within window (<=)
    assert store.is_present('alice') is True


def test_no_heartbeat_is_absent() -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    assert store.is_present('nobody') is False


def test_conversation_tagged_beat_is_conversation_scoped() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice', 'conv-1')
    # Present for the tagged conversation...
    assert store.is_present('alice', 'conv-1') is True
    # ...but NOT for a different conversation, and NOT globally (a tagged beat
    # does not touch the global bucket).
    assert store.is_present('alice', 'conv-2') is False
    assert store.is_present('alice') is False


def test_global_beat_counts_for_any_conversation() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice')  # untagged → global bucket
    assert store.is_present('alice') is True
    assert store.is_present('alice', 'conv-anything') is True


def test_presence_is_per_user_isolated() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice', 'conv-1')
    # Bob never beat — alice's presence must not leak to bob.
    assert store.is_present('bob', 'conv-1') is False
    assert store.is_present('bob') is False


def test_env_ttl_override(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv('POCKETHANDS_PRESENCE_TTL_SECONDS', '5')
    store = PresenceStore(clock=_FakeClock())
    assert store.ttl == 5.0


def test_invalid_env_ttl_falls_back(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv('POCKETHANDS_PRESENCE_TTL_SECONDS', 'not-a-number')
    store = PresenceStore(clock=_FakeClock())
    assert store.ttl == 60.0


def test_nonpositive_env_ttl_falls_back(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv('POCKETHANDS_PRESENCE_TTL_SECONDS', '0')
    store = PresenceStore(clock=_FakeClock())
    assert store.ttl == 60.0


def test_prune_removes_only_expired() -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    store.heartbeat('alice', 'conv-1')
    clock.advance(61.0)
    store.heartbeat('bob', 'conv-2')  # fresh
    removed = store.prune()
    assert removed == 1
    assert store.is_present('alice', 'conv-1') is False
    assert store.is_present('bob', 'conv-2') is True


def test_singleton_get_and_set() -> None:
    set_presence_store(None)
    s1 = get_presence_store()
    s2 = get_presence_store()
    assert s1 is s2
    custom = PresenceStore(ttl=3.0, clock=_FakeClock())
    set_presence_store(custom)
    assert get_presence_store() is custom
    set_presence_store(None)  # restore default for other tests
