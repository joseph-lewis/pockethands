"""Server-side tests for the PER_ROLE_CASCADE (Phase 2) per-role FALLBACK lists.

The Flutter client persists three ordered fallback-profile arrays into the
user's ``agent_settings`` blob:

    default_ralph_runner_fallback_profiles        (worker cascade tail)
    default_ralph_oracle_fallback_profiles        (oracle cascade tail)
    default_ralph_oracle_prime_fallback_profiles  (prime cascade tail)

The server READS them (the supervisor plumbs the worker list into the loop, and
GET ``/settings`` projects all three back to the client). These tests pin the
read + normalize + projection contract — byte-for-byte the same rule the Flutter
``_parseProfileList`` applies (trim, drop blanks/non-strings, de-dup first-wins,
preserve order).

Stdlib only (no pydantic): the accessors under test are dict-native, so this
runs on a bare host. Run it specifically:

    python3 -m pytest tests/settings/test_ralph_fallback_profiles_setting.py
"""
from __future__ import annotations

import json

import pytest

from openhands.app_server.ralph_runner_profile import (
    ORACLE_FALLBACK_FIELD,
    PRIME_FALLBACK_FIELD,
    RUNNER_FALLBACK_FIELD,
    InvalidUserId,
    get_profile_list_from_settings,
    normalize_profile_list,
    project_ralph_fallback_profiles_get_response,
    read_user_oracle_fallback_profiles,
    read_user_oracle_prime_fallback_profiles,
    read_user_runner_fallback_profiles,
)

ALICE = "github:1001"
BOB = "github:2002"


def _write_settings(root, user_id, agent_settings):
    path = root / user_id / "settings.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps({"agent_settings": agent_settings}), encoding="utf-8"
    )
    return path


# ─── 1. normalize_profile_list — the pure rule ───────────────────────────────


def test_normalize_happy_path_preserves_order():
    assert normalize_profile_list(["a", "b", "c"]) == ["a", "b", "c"]


def test_normalize_trims_and_drops_blanks():
    assert normalize_profile_list(["  a ", "", "   ", "b"]) == ["a", "b"]


def test_normalize_dedups_first_wins():
    assert normalize_profile_list(["a", "b", "a", "c", "b"]) == ["a", "b", "c"]


def test_normalize_drops_non_strings():
    assert normalize_profile_list(["a", 1, None, {"x": 1}, "b"]) == ["a", "b"]


@pytest.mark.parametrize("bad", [None, "not-a-list", 42, {"a": 1}, object()])
def test_normalize_non_list_is_empty(bad):
    assert normalize_profile_list(bad) == []


def test_normalize_returns_fresh_list_each_call():
    src = ["a"]
    out = normalize_profile_list(src)
    out.append("mutated")
    # mutating the result must not corrupt the source or a later call
    assert normalize_profile_list(src) == ["a"]


# ─── 2. get_profile_list_from_settings — dict slice ──────────────────────────


def test_get_list_from_settings_reads_field():
    settings = {
        "agent_settings": {RUNNER_FALLBACK_FIELD: ["sonnet", "haiku"]}
    }
    assert get_profile_list_from_settings(settings, RUNNER_FALLBACK_FIELD) == [
        "sonnet",
        "haiku",
    ]


def test_get_list_defaults_to_worker_field():
    settings = {"agent_settings": {RUNNER_FALLBACK_FIELD: ["a"]}}
    # default field arg is the worker fallback list
    assert get_profile_list_from_settings(settings) == ["a"]


@pytest.mark.parametrize(
    "settings",
    [
        {},
        {"agent_settings": {}},
        {"agent_settings": {RUNNER_FALLBACK_FIELD: None}},
        {"agent_settings": {RUNNER_FALLBACK_FIELD: "scalar-not-list"}},
        {"agent_settings": "not-a-dict"},
        None,
        "garbage",
    ],
)
def test_get_list_missing_or_malformed_is_empty(settings):
    assert get_profile_list_from_settings(settings, RUNNER_FALLBACK_FIELD) == []


