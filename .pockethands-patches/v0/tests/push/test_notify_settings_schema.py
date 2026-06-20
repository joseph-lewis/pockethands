"""Validator + deep-merge tests for the Notify settings schema (PRD §3.4 / T-S3).

T-S3 owns the *pure logic* of the canonical Notify settings blob: the default
blob, a strict fail-closed validator, and the ``global ← project-override``
deep-merge. The storage models (T-S1) and the HTTP surface (T-S4) are separate
tasks, so these tests pin the validator/merge contract directly against the
stdlib-only ``notify_settings_schema`` module — no SQLAlchemy / FastAPI needed.

Coverage maps to the tracker acceptance criteria:

- **unknown key rejected** — top-level AND nested (``kinds``, ``auto_push``,
  ``quiet_hours``, ``commit_message``).
- **bad enum rejected** — ``commit_message.mode`` outside the allowed set.
- **deep-merge correctness** — dicts merge key-by-key; scalars/lists/``None``
  replace; the base blob is never mutated.

Plus the supporting fail-closed edges (type strictness, malformed time windows,
version mismatch, partial-diff stays partial, canonicalization).
"""
from __future__ import annotations

import pytest

from openhands.server.push.notify_settings_schema import (  # noqa: E402
    SETTINGS_VERSION,
    NotifySettingsError,
    canonicalize_settings,
    deep_merge,
    default_settings,
    merge_settings,
    validate_settings,
)


# --------------------------------------------------------------------------
# default_settings
# --------------------------------------------------------------------------

def test_default_settings_matches_schema_shape():
    d = default_settings()
    assert d["version"] == SETTINGS_VERSION
    assert d["kinds"] == {
        "finished": True,
        "error": True,
        "awaiting_input": True,
        "loop_completed": True,
        "loop_halted": True,
        "git_conflict": True,
    }
    assert d["min_duration_seconds"] == 0
    assert d["quiet_hours"] == {
        "enabled": False,
        "start": "23:00",
        "end": "07:00",
        "tz": "America/Chicago",
    }
    assert d["auto_push"] == {
        "enabled": False,
        "default_branch": None,
        "allow_protected": False,
        "remote": "origin",
        "skip_git_hooks": False,
        "pull_before_push": True,
    }
    assert d["commit_message"] == {
        "mode": "auto",
        "command": None,
        "max_diff_bytes": 61440,
    }
    # Branded desktop banners ON by default (GOCODE_NOTIFY_DESKTOP PRD §3).
    assert d["desktop"] == {
        "enabled": True,
        "sound": True,
    }


def test_desktop_partial_diff_validates():
    out = validate_settings({"desktop": {"enabled": False}})
    assert out == {"desktop": {"enabled": False}}


def test_desktop_rejects_unknown_nested_key():
    import pytest

    from openhands.server.push.notify_settings_schema import NotifySettingsError

    with pytest.raises(NotifySettingsError):
        validate_settings({"desktop": {"bogus": True}})


def test_desktop_rejects_non_bool():
    import pytest

    from openhands.server.push.notify_settings_schema import NotifySettingsError

    with pytest.raises(NotifySettingsError):
        validate_settings({"desktop": {"enabled": "yes"}})


def test_default_settings_returns_fresh_copy_each_call():
    a = default_settings()
    b = default_settings()
    assert a == b
    a["auto_push"]["enabled"] = True
    a["kinds"]["error"] = False
    # Mutating one copy must not poison the shared default.
    assert b["auto_push"]["enabled"] is False
    assert b["kinds"]["error"] is True


def test_default_blob_is_self_consistent_through_validate():
    # The canonical default must pass its own validator unchanged.
    d = default_settings()
    assert validate_settings(d) == d


# --------------------------------------------------------------------------
# validate_settings — happy paths / partial diffs stay partial
# --------------------------------------------------------------------------

