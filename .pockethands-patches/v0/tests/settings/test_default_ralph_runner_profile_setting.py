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
    ORACLE_FIELD,
    PRIME_FIELD,
    InvalidUserId,
    SettingsFileCorrupted,
    get_profile_from_settings,
    normalize_profile_value,
    project_get_settings_response,
    project_ralph_profiles_get_response,
    read_user_default_profile,
    read_user_oracle_prime_profile,
    read_user_oracle_profile,
    set_profile_in_settings,
    settings_diff_for_profile,
    write_user_default_profile,
    write_user_oracle_prime_profile,
    write_user_oracle_profile,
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


# ─── 8. Oracle profile (ORACLE_WORKER PRD §4.1 — T1) ─────────────────────────
#
# The oracle field lives in the SAME per-user agent_settings blob with the SAME
# normalization / path guard / atomic write, and is INDEPENDENT of the worker
# field. The worker field's behaviour above is unchanged.


def test_oracle_field_constant_is_the_documented_key():
    assert ORACLE_FIELD == "default_ralph_oracle_profile"
    assert ORACLE_FIELD != FIELD  # distinct key from the worker field


def test_oracle_get_put_get_round_trip(tmp_path):
    root = tmp_path / "users"

    # GET (1) — nothing stored → None = "fall back to the worker profile".
    assert read_user_oracle_profile(ALICE, users_root=root) is None

    stored = write_user_oracle_profile(ALICE, "opus-high", users_root=root)
    assert stored == "opus-high"

    # GET (2) — round-trips, and lands under the ORACLE key on disk.
    assert read_user_oracle_profile(ALICE, users_root=root) == "opus-high"
    on_disk = json.loads(
        (root / ALICE / "settings.json").read_text(encoding="utf-8")
    )
    assert on_disk["agent_settings"][ORACLE_FIELD] == "opus-high"


def test_oracle_blank_reads_back_null(tmp_path):
    root = tmp_path / "users"
    write_user_oracle_profile(ALICE, "opus-high", users_root=root)
    assert read_user_oracle_profile(ALICE, users_root=root) == "opus-high"

    # Blank / whitespace → null = "same as worker".
    assert write_user_oracle_profile(ALICE, "   ", users_root=root) is None
    assert read_user_oracle_profile(ALICE, users_root=root) is None
    on_disk = json.loads((root / ALICE / "settings.json").read_text())
    assert on_disk["agent_settings"][ORACLE_FIELD] is None


def test_oracle_is_independent_of_worker(tmp_path):
    """Setting the oracle profile must NOT touch the worker profile, and vice
    versa — both keys coexist in the same agent_settings blob (§4.1/§4.2)."""
    root = tmp_path / "users"

    write_user_default_profile(ALICE, "cheap-worker", users_root=root)
    write_user_oracle_profile(ALICE, "strong-oracle", users_root=root)

    # Both read back, each from its own key, neither clobbered the other.
    assert read_user_default_profile(ALICE, users_root=root) == "cheap-worker"
    assert read_user_oracle_profile(ALICE, users_root=root) == "strong-oracle"
    on_disk = json.loads((root / ALICE / "settings.json").read_text())
    assert on_disk["agent_settings"][FIELD] == "cheap-worker"
    assert on_disk["agent_settings"][ORACLE_FIELD] == "strong-oracle"

    # Clearing the oracle leaves the worker intact.
    write_user_oracle_profile(ALICE, None, users_root=root)
    assert read_user_oracle_profile(ALICE, users_root=root) is None
    assert read_user_default_profile(ALICE, users_root=root) == "cheap-worker"

    # ...and re-pointing the worker leaves a (re)set oracle intact.
    write_user_oracle_profile(ALICE, "strong-oracle", users_root=root)
    write_user_default_profile(ALICE, "other-worker", users_root=root)
    assert read_user_oracle_profile(ALICE, users_root=root) == "strong-oracle"
    assert read_user_default_profile(ALICE, users_root=root) == "other-worker"


