"""T-AP2-RC2 — `mcp_opt_ins` elements become objects (PRD §8.3).

Exit criteria from tracker:
- unit test handles both forms (string-only legacy entries + dict entries)
- migration runs cleanly on synthetic fixtures

The migration here is `upgrade_opt_ins_in_place()` — a canonicalizer that
converts every legacy string opt-in (the S2-era persisted form) into the
new dict form `{"name": ..., "status": "active"}` so the reconciler can
mutate per-MCP status fields (PRD §8.3 references the new shape directly:
`user.mcp_opt_ins[mcp_name].status = "provisioning_failed"`).

Reads continue to accept BOTH forms via `opt_ins_as_strings()` /
`opt_ins_as_entries()` (test coverage in test_agent_settings_part2.py).
Writes (status updates) go through `set_opt_in_status()` which upgrades
on the fly. Backward-compat is non-negotiable: a settings file written by
an S2-era image must still load and behave correctly in an RC2-era image
without an explicit upgrade pass.
"""
from __future__ import annotations

import copy
import json

import pytest

from openhands.app_server.agent_settings_part2 import (
    DEFAULT_OPT_IN_STATUS,
    McpOptInEntry,
    normalize_agent_settings,
    opt_ins_as_entries,
    opt_ins_as_strings,
    set_opt_in_status,
    upgrade_opt_ins_in_place,
)


# ─── 1. The mandatory both-forms exit criterion ──────────────────────────────


def test_upgrade_string_only_fixture_to_dict_form():
    """Pre-RC2 S2-era fixture (strings only) → canonical dict form."""
    opt_ins = ["sentinel", "obsidian", "mempalace"]
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    assert upgrades == 3
    assert opt_ins == [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "active"},
        {"name": "mempalace", "status": "active"},
    ]


def test_upgrade_dict_form_fixture_is_noop():
    """Already-canonical dicts are bitwise-identical after upgrade."""
    opt_ins = [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "provisioning"},
    ]
    before = copy.deepcopy(opt_ins)
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    assert upgrades == 0
    assert opt_ins == before


def test_upgrade_mixed_fixture():
    """Transition-era array: some string entries, some dict entries."""
    opt_ins = [
        "sentinel",
        {"name": "obsidian", "status": "provisioning"},
        "mempalace",
        {"name": "playwright", "status": "provisioning_failed"},
    ]
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    assert upgrades == 2  # sentinel + mempalace upgraded
    assert opt_ins == [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "provisioning"},
        {"name": "mempalace", "status": "active"},
        {"name": "playwright", "status": "provisioning_failed"},
    ]


def test_upgrade_fills_missing_status_on_dict_entry():
    """A dict missing `status` is treated as legacy and filled with `active`."""
    opt_ins = [{"name": "sentinel"}]
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    assert upgrades == 1
    assert opt_ins == [{"name": "sentinel", "status": "active"}]


def test_upgrade_preserves_explicit_status_on_dict_entry():
    """Existing status is NEVER coerced to the default."""
    opt_ins = [{"name": "sentinel", "status": "archiving"}]
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    assert upgrades == 0
    assert opt_ins == [{"name": "sentinel", "status": "archiving"}]


def test_upgrade_drops_invalid_entries():
    """Garbage entries (no name, wrong type) are dropped without raising."""
    opt_ins = [
        "sentinel",
        {"name": "obsidian", "status": "active"},
        {"status": "active"},  # no name
        42,
        None,
        {"name": 99, "status": "active"},  # non-string name
        {"name": "", "status": "active"},  # empty name
    ]
    upgrades = upgrade_opt_ins_in_place(opt_ins)
    # 1 upgrade (sentinel str→dict) + 5 drops
    assert upgrades == 6
    assert opt_ins == [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "active"},
    ]


# ─── 2. Idempotency — a second pass yields no further changes ───────────────


def test_upgrade_is_idempotent():
    opt_ins = ["sentinel", "obsidian", "mempalace"]
    first_pass = upgrade_opt_ins_in_place(opt_ins)
    snapshot = copy.deepcopy(opt_ins)
    second_pass = upgrade_opt_ins_in_place(opt_ins)
    assert first_pass == 3
    assert second_pass == 0
    assert opt_ins == snapshot


