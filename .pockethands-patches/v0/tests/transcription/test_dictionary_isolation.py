"""Per-user dictionary isolation — the non-negotiable rule-3 test (PRD §2.5).

This is the centerpiece for acceptance criterion 4: *"Two users NEVER see each
other's dictionary or conversation context."* It exercises the pure-Python
``dictionary`` + ``context`` modules directly (no FastAPI), so it RUNS — and must
be GREEN — in the local Ralph shell, not just on the deployed image.

The guarantee under test: every dictionary function is keyed on the JWT ``sub``
and touches ONLY that user's filesystem path. There is no code path that lists
all users, merges, or seeds one user from another.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from openhands.server.transcription import context, dictionary

USER_A = 'github:42229769'  # Joseph
USER_B = 'github:99999999'  # brand-new user


@pytest.fixture(autouse=True)
def _isolated_state(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    """Point the per-user state root at a throwaway tmp dir for every test."""
    monkeypatch.setenv(dictionary.STATE_DIR_ENV, str(tmp_path))


def test_terms_land_in_per_user_paths(tmp_path: Path) -> None:
    """User A's and user B's dictionaries are physically separate files."""
    dictionary.add_term(USER_A, 'handleUserAuthCallback')
    dictionary.add_term(USER_B, 'totallyDifferentSymbol')

    path_a = tmp_path / 'users' / 'github-42229769' / 'transcription_dictionary.json'
    path_b = tmp_path / 'users' / 'github-99999999' / 'transcription_dictionary.json'
    assert path_a.exists()
    assert path_b.exists()
    assert path_a != path_b


def test_user_b_never_sees_user_a_terms() -> None:
    """A writes terms; B's dictionary read returns NONE of them (no bleed)."""
    dictionary.add_term(USER_A, 'handleUserAuthCallback')
    dictionary.add_term(USER_A, 'pubspec.yaml')

    a_terms = dictionary.load_user_dictionary(USER_A)
    b_terms = dictionary.load_user_dictionary(USER_B)

    assert 'handleUserAuthCallback' in a_terms
    assert b_terms == []  # brand-new user starts empty
    assert not (set(a_terms) & set(b_terms))


def test_context_prompt_does_not_cross_users() -> None:
    """The built Whisper prompt for B contains none of A's learned terms."""
    dictionary.add_term(USER_A, 'SecretSymbolFromUserA')

    prompt_b = context.build_context_prompt(
        user_id=USER_B,
        conversation_id=None,
        cursor_context=None,
        dictionary=dictionary.load_user_dictionary(USER_B),
    )
    assert 'SecretSymbolFromUserA' not in prompt_b

    prompt_a = context.build_context_prompt(
        user_id=USER_A,
        conversation_id=None,
        cursor_context=None,
        dictionary=dictionary.load_user_dictionary(USER_A),
    )
    assert 'SecretSymbolFromUserA' in prompt_a


def test_weight_increments_per_user_only() -> None:
    """Repeating a term raises only that user's weight; the other is untouched."""
    dictionary.add_term(USER_A, 'gitDiff')
    dictionary.add_term(USER_A, 'gitDiff')
    dictionary.add_term(USER_B, 'gitDiff')

    # Both have the term, but B's single write never inherited A's count.
    assert dictionary.load_user_dictionary(USER_A) == ['gitDiff']
    assert dictionary.load_user_dictionary(USER_B) == ['gitDiff']
    # Distinct files prove the counts are independent.
    a_path = dictionary._dictionary_path(USER_A)
    b_path = dictionary._dictionary_path(USER_B)
    assert dictionary._read_weights(a_path)['gitDiff'] == 2
    assert dictionary._read_weights(b_path)['gitDiff'] == 1


def test_correction_records_the_corrected_term() -> None:
    dictionary.record_correction(USER_A, 'handle user auth', 'handleUserAuth')
    assert 'handleUserAuth' in dictionary.load_user_dictionary(USER_A)


@pytest.mark.parametrize('bad_id', ['', None, '../escape', '/etc/passwd', 123])
def test_unsafe_ids_touch_no_disk(bad_id) -> None:
    """An unsafe/blank id reads empty and writes nothing — no path traversal."""
    assert dictionary.load_user_dictionary(bad_id) == []
    assert dictionary.add_term(bad_id, 'x') is False


def test_sanitizer_maps_sub_to_safe_id() -> None:
    assert dictionary._sanitize_user_safe_id('github:42229769') == 'github-42229769'
    assert dictionary._sanitize_user_safe_id('../../etc') != '../../etc'