def test_oracle_dict_helpers_via_field_arg():
    # The generalized helpers operate on the ORACLE key when passed ORACLE_FIELD.
    settings = {"agent_settings": {"model": "m"}}
    set_profile_in_settings(settings, "opus-high", ORACLE_FIELD)
    assert settings["agent_settings"][ORACLE_FIELD] == "opus-high"
    assert settings["agent_settings"]["model"] == "m"  # sibling preserved
    assert get_profile_from_settings(settings, ORACLE_FIELD) == "opus-high"
    # The worker field is still independently None here.
    assert get_profile_from_settings(settings, FIELD) is None

    assert settings_diff_for_profile("  opus-high ", ORACLE_FIELD) == {
        ORACLE_FIELD: "opus-high"
    }
    assert project_get_settings_response(settings, ORACLE_FIELD) == {
        ORACLE_FIELD: "opus-high"
    }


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
def test_oracle_invalid_user_id_rejected_before_any_fs_io(tmp_path, bad):
    with pytest.raises(InvalidUserId):
        read_user_oracle_profile(bad, users_root=tmp_path)
    with pytest.raises(InvalidUserId):
        write_user_oracle_profile(bad, "opus-high", users_root=tmp_path)


def test_oracle_two_user_isolation(tmp_path):
    root = tmp_path / "users"
    write_user_oracle_profile(ALICE, "opus-high", users_root=root)
    write_user_oracle_profile(BOB, "sonnet", users_root=root)
    assert read_user_oracle_profile(ALICE, users_root=root) == "opus-high"
    assert read_user_oracle_profile(BOB, users_root=root) == "sonnet"


# ─── 9. T2 — PUT agent_settings_diff → GET top-level round-trip ───────────────
#
# The exit criterion from tracker T2: a PUT
# ``{agent_settings_diff:{default_ralph_oracle_profile:"opus"}}`` round-trips
# through GET as a TOP-LEVEL ``default_ralph_oracle_profile:"opus"``, and a blank
# value reads back null. The PUT body is ``settings_diff_for_profile`` (the
# deep-merge payload), the store-side merge is ``set_profile_in_settings``
# (never clobbering siblings), and the GET top-level projection is
# ``project_ralph_profiles_get_response`` (both Ralph fields in one slice).


def _apply_put_diff(stored: dict, diff: dict) -> dict:
    """Mimic the server-side ``agent_settings_diff`` deep-merge: each key in the
    diff is set into ``agent_settings`` preserving siblings — exactly what
    ``set_profile_in_settings`` does per Ralph field."""
    for field, value in diff.items():
        set_profile_in_settings(stored, value, field)
    return stored


def test_t2_oracle_put_diff_round_trips_to_top_level_get():
    # Start from a realistic stored settings blob with unrelated siblings.
    stored = {
        "agent_settings": {
            "model": "claude-opus-4-7",
            "mcp_config": {"servers": [{"name": "sentinel"}]},
        }
    }

    # PUT {agent_settings_diff: {default_ralph_oracle_profile: "opus"}}.
    put_body = settings_diff_for_profile("opus", ORACLE_FIELD)
    assert put_body == {ORACLE_FIELD: "opus"}
    _apply_put_diff(stored, put_body)

    # GET projects the oracle field to the TOP LEVEL of the response.
    response = project_ralph_profiles_get_response(stored)
    assert response[ORACLE_FIELD] == "opus"
    # The worker field is independently surfaced (None, unset here).
    assert response[FIELD] is None
    # Siblings in agent_settings were never clobbered by the PUT.
    assert stored["agent_settings"]["model"] == "claude-opus-4-7"
    assert stored["agent_settings"]["mcp_config"]["servers"][0]["name"] == "sentinel"


def test_t2_oracle_blank_put_reads_back_null_top_level():
    stored = {"agent_settings": {ORACLE_FIELD: "opus"}}
    # PUT a blank value → normalized to null in the diff and on disk.
    _apply_put_diff(stored, settings_diff_for_profile("   ", ORACLE_FIELD))
    assert stored["agent_settings"][ORACLE_FIELD] is None
    # GET surfaces it as a top-level null.
    assert project_ralph_profiles_get_response(stored)[ORACLE_FIELD] is None


def test_t2_combined_projection_surfaces_both_fields_independently():
    # Worker + oracle set to distinct values both round-trip to top level.
    stored: dict = {"agent_settings": {"model": "m"}}
    _apply_put_diff(stored, settings_diff_for_profile("cheap-worker", FIELD))
    _apply_put_diff(stored, settings_diff_for_profile("strong-oracle", ORACLE_FIELD))

    response = project_ralph_profiles_get_response(stored)
    assert response == {
        FIELD: "cheap-worker",
        ORACLE_FIELD: "strong-oracle",
        PRIME_FIELD: None,  # prime unset here → surfaced as top-level null
    }


