"""Calibration math tests (PRD §5.2): agreement-rate + Brier accounting.

Asserts the rolling stats ``calibration.py`` derives from resolved decisions —
which resolutions are *scorable* (oracle prediction + human ground truth), the
per-category and overall agreement rate, the Brier score
(``mean((confidence - outcome)**2)``), weight preservation, and that the
incremental ``update`` path agrees with a full ``recompute``.
"""
from __future__ import annotations

import pytest

from openhands.server.oracle import calibration

USER = 'github:111'
TS = '2026-05-31T00:00:00Z'


def _rec(category, *, answered_by='human', predicted='X', overrode=False,
         confidence=0.8, human_field=...):
    rec = {
        'category': category,
        'answer': {'chosen': predicted if not overrode else 'OTHER'},
        'answered_by': answered_by,
        'oracle_predicted': predicted,
        'oracle_confidence': confidence,
    }
    # Allow omitting human_overrode entirely (a pure auto-answer record).
    if human_field is not ...:
        if human_field is not None:
            rec['human_overrode'] = human_field
    else:
        rec['human_overrode'] = overrode
    return rec


def test_cold_buckets_are_none_not_zero(users_dir):
    cal = calibration.load(USER)
    assert cal['overall']['agreement_rate'] is None
    assert cal['overall']['brier'] is None
    assert cal['overall']['n'] == 0
    # default weights seeded
    assert cal['weights'] == {'w_f': 0.5, 'w_r': 0.5}


def test_agreement_rate_and_brier_math(users_dir):
    # rec1: correct, conf 0.8 → outcome 1, sq_err (0.8-1)^2 = 0.04
    calibration.update(USER, _rec('naming', predicted='X', overrode=False,
                                  confidence=0.8), ts=TS)
    # rec2: human overrode, conf 0.9 → outcome 0, sq_err (0.9-0)^2 = 0.81
    calibration.update(USER, _rec('naming', predicted='Y', overrode=True,
                                  confidence=0.9), ts=TS)
    # rec3: pure oracle auto-answer (no human ground truth) → NOT scorable
    calibration.update(USER, _rec('naming', answered_by='oracle', predicted='Z',
                                  human_field=None), ts=TS)

    cal = calibration.load(USER)
    overall = cal['overall']
    assert overall['resolved'] == 3      # all three folded into resolved
    assert overall['n'] == 2             # only the two human-scored ones
    assert overall['agreements'] == 1
    assert overall['agreement_rate'] == pytest.approx(0.5)
    assert overall['brier'] == pytest.approx((0.04 + 0.81) / 2)  # 0.425

    naming = cal['per_category']['naming']
    assert naming['resolved'] == 3
    assert naming['n'] == 2
    assert naming['agreement_rate'] == pytest.approx(0.5)


def test_pure_autoanswer_is_resolved_but_not_scorable(users_dir):
    calibration.update(USER, _rec('ux', answered_by='oracle', predicted='A',
                                  human_field=None), ts=TS)
    cal = calibration.load(USER)
    assert cal['overall']['resolved'] == 1
    assert cal['overall']['n'] == 0
    assert cal['overall']['agreement_rate'] is None


def test_missing_confidence_defaults_to_half_in_brier(users_dir):
    # correct prediction (outcome 1), confidence absent → treated as 0.5.
    rec = {'category': 'data', 'answer': {'chosen': 'X'},
           'answered_by': 'human', 'oracle_predicted': 'X', 'human_overrode': False}
    calibration.update(USER, rec, ts=TS)
    cal = calibration.load(USER)
    assert cal['overall']['brier'] == pytest.approx((0.5 - 1.0) ** 2)  # 0.25


def test_recompute_matches_incremental(users_dir):
    recs = [
        _rec('naming', predicted='X', overrode=False, confidence=0.8),
        _rec('naming', predicted='Y', overrode=True, confidence=0.9),
        _rec('architecture', predicted='Z', overrode=False, confidence=0.7),
    ]
    for r in recs:
        calibration.update(USER, r, ts=TS)
    incremental = calibration.load(USER)

    rebuilt = calibration.recompute(USER, recs, ts=TS)
    for key in ('resolved', 'n', 'agreements', 'agreement_rate', 'brier'):
        assert rebuilt['overall'][key] == incremental['overall'][key]


def test_weights_preserved_across_updates(users_dir):
    cal = calibration.load(USER)
    cal['weights'] = {'w_f': 0.7, 'w_r': 0.3}
    calibration._write_atomic(calibration.calibration_path(USER), cal)
    # An update must NOT reset operator-tuned weights.
    calibration.update(USER, _rec('naming'), ts=TS)
    assert calibration.load(USER)['weights'] == {'w_f': 0.7, 'w_r': 0.3}


def test_accessor_helpers(users_dir):
    calibration.update(USER, _rec('naming', predicted='X', overrode=False), ts=TS)
    assert calibration.category_agreement_rate(USER, 'naming') == pytest.approx(1.0)
    assert calibration.overall_agreement_rate(USER) == pytest.approx(1.0)
    # A category with no evidence yet → None.
    assert calibration.category_agreement_rate(USER, 'dependency') is None
