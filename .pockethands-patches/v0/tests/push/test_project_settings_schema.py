"""Validator + deep-merge tests for the Project-settings schema (PRD §3 / T-A1).

T-A1 owns the *pure logic* of the canonical project-settings blob: the default
blob (the documented default posture), a strict fail-closed validator, and the
``effective = global ← project-override`` deep-merge. The storage layer and the
HTTP surface are separate tasks, so these tests pin the validator/merge contract
directly against the stdlib-only ``project_settings_schema`` module (plus the
sibling Notify schema it delegates to) — no SQLAlchemy / FastAPI needed.

Coverage maps to the tracker acceptance criteria for this task:

- **defaults** — the documented posture: Create-PR OFF (mode merge_push),
  auto-publish OFF, protected-branch guard ON, all LLM overrides inherit (null),
  all phone-push toggles ON, no push quiet hours, canonical Notify defaults.
- **deep-merge correctness** — dicts merge key-by-key; scalars/lists/``None``
  replace; the base blob is never mutated; nested ``notify`` merges too.
- **unknown-key / bad-enum rejection** — top-level AND nested, fail-closed.

Plus delegation-to-Notify, partial-diff-stays-partial, and canonicalization.
"""
from __future__ import annotations

import pytest

from openhands.server.push.notify_settings_schema import (  # noqa: E402
    SETTINGS_VERSION as NOTIFY_SETTINGS_VERSION,
    default_settings as notify_default_settings,
)
from openhands.server.push.project_settings_schema import (  # noqa: E402
    SETTINGS_VERSION,
    ProjectSettingsError,
    canonicalize_settings,
    deep_merge,
    default_settings,
    effective_project_settings,
    merge_settings,
    validate_settings,
)


# --------------------------------------------------------------------------
# default_settings — the documented default posture (PRD §3.1)
# --------------------------------------------------------------------------

def test_default_settings_matches_schema_shape():
    d = default_settings()
    assert d["version"] == SETTINGS_VERSION
    assert d["llm"] == {
        "default_profile": None,
        "default_autopilot_profile": None,
        "autopilot_oracle_profile": None,
        "autopilot_oracle_prime_profile": None,
        "autopilot_worker_profile": None,
        "sentinel_review_profile": None,
    }
    assert d["git_publish"] == {
        "default_branch": None,
        "mode": "merge_push",
        "auto_on_finish": False,
        "allow_protected_branch": False,
    }
    assert d["push"] == {
        "autopilot_finished": True,
        "autopilot_halted": True,
        "autopilot_question": True,
        "chat_reply": True,
        "quiet_hours": None,
    }


def test_default_notify_is_the_canonical_notify_default():
    # Delegation, not a fork (PRD NG3): the notify block IS the Notify default.
    assert default_settings()["notify"] == notify_default_settings()


def test_default_posture_create_pr_off_autopublish_off_guard_on():
    # AC-A4: Create PR OFF, auto-publish OFF, protected-branch guard ON.
    g = default_settings()["git_publish"]
    assert g["mode"] == "merge_push"          # Create PR is the opt-in exception
    assert g["auto_on_finish"] is False       # explicit publish by default
    assert g["allow_protected_branch"] is False  # guard ON => publish disallowed


def test_default_settings_returns_fresh_copy_each_call():
    a = default_settings()
    b = default_settings()
    assert a == b
    a["git_publish"]["auto_on_finish"] = True
    a["push"]["chat_reply"] = False
    a["notify"]["auto_push"]["enabled"] = True
    # Mutating one copy must not poison the shared default.
    assert b["git_publish"]["auto_on_finish"] is False
    assert b["push"]["chat_reply"] is True
    assert b["notify"]["auto_push"]["enabled"] is False


def test_default_blob_is_self_consistent_through_validate():
    d = default_settings()
    assert validate_settings(d) == d


def test_notify_version_assumption_holds():
    # Sanity: this schema embeds the Notify default verbatim, so the two version
    # constants are independent but the default carries Notify's own version.
    assert default_settings()["notify"]["version"] == NOTIFY_SETTINGS_VERSION


# --------------------------------------------------------------------------
# validate_settings — happy paths / partial diffs stay partial
# --------------------------------------------------------------------------

def test_partial_diff_returns_only_supplied_keys():
    out = validate_settings({"git_publish": {"mode": "create_pr"}})
    assert out == {"git_publish": {"mode": "create_pr"}}
    assert set(out) == {"git_publish"}
    assert set(out["git_publish"]) == {"mode"}