def test_partial_diff_returns_only_supplied_keys():
    out = validate_settings({"auto_push": {"enabled": True}})
    assert out == {"auto_push": {"enabled": True}}
    # No defaults invented; untouched top-level keys are absent.
    assert set(out) == {"auto_push"}
    assert set(out["auto_push"]) == {"enabled"}


def test_validate_accepts_full_blob():
    full = default_settings()
    full["auto_push"]["enabled"] = True
    full["min_duration_seconds"] = 30
    assert validate_settings(full) == full


def test_validate_accepts_null_default_branch_and_command():
    out = validate_settings(
        {"auto_push": {"default_branch": None}, "commit_message": {"command": None}}
    )
    assert out["auto_push"]["default_branch"] is None
    assert out["commit_message"]["command"] is None


def test_validate_returns_independent_copy():
    src = {"kinds": {"error": False}}
    out = validate_settings(src)
    out["kinds"]["error"] = True
    assert src["kinds"]["error"] is False


# --------------------------------------------------------------------------
# validate_settings — unknown keys (top-level + nested)
# --------------------------------------------------------------------------

def test_unknown_top_level_key_rejected():
    with pytest.raises(NotifySettingsError) as ei:
        validate_settings({"bogus": 1})
    assert "bogus" in str(ei.value)


def test_unknown_nested_key_in_kinds_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"kinds": {"finished": True, "made_up": True}})


def test_unknown_nested_key_in_auto_push_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"auto_push": {"enabled": True, "force": True}})


def test_unknown_nested_key_in_quiet_hours_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"quiet_hours": {"enabled": True, "weekend": False}})


def test_unknown_nested_key_in_commit_message_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"commit_message": {"mode": "auto", "temperature": 0.2}})


# --------------------------------------------------------------------------
# validate_settings — bad enum
# --------------------------------------------------------------------------

def test_bad_commit_message_mode_enum_rejected():
    with pytest.raises(NotifySettingsError) as ei:
        validate_settings({"commit_message": {"mode": "magic"}})
    assert "mode" in str(ei.value)


@pytest.mark.parametrize("mode", ["auto", "ai", "deterministic"])
def test_valid_commit_message_modes_accepted(mode):
    out = validate_settings({"commit_message": {"mode": mode}})
    assert out["commit_message"]["mode"] == mode


# --------------------------------------------------------------------------
# validate_settings — type strictness (fail-closed)
# --------------------------------------------------------------------------

def test_non_dict_blob_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings([1, 2, 3])


def test_bool_where_int_expected_rejected():
    # isinstance(True, int) is True in Python — the validator must still reject it.
    with pytest.raises(NotifySettingsError):
        validate_settings({"min_duration_seconds": True})


def test_negative_min_duration_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"min_duration_seconds": -5})


def test_int_where_bool_expected_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"kinds": {"finished": 1}})


def test_zero_max_diff_bytes_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"commit_message": {"max_diff_bytes": 0}})


def test_non_object_subsection_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"auto_push": "yes"})


def test_empty_remote_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"auto_push": {"remote": "   "}})


# --------------------------------------------------------------------------
# validate_settings — malformed time windows
# --------------------------------------------------------------------------

@pytest.mark.parametrize("bad", ["24:00", "7:00", "23:60", "noon", "23-00", ""])
def test_malformed_quiet_hours_start_rejected(bad):
    with pytest.raises(NotifySettingsError):
        validate_settings({"quiet_hours": {"start": bad}})


@pytest.mark.parametrize("good", ["00:00", "09:30", "23:59"])
def test_wellformed_quiet_hours_accepted(good):
    out = validate_settings({"quiet_hours": {"start": good, "end": good}})
    assert out["quiet_hours"]["start"] == good


def test_empty_tz_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"quiet_hours": {"tz": "  "}})


# --------------------------------------------------------------------------
# validate_settings — version
# --------------------------------------------------------------------------

def test_unsupported_version_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"version": SETTINGS_VERSION + 1})


