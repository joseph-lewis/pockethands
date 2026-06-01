"""Learning-transfer regression (ORACLE_WORKER PRD §4.5 / tracker T6).

The headline guarantee of the oracle/worker model split: a user can swap their
**oracle model** (Opus → Sonnet → a local-bridge model, via the
``default_ralph_oracle_profile`` setting) WITHOUT losing the per-user confidence
engine's accumulated learning. That holds structurally because the two live in
disjoint files under the SAME ``<user_id>/`` tree and never reference each
other:

    ~/.openhands/users/<user_id>/
      oracle/decisions.jsonl   <- the learning  (store.append_decision)
      settings.json            <- the oracle MODEL selection (ralph_runner_profile)

``engine.predict`` reads ONLY the decision store (keyed by ``user_id``); it
never opens ``settings.json`` and is therefore blind to which oracle profile is
selected. These tests prove that empirically: record N decisions, capture the
``nearest_refs``, flip ``default_ralph_oracle_profile`` to a different model
name, and assert ``predict`` returns byte-identical recall — the learning is
keyed by ``user_id``, NOT by model (§4.5).

The shared :func:`users_dir` fixture (conftest) points BOTH stores at one
isolated ``OPENHANDS_USERS_DIR`` tmp tree, so the decision store and the
settings accessor resolve the same ``<user_id>/`` dir — exactly as they do in
production under the persisted ``/.openhands/users`` volume.
"""
from __future__ import annotations

from openhands.app_server import ralph_runner_profile as profile
from openhands.server.oracle import engine, store

USER = 'github:111'
Q = 'Should we use Riverpod for state management?'
OPTIONS = ['Riverpod', 'Bloc']


def _seed(n: int = 6, chosen: str = 'Riverpod') -> None:
    """Record ``n`` consistent past decisions for :data:`USER`."""
    for i in range(n):
        store.append_decision(USER, {
            'id': f'd{i}', 'ts': '2026-05-31T00:00:00Z', 'project_id': 'p',
            'question_text': Q, 'category': 'architecture',
            'answer': {'chosen': chosen}, 'answered_by': 'human',
            'oracle_predicted': '', 'oracle_confidence': 0.0,
        })


def test_predict_recall_survives_oracle_profile_change(users_dir):
    """nearest_refs / predicted / confidence are identical before and after the
    user's ``default_ralph_oracle_profile`` is swapped to a different model.

    This is the §4.5 invariant: learning is keyed by ``user_id``, NOT by the
    selected oracle model. Swapping the oracle profile changes only which LLM
    the escalation turn talks to — never the per-user recall history.
    """
    _seed()

    # Baseline recall under whatever oracle profile is active (here: unset).
    before = engine.predict(USER, {'question_text': Q, 'options': OPTIONS})
    assert before['nearest_refs'], 'expected the seeded history to surface'
    assert before['predicted'] == 'Riverpod'
    assert before['meta']['cold_start'] is False

    # Swap the ORACLE model selection: unset -> 'opus-profile' -> 'sonnet-profile'.
    # (Two writes exercise that even a profile *change*, not just a first set,
    # leaves the decision store untouched.)
    assert profile.write_user_oracle_profile(
        USER, 'opus-profile', users_root=users_dir) == 'opus-profile'
    assert profile.write_user_oracle_profile(
        USER, 'sonnet-profile', users_root=users_dir) == 'sonnet-profile'
    # The setting really moved to a DIFFERENT model than before.
    assert profile.read_user_oracle_profile(
        USER, users_root=users_dir) == 'sonnet-profile'

    # Recall is unchanged: same predicted, same confidence, same refs.
    after = engine.predict(USER, {'question_text': Q, 'options': OPTIONS})
    assert after['predicted'] == before['predicted']
    assert after['confidence'] == before['confidence']
    assert after['meta']['recall_score'] == before['meta']['recall_score']
    assert after['nearest_refs'] == before['nearest_refs']


def test_oracle_profile_write_does_not_touch_the_decision_store(users_dir):
    """Flipping the oracle profile setting writes ``settings.json`` ONLY — the
    ``decisions.jsonl`` learning log is byte-for-byte untouched."""
    _seed()
    decisions_file = store.decisions_path(USER)
    settings_file = profile._settings_path(USER, users_dir)

    # The two stores are disjoint siblings under the same <user_id>/ dir.
    assert decisions_file.parent.parent == settings_file.parent
    assert decisions_file != settings_file

    before_bytes = decisions_file.read_bytes()

    profile.write_user_oracle_profile(USER, 'opus-profile', users_root=users_dir)
    profile.write_user_oracle_profile(USER, 'sonnet-profile', users_root=users_dir)

    # The oracle MODEL setting landed in settings.json...
    assert settings_file.exists()
    # ...and the learning log is completely unchanged.
    assert decisions_file.read_bytes() == before_bytes
    assert store.read_decisions(USER)  # still readable, still N records


def test_recall_is_keyed_by_user_not_by_oracle_model(users_dir):
    """User A's recall is driven by A's OWN decisions regardless of A's oracle
    model, and a second user with a different oracle model never bleeds in
    (learning is per-``user_id``, §4.5 + the §5 isolation invariant)."""
    _seed()  # USER -> Riverpod x6

    other = 'github:222'
    for i in range(6):
        store.append_decision(other, {
            'id': f'o{i}', 'ts': '2026-05-31T00:00:00Z', 'project_id': 'p',
            'question_text': Q, 'category': 'architecture',
            'answer': {'chosen': 'Bloc'}, 'answered_by': 'human',
            'oracle_predicted': '', 'oracle_confidence': 0.0,
        })

    # Give the two users DIFFERENT oracle models.
    profile.write_user_oracle_profile(USER, 'opus-profile', users_root=users_dir)
    profile.write_user_oracle_profile(other, 'cheap-profile', users_root=users_dir)

    a = engine.predict(USER, {'question_text': Q, 'options': OPTIONS})
    b = engine.predict(other, {'question_text': Q, 'options': OPTIONS})

    # Each user's prediction follows their OWN history, not the other's model.
    assert a['predicted'] == 'Riverpod'
    assert b['predicted'] == 'Bloc'
    assert all(r['chosen'] == 'Riverpod' for r in a['nearest_refs'])
    assert all(r['chosen'] == 'Bloc' for r in b['nearest_refs'])
