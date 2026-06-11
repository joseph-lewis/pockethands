"""AC-6 — per-user MemPalace auto-mine LOOP: isolation-preserved regression.

The periodic idle loop (``per_user_mining_loop``) is the lifecycle wiring that
finally invokes the (previously orphaned) per-user mine trigger. AC-6 requires
that the loop introduces NO shared/global mine path: a settings dir holding two
users must drive EXACTLY TWO separate per-user mine calls — one per user's own
container — and never a cross-call (user A's tick must never carry user B's id,
and vice-versa).

The trigger's own container-name injectivity + argv-injection guard are proven
by ``test_per_user_mining.py``; this file proves the LOOP above it preserves
that isolation: ``_mining_tick`` only ever hands the existing trigger ONE
validated ``user_safe_id`` at a time, once per enumerated user, and never
synthesises a batch/cross id. It also covers the rest of the loop's behaviour
the PRD §4 names: enumeration, the full ``should_mine_on_idle`` truth table via
the real tick, no-raise on docker-down / a raising trigger, and ``_mining_loop``
cancellation (clean ``CancelledError`` unwind + loop-level no-raise).

Pure-stdlib at the loop seam (the trigger + age probe are mocked), so the
isolation assertions run without docker / a live palace.
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path

from openhands.server.mcp_catalog import per_user_mining_loop as loop
from openhands.server.mcp_catalog.per_user_mining import MineOutcome, MineResult

_USER_A = 'github-42229769'
_USER_B = 'gitlab-99887766'


def _container_for(user_safe_id: str) -> str:
    """The injective per-user container the trigger would resolve for this id."""
    return f'oh-mcp-mempalace-{user_safe_id}'


def _write_two_user_settings_dir(tmp_path: Path) -> Path:
    """A flat settings dir with exactly two provisioned users (A and B)."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    for uid in (_USER_A, _USER_B):
        (settings_dir / f'{uid}.json').write_text(json.dumps({'user_id': uid}))
    return settings_dir


class _MineRecorder:
    """Stands in for the real ``mine_user_now``: records each call's id +
    the per-user container it WOULD target, then returns a clean MINED result.

    Because the loop only ever passes a ``user_safe_id`` (never a container
    name), the container recorded here is derived the same injective way the
    real trigger derives it — so a cross-call would show up as one user's tick
    carrying the OTHER user's container name.
    """

    def __init__(self) -> None:
        self.calls: list[str] = []

    def __call__(self, user_safe_id, *, docker_runner=None) -> MineResult:
        self.calls.append(user_safe_id)
        return MineResult(
            MineOutcome.MINED, user_safe_id, container=_container_for(user_safe_id),
        )


def _force_stale_idle(monkeypatch) -> None:
    """Make every enumerated user eligible to mine this tick (stale + idle),
    so the isolation assertions exercise the real mine call-path — not a skip.
    """
    monkeypatch.setattr(loop, '_user_palace_age_hours', lambda uid: 999.0)
    monkeypatch.setattr(loop, '_user_session_active', lambda uid: False)


# ─── AC-6: two users → exactly two separate per-user mine calls ───────────────


