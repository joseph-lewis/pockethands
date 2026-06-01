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
synthesises a batch/cross id. The remaining loop behaviours (full gate truth
table, no-raise on docker-down, cancellation) are covered under T-4/AC-7.

Pure-stdlib at the loop seam (the trigger + age probe are mocked), so the
isolation assertions run without docker / a live palace.
"""
from __future__ import annotations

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
