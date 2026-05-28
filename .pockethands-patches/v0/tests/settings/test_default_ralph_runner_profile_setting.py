"""Server-side test for the per-user "Default Ralph Wiggums Loop Model" setting.

MULTI_MODEL_RUNNER PRD §10.5 (file named exactly as the PRD calls it,
``test_default_ralph_runner_profile_setting.py``).

Exit criterion from the tracker / §10.5:
- Round-trip the ``default_ralph_runner_profile`` field through GET → PUT → GET
  for a user.
- Verify isolation between two users (Alice sets X, Bob sets Y, Alice still
  reads X).

Path note: PRD §13 names the path ``tests/server/...``, but this repo has no
``tests/server/`` harness — server-side tests live under
``.pockethands-patches/v0/tests/<area>/`` with a per-dir ``conftest.py`` that
puts the v0 root on ``sys.path``. The setting is an ``agent_settings`` field,
so ``tests/settings/`` (reusing the existing settings conftest) is its home.

Stdlib only (no pydantic): the accessor under test
(``openhands.app_server.ralph_runner_profile``) is dict-native because Part-1
settings ARE a plain JSON dict — so this test runs on a bare host even though
the pydantic-backed sibling settings tests cannot. Run it specifically:

    python3 -m pytest tests/settings/test_default_ralph_runner_profile_setting.py
"""
from __future__ import annotations

import json

import pytest

from openhands.app_server.ralph_runner_profile import (
    FIELD,
    InvalidUserId,
    SettingsFileCorrupted,
    get_profile_from_settings,
    normalize_profile_value,
    project_get_settings_response,
    read_user_default_profile,
    set_profile_in_settings,
    settings_diff_for_profile,
    write_user_default_profile,
)

ALICE = "github:1001"
BOB = "github:2002"


# ─── 1. The mandatory round-trip exit criterion (GET → PUT → GET) ────────────


def test_get_put_get_round_trip_for_a_user(tmp_path):
    root = tmp_path / "users"

    # GET (1) — nothing stored yet → "use the active profile" (None).
    assert read_user_default_profile(ALICE, users_root=root) is None

    # PUT — pick a profile.
    stored = write_user_default_profile(ALICE, "opus", users_root=root)
    assert stored == "opus"

    # GET (2) — the value round-trips.
    assert read_user_default_profile(ALICE, users_root=root) == "opus"

    # The on-disk shape is exactly the documented one.
    settings_file = root / ALICE / "settings.json"
    assert settings_file.exists()
    on_disk = json.loads(settings_file.read_text(encoding="utf-8"))
    assert on_disk["agent_settings"][FIELD] == "opus"


def test_put_overwrites_then_clears_to_null(tmp_path):
    root = tmp_path / "users"
    write_user_default_profile(ALICE, "opus", users_root=root)
    assert read_user_default_profile(ALICE, users_root=root) == "opus"

    # Re-PUT a different value.
    write_user_default_profile(ALICE, "gpt-4o", users_root=root)
    assert read_user_default_profile(ALICE, users_root=root) == "gpt-4o"

    # PUT null = "use my active profile".
    assert write_user_default_profile(ALICE, None, users_root=root) is None
    assert read_user_default_profile(ALICE, users_root=root) is None
    on_disk = json.loads((root / ALICE / "settings.json").read_text())
    assert on_disk["agent_settings"][FIELD] is None


# ─── 2. The mandatory isolation exit criterion (two users) ───────────────────


def test_two_user_isolation_alice_x_bob_y(tmp_path):
    """Alice sets X, Bob sets Y, Alice still reads X (separate per-user files)."""
    root = tmp_path / "users"

    write_user_default_profile(ALICE, "opus", users_root=root)
    write_user_default_profile(BOB, "gemini-1.5-pro", users_root=root)

    # Neither write disturbed the other.
    assert read_user_default_profile(ALICE, users_root=root) == "opus"
    assert read_user_default_profile(BOB, users_root=root) == "gemini-1.5-pro"

    # Bob re-picks; Alice is untouched.
    write_user_default_profile(BOB, "deepseek-chat", users_root=root)
    assert read_user_default_profile(BOB, users_root=root) == "deepseek-chat"
    assert read_user_default_profile(ALICE, users_root=root) == "opus"

    # Physically separate files under separate per-user dirs.
    assert (root / ALICE / "settings.json").exists()
    assert (root / BOB / "settings.json").exists()
    assert (root / ALICE / "settings.json") != (root / BOB / "settings.json")


# ─── 3. Never-clobber: PUT preserves sibling agent_settings keys ─────────────