def test_upgrade_mutates_in_place_not_returns_new_list():
    """Caller-held list reference stays valid (reconciler aliasing contract)."""
    opt_ins = ["sentinel"]
    alias = opt_ins
    upgrade_opt_ins_in_place(opt_ins)
    assert alias is opt_ins
    assert alias == [{"name": "sentinel", "status": "active"}]


def test_upgrade_handles_empty_and_non_list():
    """Defensive: None, int, dict, str inputs return 0 without crashing."""
    empty: list = []
    assert upgrade_opt_ins_in_place(empty) == 0
    assert empty == []
    assert upgrade_opt_ins_in_place(None) == 0  # type: ignore[arg-type]
    assert upgrade_opt_ins_in_place("not a list") == 0  # type: ignore[arg-type]
    assert upgrade_opt_ins_in_place({"name": "sentinel"}) == 0  # type: ignore[arg-type]


# ─── 3. set_opt_in_status — the per-name mutation API the reconciler uses ───


def test_set_status_on_dict_entry():
    opt_ins = [{"name": "sentinel", "status": "active"}]
    assert set_opt_in_status(opt_ins, "sentinel", "provisioning_failed") is True
    assert opt_ins == [{"name": "sentinel", "status": "provisioning_failed"}]


def test_set_status_upgrades_string_entry_in_place():
    """Pre-RC2 string entry gets canonicalized when status is set."""
    opt_ins = ["sentinel", "obsidian"]
    assert set_opt_in_status(opt_ins, "obsidian", "provisioning") is True
    assert opt_ins == [
        "sentinel",
        {"name": "obsidian", "status": "provisioning"},
    ]
    # The OTHER (unrelated) string entry is left untouched — set_opt_in_status
    # does NOT do a bulk upgrade. Use upgrade_opt_ins_in_place() for that.
    assert opt_ins[0] == "sentinel"


def test_set_status_returns_false_when_name_missing():
    opt_ins = [{"name": "sentinel", "status": "active"}]
    assert set_opt_in_status(opt_ins, "obsidian", "provisioning") is False
    # Untouched.
    assert opt_ins == [{"name": "sentinel", "status": "active"}]


def test_set_status_handles_empty_or_non_list():
    assert set_opt_in_status([], "sentinel", "active") is False
    assert set_opt_in_status(None, "sentinel", "active") is False  # type: ignore[arg-type]
    assert (
        set_opt_in_status("not a list", "sentinel", "active") is False  # type: ignore[arg-type]
    )


def test_set_status_rejects_empty_or_non_string_name():
    opt_ins = [{"name": "sentinel", "status": "active"}]
    assert set_opt_in_status(opt_ins, "", "active") is False
    assert set_opt_in_status(opt_ins, None, "active") is False  # type: ignore[arg-type]
    assert opt_ins == [{"name": "sentinel", "status": "active"}]


def test_set_status_first_match_wins_on_duplicates():
    """Duplicates shouldn't exist but the migration must not crash on them."""
    opt_ins = [
        {"name": "sentinel", "status": "active"},
        {"name": "sentinel", "status": "archiving"},
    ]
    assert set_opt_in_status(opt_ins, "sentinel", "provisioning_failed") is True
    # Only the first entry was updated.
    assert opt_ins[0]["status"] == "provisioning_failed"
    assert opt_ins[1]["status"] == "archiving"


# ─── 4. End-to-end "migration runs cleanly on synthetic fixtures" ───────────


def _legacy_string_form_settings() -> dict:
    """S2-era persisted settings: opt-ins as bare strings.

    Mirrors what `migrate_settings_dir()` (T-AP2-S2) writes today — the
    canonical fixture an RC2 upgrade pass would encounter on a server that
    was running pre-RC2 images.
    """
    return {
        "user_id": "joseph-lewis",
        "agent_settings": {
            "model": "claude-opus-4-7",
            "mcp_config": {"servers": {"sentinel": {"url": "http://x"}}},
            "mcp_opt_ins": ["sentinel", "obsidian", "mempalace"],
            "mcp_resources": {"sentinel": {"project_prefix": "joseph-lewis"}},
            "mcp_opt_in_history": [
                {
                    "name": "sentinel",
                    "opted_in_at": "2026-05-25T03:00:00Z",
                    "opted_out_at": None,
                }
            ],
        },
    }