def test_two_user_dir_drives_exactly_two_separate_per_user_mines(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    _force_stale_idle(monkeypatch)

    results = loop._mining_tick(settings_dir=settings_dir)

    # Exactly two mine attempts — one per provisioned user, no more, no fewer.
    assert len(rec.calls) == 2
    assert len(results) == 2
    # Each user mined exactly once, and the set is precisely {A, B}.
    assert sorted(rec.calls) == sorted([_USER_A, _USER_B])
    assert rec.calls.count(_USER_A) == 1
    assert rec.calls.count(_USER_B) == 1


def test_no_cross_call_each_tick_targets_only_its_own_container(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    _force_stale_idle(monkeypatch)

    results = loop._mining_tick(settings_dir=settings_dir)

    by_user = {r.user_safe_id: r for r in results}
    # Each user's result carries ONLY their own injective container…
    assert by_user[_USER_A].container == _container_for(_USER_A)
    assert by_user[_USER_B].container == _container_for(_USER_B)
    # …and never the other user's container (the cross-call we're guarding).
    assert by_user[_USER_A].container != by_user[_USER_B].container
    assert _container_for(_USER_B) not in {by_user[_USER_A].container}
    assert _container_for(_USER_A) not in {by_user[_USER_B].container}
    # The loop passed each id verbatim to the trigger — no batched/combined id.
    assert all(call in (_USER_A, _USER_B) for call in rec.calls)


def test_single_user_dir_drives_exactly_one_mine(tmp_path, monkeypatch):
    """Sanity floor: one provisioned user → one mine call, never a fan-out."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    (settings_dir / f'{_USER_A}.json').write_text(json.dumps({'user_id': _USER_A}))
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    _force_stale_idle(monkeypatch)

    loop._mining_tick(settings_dir=settings_dir)

    assert rec.calls == [_USER_A]


def test_non_safe_user_id_is_never_coerced_onto_a_container(tmp_path, monkeypatch):
    """A non-conforming stem is SKIPPED, never aliased onto a different
    container — defence-in-depth at the loop layer (AC-6 / isolation)."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    # Valid user + a colon-form raw identity that is NOT a safe id.
    (settings_dir / f'{_USER_A}.json').write_text(json.dumps({'user_id': _USER_A}))
    (settings_dir / 'bad.json').write_text(json.dumps({'user_id': 'github:42229769'}))
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    _force_stale_idle(monkeypatch)

    loop._mining_tick(settings_dir=settings_dir)

    # Only the safe user was mined; the unsafe id never reached the trigger.
    assert rec.calls == [_USER_A]
    assert 'github:42229769' not in rec.calls


# ─── AC-7: enumeration ────────────────────────────────────────────────────────


def test_enumerate_two_users_returns_both_safe_ids(tmp_path):
    """A settings dir with two provisioned users enumerates exactly both ids."""
    settings_dir = _write_two_user_settings_dir(tmp_path)

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert sorted(ids) == sorted([_USER_A, _USER_B])


def test_enumerate_skips_non_conforming_stem(tmp_path):
    """A non-safe (colon-form) identity is skipped — never enumerated."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    (settings_dir / f'{_USER_A}.json').write_text(json.dumps({'user_id': _USER_A}))
    (settings_dir / 'bad.json').write_text(json.dumps({'user_id': 'github:42229769'}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert ids == [_USER_A]
    assert 'github:42229769' not in ids


def test_enumerate_dedupes_preserving_first_occurrence(tmp_path):
    """Two settings files resolving to the SAME safe id enumerate it once."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    # Both files carry user_id == _USER_A (content wins over the filename stem),
    # so enumeration must collapse them to a single id — no double-mining a user.
    (settings_dir / 'a.json').write_text(json.dumps({'user_id': _USER_A}))
    (settings_dir / 'b.json').write_text(json.dumps({'user_id': _USER_A}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert ids == [_USER_A]


def test_enumerate_empty_dir_returns_no_users(tmp_path):
    """An empty settings dir enumerates nothing (and never raises)."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()

    assert loop._enumerate_user_safe_ids(settings_dir=settings_dir) == []


# ─── AC-7: idle gate honoured (should_mine_on_idle truth table via the tick) ──


def test_gate_stale_and_idle_mines(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    monkeypatch.setattr(loop, '_user_palace_age_hours', lambda uid: 999.0)
    monkeypatch.setattr(loop, '_user_session_active', lambda uid: False)

    loop._mining_tick(settings_dir=settings_dir)

    assert sorted(rec.calls) == sorted([_USER_A, _USER_B])


def test_gate_fresh_does_not_mine(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    # Well under the 24h staleness threshold → not eligible.
    monkeypatch.setattr(loop, '_user_palace_age_hours', lambda uid: 1.0)
    monkeypatch.setattr(loop, '_user_session_active', lambda uid: False)

    results = loop._mining_tick(settings_dir=settings_dir)

    assert rec.calls == []
    assert results == []


def test_gate_session_active_does_not_mine(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    # Stale enough to mine, but an active session must veto it (anti-churn).
    monkeypatch.setattr(loop, '_user_palace_age_hours', lambda uid: 999.0)
    monkeypatch.setattr(loop, '_user_session_active', lambda uid: True)

    results = loop._mining_tick(settings_dir=settings_dir)

    assert rec.calls == []
    assert results == []


def test_gate_unknown_age_while_idle_mines(tmp_path, monkeypatch):
    settings_dir = _write_two_user_settings_dir(tmp_path)
    rec = _MineRecorder()
    monkeypatch.setattr(loop, 'mine_user_now', rec)
    # Unknown freshness while idle → should_mine_on_idle treats None as eligible.
    monkeypatch.setattr(loop, '_user_palace_age_hours', lambda uid: None)
    monkeypatch.setattr(loop, '_user_session_active', lambda uid: False)

    loop._mining_tick(settings_dir=settings_dir)

    assert sorted(rec.calls) == sorted([_USER_A, _USER_B])


# ─── AC-7: no-raise on docker-down / trigger failure ──────────────────────────


def test_tick_never_raises_when_trigger_raises(tmp_path, monkeypatch):
    """If the per-user trigger throws (docker down / runner exploded), the tick
    swallows it and returns — a fault must never propagate out of a tick."""
    settings_dir = _write_two_user_settings_dir(tmp_path)

    def _boom(user_safe_id, *, docker_runner=None):
        raise RuntimeError('docker daemon unreachable')

    monkeypatch.setattr(loop, 'mine_user_now', _boom)
    _force_stale_idle(monkeypatch)

    # Must not raise; both users' faults are caught, so nothing is recorded.
    results = loop._mining_tick(settings_dir=settings_dir)

    assert results == []


def test_tick_never_raises_when_enumeration_raises(tmp_path, monkeypatch):
    """If user ENUMERATION itself throws (settings-dir resolution/listing fault),
    the tick swallows it and returns ``[]`` — the no-raise contract holds for
    direct callers, not just the production ``_mining_loop`` (FOLLOW-UP: harden
    ``_mining_tick`` enumeration; Sentinel finding ac8wjhr)."""

    def _boom(settings_dir=None):
        raise OSError('settings dir unreadable')

    monkeypatch.setattr(loop, '_enumerate_user_safe_ids', _boom)

    # Must not raise; enumeration fault yields an empty user-set this tick.
    results = loop._mining_tick(settings_dir=tmp_path)

    assert results == []


def test_one_user_failure_does_not_block_another(tmp_path, monkeypatch):
    """User A's mine raising must NOT abort the tick — user B still mines."""
    settings_dir = _write_two_user_settings_dir(tmp_path)

    def _selective(user_safe_id, *, docker_runner=None):
        if user_safe_id == _USER_A:
            raise RuntimeError('A container wedged')
        return MineResult(
            MineOutcome.MINED, user_safe_id, container=_container_for(user_safe_id),
        )

    monkeypatch.setattr(loop, 'mine_user_now', _selective)
    _force_stale_idle(monkeypatch)

    results = loop._mining_tick(settings_dir=settings_dir)

    # A raised (no result); B mined cleanly — isolation of failure across users.
    assert [r.user_safe_id for r in results] == [_USER_B]


def test_docker_unavailable_outcome_recorded_not_raised(tmp_path, monkeypatch):
    """A structured DOCKER_UNAVAILABLE result (the trigger's no-raise contract)
    is recorded and the tick keeps going — no exception escapes."""
    settings_dir = _write_two_user_settings_dir(tmp_path)

    def _unavailable(user_safe_id, *, docker_runner=None):
        return MineResult(
            MineOutcome.DOCKER_UNAVAILABLE,
            user_safe_id,
            container=_container_for(user_safe_id),
        )

    monkeypatch.setattr(loop, 'mine_user_now', _unavailable)
    _force_stale_idle(monkeypatch)

    results = loop._mining_tick(settings_dir=settings_dir)

    assert len(results) == 2
    assert all(r.outcome is MineOutcome.DOCKER_UNAVAILABLE for r in results)


# ─── T-4: _mining_loop cancellation (clean shutdown contract) ─────────────────
#
# Driven via ``asyncio.run`` (NOT a ``@pytest.mark.asyncio`` coroutine) so the
# suite needs no ``pytest-asyncio`` dependency and the Mac real-module harness —
# which runs each ``test_*`` as a plain call — exercises it identically. Mirrors
# the reconciler's ``test_start_then_stop_spawns_and_cancels_loop`` pattern.


def test_mining_loop_cancels_cleanly_on_cancellation(tmp_path, monkeypatch):
    """``_mining_loop`` ticks on its interval and unwinds cleanly when cancelled:
    ``CancelledError`` PROPAGATES out (so the lifespan's ``task.cancel()`` +
    ``await task`` shutdown completes) and the task ends ``cancelled()``. This is
    the shutdown half of the reconciler-mirrored lifespan contract."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()

    ticks = 0

    def _counting_tick(settings_dir=None):
        nonlocal ticks
        ticks += 1
        return []

    monkeypatch.setattr(loop, '_mining_tick', _counting_tick)

    async def _drive():
        task = asyncio.create_task(
            loop._mining_loop(interval_seconds=0.001, settings_dir=settings_dir),
        )
        # Let the loop tick a few times at the tiny interval.
        await asyncio.sleep(0.05)
        assert not task.done()
        task.cancel()
        raised_cancelled = False
        try:
            await task
        except asyncio.CancelledError:
            raised_cancelled = True
        # The loop re-raises CancelledError (does not swallow it) → clean unwind.
        assert raised_cancelled, '_mining_loop must re-raise CancelledError'
        assert task.cancelled()

    asyncio.run(_drive())
    # The loop genuinely ran the tick before being cancelled (not a no-op task).
    assert ticks >= 1


def test_mining_loop_survives_a_raising_tick_and_still_cancels(tmp_path, monkeypatch):
    """Loop-level no-raise (distinct from the per-tick no-raise above): a tick
    that raises BEFORE per-user isolation begins (e.g. a settings-dir enumeration
    fault) must NOT kill the loop — ``_mining_loop`` logs it and keeps ticking —
    and the task is still cleanly cancellable afterwards."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()

    calls = 0

    def _raising_tick(settings_dir=None):
        nonlocal calls
        calls += 1
        raise RuntimeError('enumeration exploded')

    monkeypatch.setattr(loop, '_mining_tick', _raising_tick)

    async def _drive():
        task = asyncio.create_task(
            loop._mining_loop(interval_seconds=0.001, settings_dir=settings_dir),
        )
        await asyncio.sleep(0.05)
        # Despite EVERY tick raising, the loop is still alive (swallowed + survived).
        assert not task.done()
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
        assert task.cancelled()

    asyncio.run(_drive())
    # The loop kept calling the tick across iterations rather than dying on the
    # first raise.
    assert calls >= 1


# ─── D1.1: nested colon-form directory enumeration (production layout fix) ────
#
# Production nested dirs are named in colon-form (e.g. github:224364721).
# _validated_safe_id rejects colons so the old code returned [] for ALL nested
# users. The fix normalises colon→dash before validation so the mined user-set
# matches the provisioned user-set on the live box.


def test_enumerate_nested_colon_form_dir_returns_safe_id(tmp_path):
    """AC-1.1: nested dir named 'github:224364721' → safe id 'github-224364721'."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    colon_dir = settings_dir / 'github:224364721'
    colon_dir.mkdir()
    (colon_dir / 'settings.json').write_text(json.dumps({'agent_settings': {}}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert ids == ['github-224364721']
    assert all(':' not in sid for sid in ids)


def test_enumerate_multiple_nested_colon_form_dirs(tmp_path):
    """AC-1.1: all 3 colon-form nested dirs (like the live box) are enumerated."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    for raw in ('github:224364721', 'github:99887766', 'github:11223344'):
        d = settings_dir / raw
        d.mkdir()
        (d / 'settings.json').write_text(json.dumps({}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert len(ids) == 3
    assert 'github-224364721' in ids
    assert 'github-99887766' in ids
    assert 'github-11223344' in ids
    assert all(':' not in sid for sid in ids)


def test_enumerate_nested_colon_flat_safe_coexist(tmp_path):
    """AC-1.1: flat safe-id files + nested colon-form dirs enumerate correctly."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    # Flat safe-id file (legacy format)
    (settings_dir / f'{_USER_A}.json').write_text(json.dumps({'user_id': _USER_A}))
    # Nested colon-form dir (production format)
    colon_dir = settings_dir / 'github:99887766'
    colon_dir.mkdir()
    (colon_dir / 'settings.json').write_text(json.dumps({}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    assert len(ids) == 2
    assert _USER_A in ids
    assert 'github-99887766' in ids


def test_enumerate_nested_colon_deduplicated_across_layouts(tmp_path):
    """AC-1.1: same user in flat safe form + nested colon form → deduped once."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    # Flat file with the SAFE form of the id
    (settings_dir / 'github-224364721.json').write_text(json.dumps({}))
    # Nested colon form of the same user (colon → same safe id after normalise)
    colon_dir = settings_dir / 'github:224364721'
    colon_dir.mkdir()
    (colon_dir / 'settings.json').write_text(json.dumps({}))

    ids = loop._enumerate_user_safe_ids(settings_dir=settings_dir)

    # Must appear exactly once — no double-mining the same user.
    assert ids.count('github-224364721') == 1