# ─── 3. File-backed per-user reads ───────────────────────────────────────────


def test_read_worker_fallbacks_round_trip(tmp_path):
    root = tmp_path / "users"
    _write_settings(
        root, ALICE, {RUNNER_FALLBACK_FIELD: [" sonnet ", "opus", "opus"]}
    )
    # normalized on read: trimmed + de-duped, order preserved
    assert read_user_runner_fallback_profiles(ALICE, users_root=root) == [
        "sonnet",
        "opus",
    ]


def test_read_oracle_and_prime_fallbacks_independent(tmp_path):
    root = tmp_path / "users"
    _write_settings(
        root,
        ALICE,
        {
            RUNNER_FALLBACK_FIELD: ["w1"],
            ORACLE_FALLBACK_FIELD: ["o1", "o2"],
            PRIME_FALLBACK_FIELD: ["p1"],
        },
    )
    assert read_user_runner_fallback_profiles(ALICE, users_root=root) == ["w1"]
    assert read_user_oracle_fallback_profiles(ALICE, users_root=root) == [
        "o1",
        "o2",
    ]
    assert read_user_oracle_prime_fallback_profiles(
        ALICE, users_root=root
    ) == ["p1"]


def test_read_missing_file_is_empty(tmp_path):
    root = tmp_path / "users"
    assert read_user_runner_fallback_profiles(ALICE, users_root=root) == []


def test_two_user_isolation(tmp_path):
    root = tmp_path / "users"
    _write_settings(root, ALICE, {RUNNER_FALLBACK_FIELD: ["a-fb"]})
    _write_settings(root, BOB, {RUNNER_FALLBACK_FIELD: ["b-fb"]})
    assert read_user_runner_fallback_profiles(ALICE, users_root=root) == ["a-fb"]
    assert read_user_runner_fallback_profiles(BOB, users_root=root) == ["b-fb"]


@pytest.mark.parametrize(
    "bad",
    [
        "../../etc/passwd",
        "github:1001/../2002",
        "/abs/path",
        "github:1001\n",
        "GitHub:1001",
        "",
        None,
        12345,
    ],
)
def test_invalid_user_id_rejected_before_any_fs_io(tmp_path, bad):
    with pytest.raises(InvalidUserId):
        read_user_runner_fallback_profiles(bad, users_root=tmp_path)
    with pytest.raises(InvalidUserId):
        read_user_oracle_fallback_profiles(bad, users_root=tmp_path)
    with pytest.raises(InvalidUserId):
        read_user_oracle_prime_fallback_profiles(bad, users_root=tmp_path)


# ─── 4. GET /settings projection (all three lists in one slice) ──────────────


def test_projection_surfaces_all_three_lists():
    settings = {
        "agent_settings": {
            RUNNER_FALLBACK_FIELD: ["w1", "w2"],
            ORACLE_FALLBACK_FIELD: ["o1"],
            PRIME_FALLBACK_FIELD: [],
        }
    }
    assert project_ralph_fallback_profiles_get_response(settings) == {
        RUNNER_FALLBACK_FIELD: ["w1", "w2"],
        ORACLE_FALLBACK_FIELD: ["o1"],
        PRIME_FALLBACK_FIELD: [],
    }


def test_projection_unset_is_empty_lists():
    assert project_ralph_fallback_profiles_get_response({}) == {
        RUNNER_FALLBACK_FIELD: [],
        ORACLE_FALLBACK_FIELD: [],
        PRIME_FALLBACK_FIELD: [],
    }


def test_projection_none_settings_is_empty_lists():
    assert project_ralph_fallback_profiles_get_response(None) == {
        RUNNER_FALLBACK_FIELD: [],
        ORACLE_FALLBACK_FIELD: [],
        PRIME_FALLBACK_FIELD: [],
    }
