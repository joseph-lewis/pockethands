"""Cold-start tests (PRD §5.2): the oracle asks MORE while it has little history.

With ``< COLD_START_MIN`` recorded decisions the engine caps confidence at
``COLD_START_CEILING`` (well below the 0.85 auto-answer default) and predicts
from the stateless ``prompts/oracle.md`` ladder rather than recall — so it
escalates to the human even when the deterministic features look favourable,
and lifts only as real history accrues.
"""
from __future__ import annotations

import pytest

from openhands.server.oracle import engine, store

USER = 'github:111'


def _seed(n, chosen='Riverpod', text='Should we use Riverpod for state?'):
    for i in range(n):
        store.append_decision(USER, {
            'id': f'd{i}', 'ts': '2026-05-31T00:00:00Z', 'project_id': 'p',
            'question_text': text, 'category': 'architecture',
            'answer': {'chosen': chosen}, 'answered_by': 'human',
            'oracle_predicted': '', 'oracle_confidence': 0.0,
        })


def test_zero_history_is_cold_and_capped(users_dir):
    out = engine.predict(USER, {
        'question_text': 'Rename this local internal helper variable?',
        'options': ['keep name', 'rename'],
    }, prd_text='rename the helper')
    assert out['meta']['cold_start'] is True
    assert out['meta']['n_decisions'] == 0
    assert out['confidence'] <= engine.COLD_START_CEILING
    assert out['meta']['would_autoanswer'] is False
    assert out['nearest_refs'] == []


def test_cold_start_caps_even_a_maximally_favourable_question(users_dir):
    # Reversible + PRD-constrained + idiomatic option → high feature score,
    # but still capped while cold so the oracle keeps asking.
    out = engine.predict(USER, {
        'question_text': 'Use the recommended idiomatic go_router default?',
        'options': ['go_router (recommended)', 'hand-rolled'],
    }, prd_text='Navigation uses go_router throughout.')
    assert out['meta']['feature_score'] > 0.6  # features alone are favourable
    assert out['confidence'] <= engine.COLD_START_CEILING  # ...but capped
    assert out['meta']['cold_start'] is True


def test_cold_start_predicts_from_stateless_ladder(users_dir):
    # No recall; idiomatic option wins the ladder → that label is predicted.
    out = engine.predict(USER, {
        'question_text': 'Which router?',
        'options': ['hand-rolled navigator', 'go_router (the recommended one)'],
    })
    assert out['predicted'] == 'go_router (the recommended one)'
    # Falls back to the first (least-surface-area) option with no signal.
    out2 = engine.predict(USER, {'question_text': 'A or B?', 'options': ['A', 'B']})
    assert out2['predicted'] == 'A'


def test_just_below_threshold_count_still_cold(users_dir):
    _seed(engine.COLD_START_MIN - 1)
    out = engine.predict(USER, {'question_text': 'Should we use Riverpod for state?',
                                'options': ['Riverpod', 'Bloc']})
    assert out['meta']['n_decisions'] == engine.COLD_START_MIN - 1
    assert out['meta']['cold_start'] is True
    assert out['confidence'] <= engine.COLD_START_CEILING


def test_reaching_min_count_exits_cold_start(users_dir):
    _seed(engine.COLD_START_MIN)
    out = engine.predict(USER, {'question_text': 'Should we use Riverpod for state?',
                                'options': ['Riverpod', 'Bloc']})
    assert out['meta']['n_decisions'] == engine.COLD_START_MIN
    assert out['meta']['cold_start'] is False
    # Warm path is free to exceed the cold ceiling.
    assert out['confidence'] > engine.COLD_START_CEILING
