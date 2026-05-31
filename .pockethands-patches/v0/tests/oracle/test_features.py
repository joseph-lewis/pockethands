"""Deterministic feature-extraction unit tests (PRD §5.1).

``features.py`` is pure and side-effect-free, so every score is hand-checkable
against the documented weights. These assert the category classifier, each of
the five §5.1 feature metrics, the aggregate extractors, output bounds, and the
determinism guarantee the engine relies on.
"""
from __future__ import annotations

import pytest

from openhands.server.oracle import features


# ─── category classifier ─────────────────────────────────────────────────────

@pytest.mark.parametrize('text,expected', [
    ('What should we rename this variable / identifier to?', 'naming'),
    ('Which database schema + migration format for the table?', 'data'),
    ('Which architectural pattern / module boundary for this service?', 'architecture'),
    ('Which library / package version should we pin in pubspec?', 'dependency'),
    ('Where should the toggle button go on the screen (UI placement)?', 'ux'),
    ('', 'other'),
    ('absolutely nothing meaningful here zzz', 'other'),
])
def test_classify_category(text, expected):
    assert features.classify_category(text) == expected


def test_classify_category_uses_option_labels():
    # No keyword in the question, but options name a library → 'dependency'.
    cat = features.classify_category(
        'Which one?', options=['the riverpod package', 'a custom library'])
    assert cat == 'dependency'


# ─── reversibility ───────────────────────────────────────────────────────────

def test_reversibility_high_for_cheap_to_undo():
    # rename + local + internal + variable = 4 reversible hits, 0 irreversible.
    score = features.reversibility('rename a local internal variable')
    assert score == pytest.approx(1.0)  # 0.5 + 0.15*4 clamped to 1.0


def test_reversibility_low_for_hard_to_undo():
    # schema + migration + database + format + persisted = 5 irreversible hits.
    score = features.reversibility('change the persisted database schema migration format')
    assert score == 0.0  # 0.5 - 0.18*5 clamped to 0.0


def test_reversibility_neutral_baseline():
    assert features.reversibility('which one do you prefer') == pytest.approx(0.5)


# ─── scope ───────────────────────────────────────────────────────────────────

def test_scope_wide_pushes_up():
    # all + across + system-wide = 3 wide hits → 0.3 + 0.15*3 = 0.75.
    assert features.scope('change all modules across the system-wide layer') == pytest.approx(0.75)


def test_scope_narrow_pushes_down():
    # single + local + isolated narrow → below the 0.3 baseline.
    assert features.scope('a single isolated local helper') < 0.3


# ─── risk_reward ─────────────────────────────────────────────────────────────

def test_risk_reward_counts_framing():
    # risk + security + tradeoff = 3 distinct → 0.2 * 3 = 0.6.
    assert features.risk_reward('this is a security risk with a tradeoff') == pytest.approx(0.6)


def test_risk_reward_zero_when_neutral():
    assert features.risk_reward('which color for the icon') == 0.0


# ─── prd_constrained ─────────────────────────────────────────────────────────

def test_prd_constrained_true_on_overlap():
    assert features.prd_constrained(
        'Which state library?',
        options=['Riverpod', 'Bloc'],
        prd_text='The app uses Riverpod for state management.',
    ) is True


def test_prd_constrained_false_without_overlap_or_prd():
    assert features.prd_constrained('q', options=['Riverpod'], prd_text=None) is False
    assert features.prd_constrained('q', options=['Riverpod'], prd_text='unrelated text') is False


def test_prd_constrained_ignores_stopwords():
    # The only shared token is the stopword "the" → must NOT count as constraint.
    assert features.prd_constrained(
        'q', options=['the'], prd_text='the spec') is False


# ─── stack_idiomatic_choice ──────────────────────────────────────────────────

def test_stack_idiomatic_choice_picks_conventional_option():
    chosen = features.stack_idiomatic_choice(
        'Which router?',
        options=['hand-rolled navigator', 'go_router (the recommended option)'],
    )
    assert chosen == 'go_router (the recommended option)'


def test_stack_idiomatic_choice_empty_on_tie_or_no_signal():
    assert features.stack_idiomatic_choice('q', options=['foo', 'bar']) == ''
    # Two options both idiomatic → ambiguous → "".
    assert features.stack_idiomatic_choice(
        'q', options=['the standard one', 'the canonical one']) == ''


# ─── aggregate extractors + invariants ───────────────────────────────────────

def test_extract_features_shape_and_bounds():
    block = features.extract_features(
        'Should we change the public API schema across all modules?',
        options=['yes', 'no'],
        prd_text='The public API schema is fixed.',
    )
    assert set(block) == {
        'reversibility', 'scope', 'risk_reward', 'prd_constrained',
        'stack_idiomatic_choice',
    }
    for key in ('reversibility', 'scope', 'risk_reward'):
        assert 0.0 <= block[key] <= 1.0
    assert isinstance(block['prd_constrained'], bool)
    assert isinstance(block['stack_idiomatic_choice'], str)


def test_extract_wraps_category_and_features():
    out = features.extract('rename the variable', options=['a', 'b'])
    assert out['category'] in features.CATEGORIES
    assert set(out['features']) == {
        'reversibility', 'scope', 'risk_reward', 'prd_constrained',
        'stack_idiomatic_choice',
    }


def test_extraction_is_deterministic():
    q = 'Which migration strategy across the whole database schema?'
    opts = ['online', 'offline']
    first = features.extract(q, opts, prd_text='migrate the database online')
    for _ in range(5):
        assert features.extract(q, opts, prd_text='migrate the database online') == first


def test_floats_rounded_to_four_places():
    block = features.extract_features('a single isolated helper rename')
    for key in ('reversibility', 'scope', 'risk_reward'):
        assert round(block[key], 4) == block[key]