def test_supported_version_accepted():
    out = validate_settings({"version": SETTINGS_VERSION})
    assert out["version"] == SETTINGS_VERSION


def test_bool_version_rejected():
    with pytest.raises(NotifySettingsError):
        validate_settings({"version": True})


# --------------------------------------------------------------------------
# deep_merge — correctness
# --------------------------------------------------------------------------

def test_deep_merge_recurses_into_nested_dicts():
    base = {"auto_push": {"enabled": False, "remote": "origin"}}
    override = {"auto_push": {"enabled": True}}
    merged = deep_merge(base, override)
    assert merged == {"auto_push": {"enabled": True, "remote": "origin"}}


def test_deep_merge_scalar_replaces():
    base = {"min_duration_seconds": 0}
    merged = deep_merge(base, {"min_duration_seconds": 30})
    assert merged["min_duration_seconds"] == 30


def test_deep_merge_list_replaces_not_concatenates():
    base = {"x": [1, 2, 3]}
    merged = deep_merge(base, {"x": [9]})
    assert merged["x"] == [9]


def test_deep_merge_none_replaces():
    base = {"auto_push": {"default_branch": "dev"}}
    merged = deep_merge(base, {"auto_push": {"default_branch": None}})
    assert merged["auto_push"]["default_branch"] is None


def test_deep_merge_adds_new_keys():
    merged = deep_merge({"a": 1}, {"b": 2})
    assert merged == {"a": 1, "b": 2}


def test_deep_merge_does_not_mutate_base():
    base = {"auto_push": {"enabled": False}}
    deep_merge(base, {"auto_push": {"enabled": True}})
    assert base["auto_push"]["enabled"] is False


def test_deep_merge_override_dict_does_not_alias_base():
    base = {"auto_push": {"enabled": False}}
    override = {"auto_push": {"enabled": True}, "kinds": {"error": False}}
    merged = deep_merge(base, override)
    # Mutating the result must not reach back into the override input.
    merged["kinds"]["error"] = True
    assert override["kinds"]["error"] is False


# --------------------------------------------------------------------------
# merge_settings — convenience wrapper
# --------------------------------------------------------------------------

def test_merge_settings_no_override_returns_global_copy():
    g = default_settings()
    merged = merge_settings(g, None)
    assert merged == g
    assert merged is not g
    merged["auto_push"]["enabled"] = True
    assert g["auto_push"]["enabled"] is False


def test_merge_settings_empty_override_is_noop():
    g = default_settings()
    assert merge_settings(g, {}) == g


def test_merge_settings_applies_override():
    g = default_settings()
    merged = merge_settings(g, {"auto_push": {"enabled": True, "default_branch": "dev"}})
    assert merged["auto_push"]["enabled"] is True
    assert merged["auto_push"]["default_branch"] == "dev"
    # Untouched siblings preserved from global.
    assert merged["auto_push"]["remote"] == "origin"
    # Global blob untouched.
    assert g["auto_push"]["enabled"] is False


# --------------------------------------------------------------------------
# canonicalize_settings
# --------------------------------------------------------------------------

def test_canonicalize_fills_full_blob_from_partial():
    out = canonicalize_settings({"auto_push": {"enabled": True}})
    # Every §3.4 top-level field is present.
    assert set(out) == {
        "version",
        "kinds",
        "min_duration_seconds",
        "quiet_hours",
        "auto_push",
        "commit_message",
        "desktop",
    }
    assert out["auto_push"]["enabled"] is True
    assert out["auto_push"]["remote"] == "origin"  # default carried through
    assert out["version"] == SETTINGS_VERSION


def test_canonicalize_always_stamps_current_version():
    out = canonicalize_settings({"version": SETTINGS_VERSION})
    assert out["version"] == SETTINGS_VERSION


def test_canonicalize_rejects_invalid_input():
    with pytest.raises(NotifySettingsError):
        canonicalize_settings({"commit_message": {"mode": "nope"}})