def test_validate_accepts_full_blob():
    full = default_settings()
    full["git_publish"]["auto_on_finish"] = True
    full["llm"]["default_profile"] = "fast"
    assert validate_settings(full) == full


def test_validate_accepts_null_llm_overrides():
    out = validate_settings({"llm": {"default_profile": None, "sentinel_review_profile": None}})
    assert out["llm"]["default_profile"] is None
    assert out["llm"]["sentinel_review_profile"] is None


def test_validate_accepts_named_llm_overrides():
    out = validate_settings({"llm": {"default_autopilot_profile": "opus"}})
    assert out["llm"]["default_autopilot_profile"] == "opus"


def test_validate_accepts_autopilot_worker_profile():
    """T20 — the new Worker slot is a first-class LLM override (str | None)."""
    out = validate_settings({"llm": {"autopilot_worker_profile": "fast"}})
    assert out["llm"]["autopilot_worker_profile"] == "fast"
    out_null = validate_settings({"llm": {"autopilot_worker_profile": None}})
    assert out_null["llm"]["autopilot_worker_profile"] is None


def test_validate_returns_independent_copy():
    src = {"git_publish": {"auto_on_finish": False}}
    out = validate_settings(src)
    out["git_publish"]["auto_on_finish"] = True
    assert src["git_publish"]["auto_on_finish"] is False


@pytest.mark.parametrize("mode", ["merge_push", "create_pr"])
def test_valid_publish_modes_accepted(mode):
    out = validate_settings({"git_publish": {"mode": mode}})
    assert out["git_publish"]["mode"] == mode


def test_validate_accepts_push_quiet_hours_window():
    out = validate_settings({"push": {"quiet_hours": {"start": "22:00", "end": "08:00", "tz": "UTC"}}})
    assert out["push"]["quiet_hours"] == {"start": "22:00", "end": "08:00", "tz": "UTC"}


def test_validate_accepts_null_push_quiet_hours():
    out = validate_settings({"push": {"quiet_hours": None}})
    assert out["push"]["quiet_hours"] is None


# --------------------------------------------------------------------------
# validate_settings — unknown keys (top-level + nested), fail-closed
# --------------------------------------------------------------------------

def test_unknown_top_level_key_rejected():
    with pytest.raises(ProjectSettingsError) as ei:
        validate_settings({"bogus": 1})
    assert "bogus" in str(ei.value)


def test_unknown_nested_key_in_llm_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"llm": {"default_profile": None, "made_up": "x"}})


def test_unknown_nested_key_in_git_publish_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"git_publish": {"mode": "merge_push", "force": True}})


def test_unknown_nested_key_in_push_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"autopilot_finished": True, "sms": True}})


def test_unknown_nested_key_in_push_quiet_hours_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"quiet_hours": {"start": "22:00", "weekend": False}}})


def test_unknown_nested_key_in_notify_delegated_and_rejected():
    # Delegation: a key the Notify schema doesn't know is rejected here too.
    with pytest.raises(ProjectSettingsError):
        validate_settings({"notify": {"auto_push": {"enabled": True, "force": True}}})


# --------------------------------------------------------------------------
# validate_settings — bad enum
# --------------------------------------------------------------------------

def test_bad_publish_mode_enum_rejected():
    with pytest.raises(ProjectSettingsError) as ei:
        validate_settings({"git_publish": {"mode": "rebase_yolo"}})
    assert "mode" in str(ei.value)


def test_bad_notify_enum_delegated_and_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"notify": {"commit_message": {"mode": "magic"}}})


# --------------------------------------------------------------------------
# validate_settings — type strictness (fail-closed)
# --------------------------------------------------------------------------

def test_non_dict_blob_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings([1, 2, 3])


def test_int_where_bool_expected_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"git_publish": {"auto_on_finish": 1}})


def test_int_where_push_bool_expected_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"chat_reply": 1}})


def test_non_string_llm_override_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"llm": {"default_profile": 42}})


def test_non_object_subsection_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"git_publish": "yes"})


def test_non_object_push_quiet_hours_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"quiet_hours": "later"}})


@pytest.mark.parametrize("bad", ["24:00", "7:00", "23:60", "noon", "23-00", ""])
def test_malformed_push_quiet_hours_start_rejected(bad):
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"quiet_hours": {"start": bad}}})