def test_t2_combined_projection_tolerates_empty_settings():
    # No settings at all → all three surface as top-level null (never raises).
    assert project_ralph_profiles_get_response({}) == {
        FIELD: None,
        ORACLE_FIELD: None,
        PRIME_FIELD: None,
    }
    assert project_ralph_profiles_get_response(None) == {
        FIELD: None,
        ORACLE_FIELD: None,
        PRIME_FIELD: None,
    }


def test_t2_prime_put_diff_round_trips_to_top_level_get():
    """Tracker T2 exit criterion for the PRIME field: a PUT
    ``{agent_settings_diff:{default_ralph_oracle_prime_profile:"opus"}}``
    round-trips through GET as a TOP-LEVEL ``default_ralph_oracle_prime_profile``,
    and the worker + oracle siblings are untouched by the prime PUT."""
    # Start from a realistic stored blob that ALREADY has worker + oracle set,
    # so we can prove the prime PUT leaves both untouched (T2 "worker+oracle
    # values are untouched").
    stored = {
        "agent_settings": {
            "model": "claude-opus-4-7",
            "mcp_config": {"servers": [{"name": "sentinel"}]},
            FIELD: "cheap-worker",
            ORACLE_FIELD: "mid-oracle",
        }
    }

    # PUT {agent_settings_diff: {default_ralph_oracle_prime_profile: "opus"}}.
    put_body = settings_diff_for_profile("opus", PRIME_FIELD)
    assert put_body == {PRIME_FIELD: "opus"}
    _apply_put_diff(stored, put_body)

    # GET projects the prime field to the TOP LEVEL of the response.
    response = project_ralph_profiles_get_response(stored)
    assert response[PRIME_FIELD] == "opus"
    # The worker + oracle fields are untouched by the prime PUT.
    assert response[FIELD] == "cheap-worker"
    assert response[ORACLE_FIELD] == "mid-oracle"
    # Unrelated siblings in agent_settings were never clobbered either.
    assert stored["agent_settings"]["model"] == "claude-opus-4-7"
    assert stored["agent_settings"]["mcp_config"]["servers"][0]["name"] == "sentinel"


def test_t2_prime_blank_put_reads_back_null_top_level():
    """A blank prime PUT normalizes to null on disk and surfaces as a top-level
    null on GET, without disturbing the worker/oracle siblings."""
    stored = {
        "agent_settings": {
            FIELD: "cheap-worker",
            ORACLE_FIELD: "mid-oracle",
            PRIME_FIELD: "opus",
        }
    }
    # PUT a blank value → normalized to null in the diff and on disk.
    _apply_put_diff(stored, settings_diff_for_profile("   ", PRIME_FIELD))
    assert stored["agent_settings"][PRIME_FIELD] is None
    # GET surfaces it as a top-level null; worker/oracle untouched.
    response = project_ralph_profiles_get_response(stored)
    assert response[PRIME_FIELD] is None
    assert response[FIELD] == "cheap-worker"
    assert response[ORACLE_FIELD] == "mid-oracle"


def test_t2_schema_surfaces_prime_field_top_level():
    """The overlay response schema (``server.settings.schema.UserSettings``)
    declares the prime field at the TOP LEVEL exactly like the worker + oracle
    fields, defaulting to None and round-tripping with siblings untouched."""
    pytest.importorskip("pydantic")
    from openhands.server.settings.schema import UserSettings

    # Default → None, beside the worker + oracle fields.
    s = UserSettings()
    assert s.default_ralph_oracle_prime_profile is None
    assert s.default_ralph_oracle_profile is None
    assert s.default_ralph_runner_profile is None

    # A populated round-trip surfaces the prime field and never drops the
    # worker/oracle siblings or upstream ``extra="allow"`` keys.
    raw = {
        "model": "claude-opus-4-7",
        "default_ralph_runner_profile": "cheap-worker",
        "default_ralph_oracle_profile": "mid-oracle",
        "default_ralph_oracle_prime_profile": "strong-prime",
    }
    again = UserSettings.model_validate(UserSettings.model_validate(raw).model_dump())
    assert again.default_ralph_oracle_prime_profile == "strong-prime"
    assert again.default_ralph_oracle_profile == "mid-oracle"
    assert again.default_ralph_runner_profile == "cheap-worker"
    dumped = again.model_dump()
    assert dumped["default_ralph_oracle_prime_profile"] == "strong-prime"
    assert dumped["default_ralph_oracle_profile"] == "mid-oracle"
    assert dumped["default_ralph_runner_profile"] == "cheap-worker"
    assert dumped["model"] == "claude-opus-4-7"  # extra="allow" sibling survives


