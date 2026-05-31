"""[Phase 4] Gate 4 acceptance — end-to-end Learned Oracle (PRD §5, §0.1).

This is the phase-gate test that exercises the WHOLE Phase-4 stack the way the
§5.3 driver uses it, rather than one layer at a time. The per-module unit tests
(``test_00_isolation`` / ``test_features`` / ``test_calibration`` /
``test_cold_start`` / ``test_recall``) defend each piece; this module proves
they compose into the behaviour the user asked for.

The §5.3 driver loop, modelled by :func:`_resolve` below, is:

    extract features → engine.predict → if confidence ≥
    ``oracle_autoanswer_confidence_threshold`` auto-answer with ``predicted``
    (answered_by="oracle") else escalate to the human → record EVERY resolution
    via store.append_decision + calibration.update (PRD §5.3).

The four Gate-4 acceptance bullets, each an assertion below:

  1. With seeded per-user history, a repeated-category question is auto-answered
     ≥ threshold in the user's LEARNED STYLE (``predicted`` == the option the
     user has consistently chosen) and the auto-answer is RECORDED (decisions
     log + calibration both grow).
  2. A novel / high-scope question stays BELOW threshold → the driver escalates
     (asks the human) instead of auto-answering.
  3. User A's and user B's oracle stores are provably isolated — A's seeded
     history never lifts B's confidence and B's auto-answer never lands in A's
     log.
  4. ``server pytest green`` — this module passing IS that bullet.

Determinism is inherited from the engine (hashed local embedding, no
clock/network), so the confidence numbers asserted here reproduce across hosts.
"""
from __future__ import annotations

from openhands.server.oracle import calibration, engine, store

#: PRD §0.1 ``oracle_autoanswer_confidence_threshold`` default — the gate the
#: §5.3 driver compares against. Pinned here so the acceptance test fails loudly
#: if the documented default ever drifts away from the engine's.
THRESHOLD = 0.85

USER_A = 'github:111'
USER_B = 'github:222'

#: A naming question the user has been asked (and answered) many times before.
SEED_Q = 'What should we name the internal helper variable for the local cache?'
SEED_OPTIONS = ['snake_case (idiomatic)', 'camelCase']
SEED_CHOICE = 'snake_case (idiomatic)'

#: A genuinely novel, wide-blast-radius question the user has NO history for.
NOVEL_Q = (
    'Should we change the entire production database schema migration across '
    'all services?'
)
NOVEL_OPTIONS = ['migrate everything now', 'defer']


def _decision_record(qid: str, question_text: str, chosen: str, *,
                     category: str, options: list, answered_by: str,
                     oracle_predicted: str, oracle_confidence: float,
                     human_overrode: bool) -> dict:
    """A full §5.1 decision record (the shape store/calibration persist)."""
    return {
        'id': qid,
        'ts': '2026-05-31T00:00:00Z',
        'project_id': 'proj_gate4',
        'question_text': question_text,
        'category': category,
        'options_presented': options,
        'features': {},
        'answer': {'chosen': chosen, 'free_text': None},
        'answered_by': answered_by,
        'oracle_predicted': oracle_predicted,
        'oracle_confidence': oracle_confidence,
        'human_overrode': human_overrode,
        'embedding_ref': None,
    }


def _seed_consistent_history(user_id: str, n: int = 8) -> None:
    """Seed ``n`` consistent, oracle-agreed naming resolutions for ``user_id``.

    Each is human-answered ground truth that the oracle ALSO predicted correctly
    (``human_overrode=False``), so the user's per-category agreement rate and
    overall calibration both climb toward 1.0 — exactly the "learned style"
    signal §5.2 says should let the oracle start auto-answering.
    """
    for i in range(n):
        rec = _decision_record(
            f'seed{i}', SEED_Q, SEED_CHOICE,
            category='naming', options=SEED_OPTIONS, answered_by='human',
            oracle_predicted=SEED_CHOICE, oracle_confidence=0.9,
            human_overrode=False,
        )
        store.append_decision(user_id, rec)
        calibration.update(user_id, rec, ts='2026-05-31T00:00:00Z')


def _resolve(user_id: str, question: dict, *, threshold: float = THRESHOLD,
             round_id: str) -> dict:
    """Model the §5.3 driver: predict → auto-answer-or-escalate → record.

    Returns ``{predicted, confidence, answered_by, recorded}``. When confidence
    clears ``threshold`` the prediction is auto-answered (``answered_by="oracle"``)
    and the resolution is recorded; otherwise the driver escalates to the human
    (``answered_by="human"``) — here we model the escalation as "asked, not
    auto-answered" and do NOT fabricate a human answer.
    """
    out = engine.predict(user_id, question, threshold=threshold)
    auto = out['confidence'] >= threshold
    if auto:
        rec = _decision_record(
            round_id, question['question_text'], out['predicted'],
            category=out['meta']['category'],
            options=question.get('options', []), answered_by='oracle',
            oracle_predicted=out['predicted'],
            oracle_confidence=out['confidence'], human_overrode=False,
        )
        store.append_decision(user_id, rec)
        calibration.update(user_id, rec, ts='2026-05-31T00:00:00Z')
    return {
        'predicted': out['predicted'],
        'confidence': out['confidence'],
        'answered_by': 'oracle' if auto else 'human',
        'recorded': auto,
        'meta': out['meta'],
    }