def test_empty_push_quiet_hours_tz_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"push": {"quiet_hours": {"tz": "  "}}})


# --------------------------------------------------------------------------
# validate_settings — version
# --------------------------------------------------------------------------

def test_unsupported_version_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"version": SETTINGS_VERSION + 1})


def test_supported_version_accepted():
    out = validate_settings({"version": SETTINGS_VERSION})
    assert out["version"] == SETTINGS_VERSION


def test_bool_version_rejected():
    with pytest.raises(ProjectSettingsError):
        validate_settings({"version": True})


# --------------------------------------------------------------------------
# deep_merge — correctness
# --------------------------------------------------------------------------

def test_deep_merge_recurses_into_nested_dicts():
    base = {"git_publish": {"mode": "merge_push", "auto_on_finish": False}}
    override = {"git_publish": {"auto_on_finish": True}}
    merged = deep_merge(base, override)
    assert merged == {"git_publish": {"mode": "merge_push", "auto_on_finish": True}}


def test_deep_merge_scalar_replaces():
    merged = deep_merge({"git_publish": {"mode": "merge_push"}}, {"git_publish": {"mode": "create_pr"}})
    assert merged["git_publish"]["mode"] == "create_pr"


def test_deep_merge_none_replaces():
    base = {"git_publish": {"default_branch": "dev"}}
    merged = deep_merge(base, {"git_publish": {"default_branch": None}})
    assert merged["git_publish"]["default_branch"] is None


def test_deep_merge_adds_new_keys():
    merged = deep_merge({"a": 1}, {"b": 2})
    assert merged == {"a": 1, "b": 2}


def test_deep_merge_does_not_mutate_base():
    base = {"git_publish": {"auto_on_finish": False}}
    deep_merge(base, {"git_publish": {"auto_on_finish": True}})
    assert base["git_publish"]["auto_on_finish"] is False


def test_deep_merge_recurses_into_notify_subobject():
    base = default_settings()
    merged = deep_merge(base, {"notify": {"auto_push": {"enabled": True}}})
    assert merged["notify"]["auto_push"]["enabled"] is True
    # Sibling Notify fields preserved.
    assert merged["notify"]["auto_push"]["remote"] == "origin"


# --------------------------------------------------------------------------
# effective_project_settings / merge_settings — global ← override (G3)
# --------------------------------------------------------------------------

def test_effective_no_override_returns_global_copy():
    g = default_settings()
    eff = effective_project_settings(g, None)
    assert eff == g
    assert eff is not g
    eff["git_publish"]["auto_on_finish"] = True
    assert g["git_publish"]["auto_on_finish"] is False


def test_effective_empty_override_is_noop():
    g = default_settings()
    assert effective_project_settings(g, {}) == g


def test_effective_applies_override_keeps_siblings():
    g = default_settings()
    eff = effective_project_settings(
        g, {"git_publish": {"mode": "create_pr", "default_branch": "main"}}
    )
    assert eff["git_publish"]["mode"] == "create_pr"
    assert eff["git_publish"]["default_branch"] == "main"
    # Untouched siblings inherited from global.
    assert eff["git_publish"]["auto_on_finish"] is False
    # Global blob untouched.
    assert g["git_publish"]["mode"] == "merge_push"


def test_merge_settings_is_alias_of_effective():
    g = default_settings()
    override = {"push": {"chat_reply": False}}
    assert merge_settings(g, override) == effective_project_settings(g, override)


# --------------------------------------------------------------------------
# canonicalize_settings
# --------------------------------------------------------------------------

def test_canonicalize_fills_full_blob_from_partial():
    out = canonicalize_settings({"git_publish": {"mode": "create_pr"}})
    assert set(out) == {"version", "llm", "git_publish", "notify", "push"}
    assert out["git_publish"]["mode"] == "create_pr"
    # Defaults carried through.
    assert out["git_publish"]["auto_on_finish"] is False
    assert out["push"]["autopilot_finished"] is True
    assert out["version"] == SETTINGS_VERSION


def test_canonicalize_always_stamps_current_version():
    out = canonicalize_settings({"version": SETTINGS_VERSION})
    assert out["version"] == SETTINGS_VERSION


def test_canonicalize_rejects_invalid_input():
    with pytest.raises(ProjectSettingsError):
        canonicalize_settings({"git_publish": {"mode": "nope"}})