def test_t2_schema_surfaces_oracle_field_top_level():
    """The overlay response schema (``server.settings.schema.UserSettings``)
    declares the oracle field at the TOP LEVEL exactly like the worker field,
    defaulting to None and round-tripping with siblings untouched."""
    pytest.importorskip("pydantic")
    from openhands.server.settings.schema import UserSettings

    # Default → None, beside the worker field.
    s = UserSettings()
    assert s.default_ralph_oracle_profile is None
    assert s.default_ralph_runner_profile is None

    # A populated round-trip surfaces the field and never drops upstream siblings.
    raw = {
        "model": "claude-opus-4-7",
        "default_ralph_runner_profile": "cheap-worker",
        "default_ralph_oracle_profile": "strong-oracle",
    }
    again = UserSettings.model_validate(UserSettings.model_validate(raw).model_dump())
    assert again.default_ralph_oracle_profile == "strong-oracle"
    assert again.default_ralph_runner_profile == "cheap-worker"
    dumped = again.model_dump()
    assert dumped["default_ralph_oracle_profile"] == "strong-oracle"
    assert dumped["model"] == "claude-opus-4-7"  # extra="allow" sibling survives


# ─── 10. Oracle Prime profile (ORACLE_PRIME PRD §4.5 — T1) ───────────────────
#
# The prime field lives in the SAME per-user agent_settings blob with the SAME
# normalization / path guard / atomic write, and is INDEPENDENT of BOTH the
# worker and oracle fields. ``None`` (blank) means "same as oracle" (§4.5),
# which itself falls back to the worker — so with nothing set all three tiers
# resolve to the user's active profile. The worker/oracle behaviour above is
# unchanged.


def test_prime_field_constant_is_the_documented_key():
    assert PRIME_FIELD == "default_ralph_oracle_prime_profile"
    assert PRIME_FIELD != FIELD  # distinct from the worker field
    assert PRIME_FIELD != ORACLE_FIELD  # distinct from the oracle field


def test_prime_get_put_get_round_trip(tmp_path):
    root = tmp_path / "users"

    # GET (1) — nothing stored → None = "fall back to the oracle profile".
    assert read_user_oracle_prime_profile(ALICE, users_root=root) is None

    stored = write_user_oracle_prime_profile(ALICE, "opus", users_root=root)
    assert stored == "opus"

    # GET (2) — round-trips, and lands under the PRIME key on disk.
    assert read_user_oracle_prime_profile(ALICE, users_root=root) == "opus"
    on_disk = json.loads(
        (root / ALICE / "settings.json").read_text(encoding="utf-8")
    )
    assert on_disk["agent_settings"][PRIME_FIELD] == "opus"


def test_prime_blank_reads_back_null(tmp_path):
    root = tmp_path / "users"
    write_user_oracle_prime_profile(ALICE, "opus", users_root=root)
    assert read_user_oracle_prime_profile(ALICE, users_root=root) == "opus"

    # Blank / whitespace → null = "same as oracle".
    assert write_user_oracle_prime_profile(ALICE, "   ", users_root=root) is None
    assert read_user_oracle_prime_profile(ALICE, users_root=root) is None
    on_disk = json.loads((root / ALICE / "settings.json").read_text())
    assert on_disk["agent_settings"][PRIME_FIELD] is None


