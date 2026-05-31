"""Semantic-recall tests (PRD §5.2): consistent neighbours → high confidence.

When a user's past decisions for a similar question are tight and consistent,
the engine's ``recall_score`` rises, the predicted answer becomes that
consistent choice, and the warm-path confidence clears the cold-start ceiling.
Sparse / contradictory neighbours drive ``recall_score`` down, and a recalled
winner that isn't among the CURRENT options is discarded (so ``predicted`` is
always something the §5.3 driver can actually apply).
"""
from __future__ import annotations

import pytest

from openhands.server.oracle import engine, store

USER = 'github:111'
Q = 'Should we use Riverpod for state management?'


def _seed(choices, text=Q):
    for i, chosen in enumerate(choices):
        store.append_decision(USER, {
            'id': f'd{i}', 'ts': '2026-05-31T00:00:00Z', 'project_id': 'p',
            'question_text': text, 'category': 'architecture',
            'answer': {'chosen': chosen}, 'answered_by': 'human',
            'oracle_predicted': '', 'oracle_confidence': 0.0,
        })


def test_consistent_neighbours_predict_the_consistent_choice(users_dir):
    _seed(['Riverpod'] * 6)
    out = engine.predict(USER, {'question_text': Q, 'options': ['Riverpod', 'Bloc']})

    assert out['meta']['cold_start'] is False
    assert out['predicted'] == 'Riverpod'
    assert out['meta']['recall_score'] > 0.9
    assert out['meta']['recall_winner_applicable'] is True
    assert out['confidence'] > engine.COLD_START_CEILING
    # nearest_refs surface the user's own consistent history.
    assert out['nearest_refs']
    assert all(r['chosen'] == 'Riverpod' for r in out['nearest_refs'])


def test_contradictory_neighbours_lower_recall_score(users_dir):
    _seed(['Riverpod'] * 6)
    consistent = engine.predict(
        USER, {'question_text': Q, 'options': ['Riverpod', 'Bloc']})['meta']['recall_score']

    # Fresh user with a 50/50 split on the same question.
    other = 'github:222'
    for i, chosen in enumerate(['Riverpod', 'Bloc'] * 3):
        store.append_decision(other, {
            'id': f'c{i}', 'ts': '2026-05-31T00:00:00Z', 'project_id': 'p',
            'question_text': Q, 'category': 'architecture',
            'answer': {'chosen': chosen}, 'answered_by': 'human',
            'oracle_predicted': '', 'oracle_confidence': 0.0,
        })
    contradictory = engine.predict(
        other, {'question_text': Q, 'options': ['Riverpod', 'Bloc']})['meta']['recall_score']

    assert contradictory < consistent


def test_recalled_winner_not_in_current_options_is_discarded(users_dir):
    _seed(['LegacyChoice'] * 6)
    out = engine.predict(USER, {'question_text': Q, 'options': ['NewA', 'NewB']})
    # 'LegacyChoice' isn't presentable for THIS question → fall back to ladder.
    assert out['meta']['recall_winner_applicable'] is False
    assert out['predicted'] in ('NewA', 'NewB')


def test_recall_function_ranks_and_votes(users_dir):
    decisions = [
        {'id': 'x1', 'question_text': Q, 'answer': {'chosen': 'Riverpod'}},
        {'id': 'x2', 'question_text': Q, 'answer': {'chosen': 'Riverpod'}},
        {'id': 'x3', 'question_text': 'totally unrelated question about colours',
         'answer': {'chosen': 'Blue'}},
    ]
    out = engine.recall(Q, decisions, k=5)
    assert out['winner'] == 'Riverpod'
    assert out['recall_score'] > 0.0
    # refs are similarity-descending; the on-topic ones rank above the unrelated.
    sims = [r['similarity'] for r in out['refs']]
    assert sims == sorted(sims, reverse=True)
    assert out['refs'][0]['question_text'] == Q


def test_recall_empty_with_no_decisions(users_dir):
    out = engine.recall(Q, [])
    assert out == {'winner': None, 'recall_score': 0.0, 'refs': []}


def test_recall_is_deterministic(users_dir):
    _seed(['Riverpod'] * 6)
    first = engine.predict(USER, {'question_text': Q, 'options': ['Riverpod', 'Bloc']})
    for _ in range(3):
        again = engine.predict(USER, {'question_text': Q, 'options': ['Riverpod', 'Bloc']})
        assert again['predicted'] == first['predicted']
        assert again['confidence'] == first['confidence']
        assert again['meta']['recall_score'] == first['meta']['recall_score']
