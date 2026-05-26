"""Fix D — file-backed OAuth state store (T-OH-S4).

PRD POCKETHANDS_OAUTH_HARDENING §1.5 + §3 T-OH-S4. Ten tests covering the
``oauth_state_store`` module that replaces the in-process ``_state_store``
dict so in-flight logins survive a container restart:

 1. ``test_put_pop_roundtrip``              — put then pop returns the entry.
 2. ``test_pop_missing_returns_none``       — pop of an unknown state → None.
 3. ``test_pop_is_destructive``             — second pop of same state → None.
 4. ``test_gc_removes_expired``             — gc reaps expired files only.
 5. ``test_gc_skips_corrupt_files``         — gc logs + skips bad JSON, no crash.
 6. ``test_persists_across_process_restart``— survives a module reload.
 7. ``test_directory_is_0700``              — store re-tightens dir perms.
 8. ``test_file_is_0600``                   — state files are 0600.
 9. ``test_concurrent_pop_race``            — two poppers, exactly one wins.
10. ``test_lru_cache_invalidated_on_pop``   — pop clears the write-through cache.

The module is pure-stdlib, so this suite runs both inside the container and
on a bare dev box (no httpx/jwt/fastapi needed). All tests isolate the store
under the ``state_store_dir`` fixture (a tmp dir via
``OPENHANDS_OAUTH_STATE_DIR``); the ``store`` fixture additionally reloads the
module so each test starts with a cold LRU.
"""
from __future__ import annotations

import importlib
import os
import stat
import threading

import pytest


@pytest.fixture
def store(state_store_dir):
    """Reload + return ``oauth_state_store`` with a cold LRU, isolated to tmp.

    ``state_store_dir`` runs first (sets ``OPENHANDS_OAUTH_STATE_DIR`` to a
    tmp dir and creates it); the reload resets the module-global LRU so the
    write-through cache can't leak between tests.
    """
    from openhands.server.auth import oauth_state_store as oss

    importlib.reload(oss)
    return oss


def _now() -> float:
    import time

    return time.time()


def test_put_pop_roundtrip(store) -> None:
    """A put is recoverable by exactly the right ``(redirect, expires_at)``."""
    exp = _now() + 1800
    store.put('state-roundtrip', 'oh://auth/callback', exp)
    assert store.pop('state-roundtrip') == ('oh://auth/callback', exp)


def test_pop_missing_returns_none(store) -> None:
    """Popping an unknown state token yields ``None`` (not an error)."""
    assert store.pop('never-stored') is None


def test_pop_is_destructive(store) -> None:
    """The first pop consumes the entry; a second pop returns ``None``."""
    exp = _now() + 1800
    store.put('state-destructive', 'oh://auth/callback', exp)
    assert store.pop('state-destructive') == ('oh://auth/callback', exp)
    assert store.pop('state-destructive') is None


def test_gc_removes_expired(store, state_store_dir) -> None:
    """GC unlinks only files whose ``expires_at`` is in the past."""
    now = _now()
    store.put('state-stale', 'oh://auth/callback', now - 100)
    store.put('state-fresh', 'oh://auth/callback', now + 10_000)

    removed = store.gc()

    assert removed == 1
    assert not (state_store_dir / 'state-stale.json').exists()
    # The fresh entry is untouched and still poppable.
    assert store.pop('state-fresh') == ('oh://auth/callback', now + 10_000)


def test_gc_skips_corrupt_files(store, state_store_dir) -> None:
    """A garbage ``.json`` is logged + skipped; GC neither crashes nor deletes it."""
    corrupt = state_store_dir / 'garbage.json'
    corrupt.write_bytes(b'{ this is not valid json ]')
    store.put('state-stale', 'oh://auth/callback', _now() - 100)

    # Must not raise despite the corrupt sibling.
    removed = store.gc()

    assert removed == 1  # only the valid-but-expired entry was reaped.
    assert corrupt.exists()  # corrupt file left in place (not deleted, not fatal).


def test_persists_across_process_restart(store, state_store_dir) -> None:
    """A put survives a simulated process restart (module reload clears LRU)."""
    exp = _now() + 10_000
    store.put('state-persist', 'oh://auth/callback', exp)

    # Simulate a restart: reload re-runs the module body, resetting the LRU.
    importlib.reload(store)
    assert 'state-persist' not in store._lru  # cache really is cold.

    # The file on disk is the source of truth and still resolves.
    assert store.pop('state-persist') == ('oh://auth/callback', exp)


def test_directory_is_0700(store, state_store_dir) -> None:
    """The store re-tightens the state directory to 0700 even if loosened."""
    os.chmod(state_store_dir, 0o755)  # loosen it first to prove enforcement.
    store.put('state-dirmode', 'oh://auth/callback', _now() + 1800)
    mode = stat.S_IMODE(os.stat(state_store_dir).st_mode)
    assert mode == 0o700, f'expected 0700, got {mode:o}'


def test_file_is_0600(store, state_store_dir) -> None:
    """Each persisted state file is mode 0600."""
    store.put('state-filemode', 'oh://auth/callback', _now() + 1800)
    target = state_store_dir / 'state-filemode.json'
    assert target.exists()
    mode = stat.S_IMODE(os.stat(target).st_mode)
    assert mode == 0o600, f'expected 0600, got {mode:o}'


def test_concurrent_pop_race(store) -> None:
    """Two threads pop the same state; exactly one wins, the other gets None."""
    exp = _now() + 1800
    store.put('state-race', 'oh://auth/callback', exp)

    results: list[object] = []
    results_lock = threading.Lock()
    barrier = threading.Barrier(2)

    def _pop() -> None:
        barrier.wait()  # maximise contention on the rename gate.
        outcome = store.pop('state-race')
        with results_lock:
            results.append(outcome)

    threads = [threading.Thread(target=_pop) for _ in range(2)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    winners = [r for r in results if r is not None]
    losers = [r for r in results if r is None]
    assert len(winners) == 1, f'expected exactly one winner, got {results!r}'
    assert len(losers) == 1
    assert winners[0] == ('oh://auth/callback', exp)


def test_lru_cache_invalidated_on_pop(store) -> None:
    """``put`` populates the write-through LRU; ``pop`` invalidates it."""
    exp = _now() + 1800
    store.put('state-lru', 'oh://auth/callback', exp)
    assert 'state-lru' in store._lru

    assert store.pop('state-lru') == ('oh://auth/callback', exp)
    assert 'state-lru' not in store._lru