def test_prime_is_independent_of_worker_and_oracle(tmp_path):
    """Setting the prime profile must NOT touch the worker or oracle, and vice
    versa — all THREE keys coexist independently in the same agent_settings
    blob (§4.5 / PRD §7 isolation requirement 2)."""
    root = tmp_path / "users"

    write_user_default_profile(ALICE, "cheap-worker", users_root=root)
    write_user_oracle_profile(ALICE, "mid-oracle", users_root=root)
    write_user_oracle_prime_profile(ALICE, "strong-prime", users_root=root)

    # All three read back, each from its own key; none clobbered the others.
    assert read_user_default_profile(ALICE, users_root=root) == "cheap-worker"
    assert read_user_oracle_profile(ALICE, users_root=root) == "mid-oracle"
    assert read_user_oracle_prime_profile(ALICE, users_root=root) == "strong-prime"
    on_disk = json.loads((root / ALICE / "settings.json").read_text())
    assert on_disk["agent_settings"][FIELD] == "cheap-worker"
    assert on_disk["agent_settings"][ORACLE_FIELD] == "mid-oracle"
    assert on_disk["agent_settings"][PRIME_FIELD] == "strong-prime"

    # Clearing the prime leaves the worker AND oracle intact.
    write_user_oracle_prime_profile(ALICE, None, users_root=root)
    assert read_user_oracle_prime_profile(ALICE, users_root=root) is None
    assert read_user_default_profile(ALICE, users_root=root) == "cheap-worker"
    assert read_user_oracle_profile(ALICE, users_root=root) == "mid-oracle"

    # ...and re-pointing the worker/oracle leaves a (re)set prime intact.
    write_user_oracle_prime_profile(ALICE, "strong-prime", users_root=root)
    write_user_default_profile(ALICE, "other-worker", users_root=root)
    write_user_oracle_profile(ALICE, "other-oracle", users_root=root)
    assert read_user_oracle_prime_profile(ALICE, users_root=root) == "strong-prime"
    assert read_user_default_profile(ALICE, users_root=root) == "other-worker"
    assert read_user_oracle_profile(ALICE, users_root=root) == "other-oracle"


def test_prime_dict_helpers_via_field_arg():
    # The generalized helpers operate on the PRIME key when passed PRIME_FIELD.
    settings = {"agent_settings": {"model": "m"}}
    set_profile_in_settings(settings, "opus", PRIME_FIELD)
    assert settings["agent_settings"][PRIME_FIELD] == "opus"
    assert settings["agent_settings"]["model"] == "m"  # sibling preserved
    assert get_profile_from_settings(settings, PRIME_FIELD) == "opus"
    # The worker and oracle fields are still independently None here.
    assert get_profile_from_settings(settings, FIELD) is None
    assert get_profile_from_settings(settings, ORACLE_FIELD) is None

    assert settings_diff_for_profile("  opus ", PRIME_FIELD) == {PRIME_FIELD: "opus"}
    assert project_get_settings_response(settings, PRIME_FIELD) == {
        PRIME_FIELD: "opus"
    }


def test_prime_projection_surfaces_all_three_fields_independently():
    """The combined projection now surfaces all THREE Ralph fields to the top
    level — worker, oracle, AND prime — each round-tripping independently."""
    stored: dict = {"agent_settings": {"model": "m"}}
    _apply_put_diff(stored, settings_diff_for_profile("cheap-worker", FIELD))
    _apply_put_diff(stored, settings_diff_for_profile("mid-oracle", ORACLE_FIELD))
    _apply_put_diff(stored, settings_diff_for_profile("strong-prime", PRIME_FIELD))

    response = project_ralph_profiles_get_response(stored)
    assert response == {
        FIELD: "cheap-worker",
        ORACLE_FIELD: "mid-oracle",
        PRIME_FIELD: "strong-prime",
    }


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
def test_prime_invalid_user_id_rejected_before_any_fs_io(tmp_path, bad):
    with pytest.raises(InvalidUserId):
        read_user_oracle_prime_profile(bad, users_root=tmp_path)
    with pytest.raises(InvalidUserId):
        write_user_oracle_prime_profile(bad, "opus", users_root=tmp_path)


def test_prime_two_user_isolation(tmp_path):
    root = tmp_path / "users"
    write_user_oracle_prime_profile(ALICE, "opus", users_root=root)
    write_user_oracle_prime_profile(BOB, "sonnet", users_root=root)
    assert read_user_oracle_prime_profile(ALICE, users_root=root) == "opus"
    assert read_user_oracle_prime_profile(BOB, users_root=root) == "sonnet"