def test_migration_on_legacy_fixture_upgrades_all_entries():
    """Synthetic fixture: S2-era settings → all opt-ins canonicalized."""
    settings = _legacy_string_form_settings()
    normalize_agent_settings(settings)

    upgrades = upgrade_opt_ins_in_place(settings["agent_settings"]["mcp_opt_ins"])

    assert upgrades == 3
    assert settings["agent_settings"]["mcp_opt_ins"] == [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "active"},
        {"name": "mempalace", "status": "active"},
    ]
    # Sibling fields unchanged — the upgrade is opt-ins-only.
    assert settings["agent_settings"]["mcp_resources"] == {
        "sentinel": {"project_prefix": "joseph-lewis"}
    }
    assert len(settings["agent_settings"]["mcp_opt_in_history"]) == 1


def test_migration_round_trip_through_json_persists_dict_form():
    """Serialize → deserialize: dict form survives the FileSettingsStore path."""
    settings = _legacy_string_form_settings()
    normalize_agent_settings(settings)
    upgrade_opt_ins_in_place(settings["agent_settings"]["mcp_opt_ins"])

    serialized = json.dumps(settings)
    reloaded = json.loads(serialized)

    # Re-running upgrade on the reloaded form is a no-op (idempotent across
    # the file boundary, not just in-process).
    second_pass = upgrade_opt_ins_in_place(reloaded["agent_settings"]["mcp_opt_ins"])
    assert second_pass == 0

    # And read helpers still produce the right name list from the dict form.
    assert opt_ins_as_strings(reloaded["agent_settings"]["mcp_opt_ins"]) == [
        "sentinel",
        "obsidian",
        "mempalace",
    ]


def test_migration_on_mixed_fixture_canonicalizes_without_dropping_status():
    """Mixed fixture: explicit non-default status survives the upgrade."""
    settings = {
        "agent_settings": {
            "mcp_opt_ins": [
                "sentinel",
                {"name": "obsidian", "status": "provisioning"},
                "mempalace",
            ],
        }
    }
    upgrade_opt_ins_in_place(settings["agent_settings"]["mcp_opt_ins"])
    statuses = {
        e["name"]: e["status"] for e in settings["agent_settings"]["mcp_opt_ins"]
    }
    assert statuses == {
        "sentinel": "active",
        "obsidian": "provisioning",
        "mempalace": "active",
    }


def test_migration_entries_validate_against_pydantic_model():
    """Post-upgrade entries pass the strict McpOptInEntry validator."""
    opt_ins = ["sentinel", {"name": "obsidian", "status": "archiving"}]
    upgrade_opt_ins_in_place(opt_ins)
    entries = opt_ins_as_entries(opt_ins)
    assert [e.name for e in entries] == ["sentinel", "obsidian"]
    assert [e.status for e in entries] == ["active", "archiving"]
    # And constructing the model directly from each dict element also works.
    for raw in opt_ins:
        McpOptInEntry(**raw)


# ─── 5. Pin the default-status constant (PRD §6.5 "active" semantics) ───────


def test_default_opt_in_status_is_active():
    """Pinned: new opt-ins start in `active`, not `provisioning`. PRD §6.5."""
    assert DEFAULT_OPT_IN_STATUS == "active"


# ─── 6. Property-style check: round-trip stability across both forms ────────


@pytest.mark.parametrize(
    "fixture",
    [
        ["sentinel"],
        ["sentinel", "obsidian"],
        [{"name": "sentinel", "status": "active"}],
        [
            {"name": "sentinel", "status": "provisioning"},
            {"name": "obsidian", "status": "active"},
        ],
        ["sentinel", {"name": "obsidian", "status": "provisioning"}],
        # Including legacy dict-without-status (gets filled with default).
        [{"name": "sentinel"}],
        [],
    ],
)
def test_upgrade_then_strings_then_upgrade_is_stable(fixture):
    """For each form, upgrade is idempotent AND name extraction is stable."""
    work = copy.deepcopy(fixture)
    upgrade_opt_ins_in_place(work)
    names_after = opt_ins_as_strings(work)
    snapshot = copy.deepcopy(work)
    upgrade_opt_ins_in_place(work)  # second pass
    assert work == snapshot
    assert opt_ins_as_strings(work) == names_after