def test_put_preserves_sibling_agent_settings_keys(tmp_path):
    root = tmp_path / "users"
    # Seed a realistic pre-existing settings.json (model + mcp_config + prompt).
    settings_file = root / ALICE / "settings.json"
    settings_file.parent.mkdir(parents=True, exist_ok=True)
    settings_file.write_text(
        json.dumps(
            {
                "user_id": "alice",
                "agent_settings": {
                    "model": "claude-opus-4-7",
                    "global_system_prompt": "be concise",
                    "mcp_config": {
                        "servers": [{"name": "sentinel", "command": "npx"}]
                    },
                },
            }
        ),
        encoding="utf-8",
    )

    write_user_default_profile(ALICE, "opus", users_root=root)

    on_disk = json.loads(settings_file.read_text(encoding="utf-8"))
    agent = on_disk["agent_settings"]
    # New field landed...
    assert agent[FIELD] == "opus"
    # ...and NOTHING else was clobbered.
    assert agent["model"] == "claude-opus-4-7"
    assert agent["global_system_prompt"] == "be concise"
    assert agent["mcp_config"]["servers"][0]["name"] == "sentinel"
    assert on_disk["user_id"] == "alice"


# ─── 4. Forgiving normalization (matches the Flutter parse exactly) ──────────


@pytest.mark.parametrize(
    "raw,expected",
    [
        ("opus", "opus"),
        ("  opus  ", "opus"),  # trimmed
        ("", None),
        ("   ", None),  # whitespace-only
        (None, None),
        (123, None),  # non-string
        (["opus"], None),  # non-string
    ],
)
def test_normalize_profile_value(raw, expected):
    assert normalize_profile_value(raw) == expected


def test_get_tolerates_missing_and_malformed_settings():
    assert get_profile_from_settings(None) is None
    assert get_profile_from_settings({}) is None
    assert get_profile_from_settings({"agent_settings": {}}) is None
    assert get_profile_from_settings({"agent_settings": None}) is None
    assert get_profile_from_settings({"agent_settings": {FIELD: "  "}}) is None
    assert get_profile_from_settings({"agent_settings": {FIELD: "opus"}}) == "opus"


# ─── 5. Wire-contract helpers (match iter-002's Flutter client) ──────────────


def test_settings_diff_for_profile_is_put_body_payload():
    # The Flutter updateField sends {agent_settings_diff: {<FIELD>: value}}.
    assert settings_diff_for_profile("opus") == {FIELD: "opus"}
    assert settings_diff_for_profile("  opus ") == {FIELD: "opus"}
    assert settings_diff_for_profile("") == {FIELD: None}
    assert settings_diff_for_profile(None) == {FIELD: None}


def test_project_get_response_surfaces_field_top_level():
    # The Flutter client reads the field at the TOP LEVEL of the GET response.
    stored = {"agent_settings": {"model": "m", FIELD: "opus"}}
    assert project_get_settings_response(stored) == {FIELD: "opus"}
    assert project_get_settings_response({}) == {FIELD: None}


def test_set_profile_in_settings_is_in_place_and_returns_self():
    settings: dict = {"agent_settings": {"model": "m"}}
    out = set_profile_in_settings(settings, "opus")
    assert out is settings  # in-place + return idiom
    assert settings["agent_settings"][FIELD] == "opus"
    assert settings["agent_settings"]["model"] == "m"  # sibling preserved
    # Creates agent_settings if absent.
    fresh: dict = {}
    set_profile_in_settings(fresh, "gpt-4o")
    assert fresh == {"agent_settings": {FIELD: "gpt-4o"}}


# ─── 6. Path-traversal guard (per-user isolation invariant) ──────────────────


@pytest.mark.parametrize(
    "bad",
    [
        "../../etc/passwd",
        "github:1001/../2002",
        "/abs/path",
        "github:1001\n",  # trailing newline must NOT satisfy the anchor
        "GitHub:1001",  # uppercase rejected
        "",
        None,
        12345,
    ],
)
def test_invalid_user_id_rejected_before_any_fs_io(tmp_path, bad):
    with pytest.raises(InvalidUserId):
        read_user_default_profile(bad, users_root=tmp_path)
    with pytest.raises(InvalidUserId):
        write_user_default_profile(bad, "opus", users_root=tmp_path)


# ─── 7. Corrupt file is operator-triage, never auto-clobbered ────────────────


def test_corrupt_settings_file_raises(tmp_path):
    root = tmp_path / "users"
    settings_file = root / ALICE / "settings.json"
    settings_file.parent.mkdir(parents=True, exist_ok=True)
    settings_file.write_text("{not valid json", encoding="utf-8")
    with pytest.raises(SettingsFileCorrupted):
        read_user_default_profile(ALICE, users_root=root)


def test_env_users_dir_override_resolves(tmp_path, monkeypatch):
    # With no explicit users_root, the OPENHANDS_USERS_DIR env var wins.
    monkeypatch.setenv("OPENHANDS_USERS_DIR", str(tmp_path / "envroot"))
    write_user_default_profile(ALICE, "opus")
    assert read_user_default_profile(ALICE) == "opus"
    assert (tmp_path / "envroot" / ALICE / "settings.json").exists()
