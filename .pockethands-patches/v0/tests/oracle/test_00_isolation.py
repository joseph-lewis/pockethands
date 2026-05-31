"""Per-user isolation tests for the Learned Oracle (PRD §5, §1.1) — RUN FIRST.

Isolation is the highest-priority invariant of the whole oracle stack
(AGENTS.md rule 3): user A's predict/record must NEVER read or write user B's
store. These tests assert it at every layer that touches the filesystem —
``store`` (decisions.jsonl), ``calibration`` (calibration.json), and the
``engine.predict`` read path (nearest_refs) — plus the traversal-safe
``user_id`` validation that makes a spoofed/malformed id fail fast.

The ``00`` filename prefix makes this module collect/run BEFORE every other
``test_*.py`` in the directory (pytest collects files in sorted order, and
``test_00_`` sorts ahead of ``test_calibration``/``test_cold_start``/
``test_features``/``test_recall``), honouring the tracker's "isolation test
FIRST" requirement deterministically rather than relying on incidental
alphabetical luck.
"""
from __future__ import annotations

import pytest

from openhands.server.oracle import calibration, engine, store

USER_A = 'github:111'
USER_B = 'github:222'


def _record(qid: str, question_text: str, chosen: str, *, category: str = 'naming',
            answered_by: str = 'human', oracle_predicted: str = '',
            oracle_confidence: float = 0.0, human_overrode: bool = False) -> dict:
    """Build a minimal §5.1 decision record for store/calibration."""
    return {
        'id': qid,
        'ts': '2026-05-31T00:00:00Z',
        'project_id': 'proj_x',
        'question_text': question_text,
        'category': category,
        'options_presented': [chosen],
        'features': {},
        'answer': {'chosen': chosen, 'free_text': None},
        'answered_by': answered_by,
        'oracle_predicted': oracle_predicted,
        'oracle_confidence': oracle_confidence,
        'human_overrode': human_overrode,
        'embedding_ref': None,
    }


def test_store_paths_are_disjoint_per_user(users_dir):
    """Two users' decision logs live under different, non-overlapping dirs."""
    pa = store.decisions_path(USER_A)
    pb = store.decisions_path(USER_B)
    assert pa != pb
    assert USER_A in str(pa) and USER_B not in str(pa)
    assert USER_B in str(pb) and USER_A not in str(pb)
    # Neither path can be an ancestor of the other.
    assert pa.parent != pb.parent


def test_append_and_read_never_cross_users(users_dir):
    """A record written for A is invisible to B and vice-versa."""
    store.append_decision(USER_A, _record('dec_a1', 'name the A widget', 'Alpha'))
    store.append_decision(USER_A, _record('dec_a2', 'name the A service', 'Alpha2'))
    store.append_decision(USER_B, _record('dec_b1', 'name the B widget', 'Beta'))

    a = store.read_decisions(USER_A)
    b = store.read_decisions(USER_B)

    assert [r['id'] for r in a] == ['dec_a1', 'dec_a2']
    assert [r['id'] for r in b] == ['dec_b1']
    assert all('B' not in r['answer']['chosen'] for r in a)
    assert all(r['answer']['chosen'] == 'Beta' for r in b)


def test_calibration_update_is_per_user(users_dir):
    """Folding a resolution into A's calibration leaves B's untouched."""
    rec = _record('dec_a1', 'arch question', 'X', category='architecture',
                  oracle_predicted='X', oracle_confidence=0.9, human_overrode=False)
    cal_a = calibration.update(USER_A, rec, ts='2026-05-31T00:00:00Z')

    assert cal_a['overall']['resolved'] == 1
    assert cal_a['overall']['n'] == 1
    # B has had nothing folded in → fresh default, no file written.
    assert not calibration.calibration_path(USER_B).exists()
    cal_b = calibration.load(USER_B)
    assert cal_b['overall']['resolved'] == 0
    assert cal_b['overall']['agreement_rate'] is None


def test_predict_reads_only_the_callers_store(users_dir):
    """engine.predict for A never surfaces B's past decisions in nearest_refs."""
    for i in range(6):
        store.append_decision(
            USER_A,
            _record(f'a{i}', 'Should we cache the user list in memory?', 'Cache it'),
        )
    store.append_decision(
        USER_B,
        _record('b0', 'Should we cache the user list in memory?', 'B-ONLY-SECRET'),
    )

    out_a = engine.predict(USER_A, 'Should we cache the user list in memory?')
    ref_ids = {r['id'] for r in out_a['nearest_refs']}
    ref_choices = {r['chosen'] for r in out_a['nearest_refs']}
    assert ref_ids and ref_ids.issubset({f'a{i}' for i in range(6)})
    assert 'b0' not in ref_ids
    assert 'B-ONLY-SECRET' not in ref_choices

    # B (single decision) is in cold start and only ever sees its own record.
    out_b = engine.predict(USER_B, 'Should we cache the user list in memory?')
    b_ref_ids = {r['id'] for r in out_b['nearest_refs']}
    assert b_ref_ids == {'b0'}


@pytest.mark.parametrize('bad', ['../escape', '/abs/path', 'github:111\n',
                                 'GitHub:111', 'github:', '', 'noprovider'])
def test_malformed_user_id_rejected_before_any_fs_access(users_dir, bad):
    """A spoofed/traversal user_id fails fast with InvalidUserId everywhere."""
    with pytest.raises(store.InvalidUserId):
        store.read_decisions(bad)
    with pytest.raises(store.InvalidUserId):
        store.append_decision(bad, _record('x', 'q', 'a'))
    with pytest.raises(store.InvalidUserId):
        calibration.load(bad)
    with pytest.raises(store.InvalidUserId):
        engine.predict(bad, 'any question')