def test_default_threshold_matches_prd_0_1():
    """The engine's documented default IS the §0.1 named knob (0.85)."""
    assert engine.DEFAULT_THRESHOLD == THRESHOLD


def test_seeded_repeat_question_is_auto_answered_in_learned_style_and_recorded(
        users_dir):
    """Bullet 1: warm history → auto-answer ≥ threshold in the user's style."""
    _seed_consistent_history(USER_A)
    before = len(store.read_decisions(USER_A))

    res = _resolve(USER_A, {'question_text': SEED_Q, 'options': SEED_OPTIONS},
                   round_id='round_repeat')

    # Auto-answered ABOVE threshold...
    assert res['confidence'] >= THRESHOLD
    assert res['answered_by'] == 'oracle'
    assert res['meta']['cold_start'] is False
    # ...in the user's LEARNED STYLE (the option they consistently chose)...
    assert res['predicted'] == SEED_CHOICE
    # ...and RECORDED (decision log grows by exactly the one auto-answer)...
    after = store.read_decisions(USER_A)
    assert len(after) == before + 1
    last = after[-1]
    assert last['id'] == 'round_repeat'
    assert last['answered_by'] == 'oracle'
    assert last['oracle_predicted'] == SEED_CHOICE
    # ...and the calibration log counted the resolution.
    cal = calibration.load(USER_A)
    assert cal['overall']['resolved'] == before + 1


def test_novel_high_scope_question_stays_below_threshold_and_escalates(users_dir):
    """Bullet 2: a novel, wide-blast-radius question asks instead of auto-answering."""
    _seed_consistent_history(USER_A)
    before = len(store.read_decisions(USER_A))

    res = _resolve(USER_A, {'question_text': NOVEL_Q, 'options': NOVEL_OPTIONS},
                   round_id='round_novel')

    assert res['confidence'] < THRESHOLD
    assert res['answered_by'] == 'human'   # escalated, not auto-answered
    assert res['recorded'] is False
    # An escalated (un-auto-answered) question must NOT have been recorded as a
    # resolution by the driver — the human still owes an answer.
    assert len(store.read_decisions(USER_A)) == before


def test_user_stores_are_provably_isolated_end_to_end(users_dir):
    """Bullet 3: A's learned history never leaks into B's predict or store."""
    _seed_consistent_history(USER_A)

    # B has ZERO history → the SAME repeated question must stay cold + capped
    # for B (A's confidence never bleeds across users).
    b_out = engine.predict(USER_B, {'question_text': SEED_Q, 'options': SEED_OPTIONS})
    assert b_out['meta']['cold_start'] is True
    assert b_out['confidence'] <= engine.COLD_START_CEILING
    assert b_out['confidence'] < THRESHOLD
    assert b_out['nearest_refs'] == []          # cannot see A's decisions

    # A auto-answers (warm); the record lands ONLY in A's store.
    _resolve(USER_A, {'question_text': SEED_Q, 'options': SEED_OPTIONS},
             round_id='round_a_only')
    a_ids = {r['id'] for r in store.read_decisions(USER_A)}
    b_ids = {r['id'] for r in store.read_decisions(USER_B)}
    assert 'round_a_only' in a_ids
    assert 'round_a_only' not in b_ids
    assert b_ids == set()                       # B's store is still empty

    # Paths are disjoint and neither contains the other's id.
    assert USER_A in str(store.decisions_path(USER_A))
    assert USER_B not in str(store.decisions_path(USER_A))


def test_repeated_resolutions_keep_predicting_the_learned_choice(users_dir):
    """Bullet 1, durability: auto-answering more only reinforces the style.

    After the oracle auto-answers, its own resolution is recorded too; a second
    pass over the same question must still predict the learned choice ≥ threshold
    (the loop does not destabilise itself by learning from its own answers).
    """
    _seed_consistent_history(USER_A)
    first = _resolve(USER_A, {'question_text': SEED_Q, 'options': SEED_OPTIONS},
                     round_id='r1')
    second = _resolve(USER_A, {'question_text': SEED_Q, 'options': SEED_OPTIONS},
                      round_id='r2')
    assert first['predicted'] == second['predicted'] == SEED_CHOICE
    assert first['confidence'] >= THRESHOLD
    assert second['confidence'] >= THRESHOLD
