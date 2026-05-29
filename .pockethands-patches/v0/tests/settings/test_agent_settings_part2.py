"""Tests for Part 2 agent_settings additions (T-AP2-S1, PRD §7).

Exit criteria from tracker:
- pytest tests/settings/ GREEN
- a pre-Part-2 settings JSON fixture loads without crash
"""
from __future__ import annotations

import json

import pytest
from pydantic import ValidationError

from openhands.app_server.agent_settings_part2 import (
    DbmcpProjectEntry,
    McpOptInEntry,
    McpOptInHistoryEntry,
    PART2_FIELDS,
    add_remote_mcp_server,
    normalize_agent_settings,
    opt_ins_as_entries,
    opt_ins_as_strings,
)


# ─── 1. The mandatory backward-compat exit criterion ─────────────────────────


def test_pre_part2_fixture_loads_without_crash():
    """A pre-Part-2 settings JSON (no `mcp_opt_ins`) loads via normalize."""
    pre_part2 = {
        "user_id": "joseph-lewis",
        "github_id": "12345",
        "agent_settings": {
            "model": "claude-opus-4-7",
            "llm_api_key": "sk-redacted",
            "mcp_config": {
                "servers": [
                    {"name": "sentinel", "command": "npx", "args": [], "env": {}},
                    {"name": "obsidian", "command": "npx", "args": [], "env": {}},
                ]
            },
        },
    }
    out = normalize_agent_settings(pre_part2)

    # No crash; identity preserved (in-place mutation)
    assert out is pre_part2
    # Part 2 fields exist with sensible defaults
    assert out["agent_settings"]["mcp_opt_ins"] == []
    assert out["agent_settings"]["mcp_resources"] == {}
    assert out["agent_settings"]["mcp_opt_in_history"] == []
    # Part 1 fields untouched
    assert out["agent_settings"]["model"] == "claude-opus-4-7"
    assert len(out["agent_settings"]["mcp_config"]["servers"]) == 2


def test_pre_part2_fixture_round_trips_through_json():
    """Settings still serializable as JSON after normalize (no Pydantic objects leak)."""
    pre = {"agent_settings": {"model": "m", "mcp_config": {"servers": []}}}
    out = normalize_agent_settings(pre)
    serialized = json.dumps(out)
    reloaded = json.loads(serialized)
    assert reloaded["agent_settings"]["mcp_opt_ins"] == []
    assert reloaded["agent_settings"]["mcp_resources"] == {}
    assert reloaded["agent_settings"]["mcp_opt_in_history"] == []


# ─── 2. Idempotency / preservation of existing data ──────────────────────────


def test_normalize_is_idempotent():
    pre = {"agent_settings": {"mcp_config": {}}}
    once = normalize_agent_settings(pre)
    snapshot = json.dumps(once)
    twice = normalize_agent_settings(once)
    assert json.dumps(twice) == snapshot


def test_normalize_preserves_existing_part2_fields():
    settings = {
        "agent_settings": {
            "mcp_opt_ins": ["sentinel", "obsidian"],
            "mcp_resources": {
                "obsidian": {"vault_path": "joseph-lewisDefault", "size_bytes": 0},
                "mempalace": {"palace_path": "/data/mempalace/joseph-lewis/palace.db"},
            },
            "mcp_opt_in_history": [
                {
                    "name": "obsidian",
                    "opted_in_at": "2026-05-25T03:00:00Z",
                    "opted_out_at": None,
                }
            ],
        }
    }
    out = normalize_agent_settings(settings)
    assert out["agent_settings"]["mcp_opt_ins"] == ["sentinel", "obsidian"]
    assert (
        out["agent_settings"]["mcp_resources"]["obsidian"]["vault_path"]
        == "joseph-lewisDefault"
    )
    assert len(out["agent_settings"]["mcp_opt_in_history"]) == 1


# ─── 3. Edge cases on the top-level shape ────────────────────────────────────


def test_normalize_no_agent_settings_key():
    """Settings dict with no `agent_settings` key is returned unchanged."""
    settings = {"user_id": "joseph-lewis"}
    out = normalize_agent_settings(settings)
    assert out == {"user_id": "joseph-lewis"}


def test_normalize_agent_settings_not_a_dict():
    """agent_settings=None or wrong type is left alone (caller's shape preserved)."""
    s1 = {"agent_settings": None}
    assert normalize_agent_settings(s1) == {"agent_settings": None}
    s2 = {"agent_settings": "garbage"}
    assert normalize_agent_settings(s2) == {"agent_settings": "garbage"}


def test_normalize_non_dict_input_returned_unchanged():
    assert normalize_agent_settings(None) is None  # type: ignore[arg-type]
    assert normalize_agent_settings("not a dict") == "not a dict"  # type: ignore[arg-type]
    assert normalize_agent_settings([1, 2, 3]) == [1, 2, 3]  # type: ignore[arg-type]


def test_normalize_coerces_garbage_field_types():
    """A corrupt-typed Part 2 field is replaced with the empty default."""
    settings = {
        "agent_settings": {
            "mcp_opt_ins": "not a list",
            "mcp_resources": "not a dict",
            "mcp_opt_in_history": None,
        }
    }
    out = normalize_agent_settings(settings)
    assert out["agent_settings"]["mcp_opt_ins"] == []
    assert out["agent_settings"]["mcp_resources"] == {}
    assert out["agent_settings"]["mcp_opt_in_history"] == []


# ─── 4. Opt-in entry helpers (string vs dict forms, T-AP2-RC2 forward-compat) ─


def test_opt_ins_as_strings_string_form():
    assert opt_ins_as_strings(["sentinel", "obsidian"]) == ["sentinel", "obsidian"]


def test_opt_ins_as_strings_dict_form():
    opt_ins = [
        {"name": "sentinel", "status": "active"},
        {"name": "obsidian", "status": "provisioning"},
    ]
    assert opt_ins_as_strings(opt_ins) == ["sentinel", "obsidian"]


def test_opt_ins_as_strings_mixed_forms():
    """T-AP2-RC2 transition era: array contains both shapes."""
    opt_ins = ["sentinel", {"name": "obsidian", "status": "active"}, {"name": "mempalace"}]
    assert opt_ins_as_strings(opt_ins) == ["sentinel", "obsidian", "mempalace"]


def test_opt_ins_as_strings_drops_invalid():
    """Entries with no `name`, or wrong type, are silently dropped."""
    opt_ins = ["sentinel", {"status": "active"}, 42, None, {"name": 99}]
    assert opt_ins_as_strings(opt_ins) == ["sentinel"]


def test_opt_ins_as_strings_handles_none_and_empty():
    assert opt_ins_as_strings(None) == []
    assert opt_ins_as_strings([]) == []


def test_opt_ins_as_entries_upgrades_strings():
    entries = opt_ins_as_entries(["sentinel"])
    assert len(entries) == 1
    assert entries[0].name == "sentinel"
    assert entries[0].status == "active"  # implicit default


def test_opt_ins_as_entries_validates_known_status_values():
    entries = opt_ins_as_entries(
        [
            {"name": "sentinel", "status": "active"},
            {"name": "obsidian", "status": "provisioning"},
            {"name": "mempalace", "status": "provisioning_queued"},
            {"name": "playwright", "status": "provisioning_failed"},
            {"name": "marionette", "status": "archiving"},
        ]
    )
    assert [e.status for e in entries] == [
        "active",
        "provisioning",
        "provisioning_queued",
        "provisioning_failed",
        "archiving",
    ]


# ─── 5. Strict Pydantic models — reject typos / unknown values ───────────────


def test_mcp_opt_in_entry_rejects_unknown_status():
    with pytest.raises(ValidationError):
        McpOptInEntry(name="sentinel", status="totally_made_up")  # type: ignore[arg-type]


def test_mcp_opt_in_entry_rejects_unknown_fields():
    """extra='forbid' catches typos that would otherwise silently corrupt state."""
    with pytest.raises(ValidationError):
        McpOptInEntry(name="sentinel", statuz="active")  # type: ignore[call-arg]


def test_mcp_opt_in_history_entry_basic_shape():
    h = McpOptInHistoryEntry(
        name="obsidian",
        opted_in_at="2026-05-25T03:00:00Z",
        opted_out_at=None,
    )
    assert h.name == "obsidian"
    assert h.opted_out_at is None


def test_mcp_opt_in_history_entry_rejects_typo():
    with pytest.raises(ValidationError):
        McpOptInHistoryEntry(  # type: ignore[call-arg]
            name="obsidian",
            opted_in_at="2026-05-25T03:00:00Z",
            opted_OUT_at=None,
        )


def test_dbmcp_project_entry_allows_extra_fields():
    """DbmcpProjectEntry uses extra='allow' for forward-compat with RC3b."""
    e = DbmcpProjectEntry.model_validate(
        {
            "name": "alerc8",
            "container": "oh-mcp-dbmcp-joseph-lewis-alerc8",
            "port": 5001,
            "future_field": "ok",
        }
    )
    assert e.name == "alerc8"
    assert e.port == 5001


# ─── 6. Sanity on the constant ───────────────────────────────────────────────


def test_part2_fields_constant():
    """Pinned: the three field names that gate Part 2 from Part 1."""
    assert PART2_FIELDS == ("mcp_opt_ins", "mcp_resources", "mcp_opt_in_history")


# ─── 7. Mode-A remote MCP add (PRD §4.3/§4.4, tracker T5) ────────────────────


def test_add_remote_keeps_sibling_servers_intact():
    """THE T5 round-trip: adding a remote keeps sibling `servers` keys intact.

    A catalog-written sibling (`{url, headers}` map entry) must survive a
    user-added Mode-A remote add untouched — the whole-list re-POST persists
    the merged map with no schema migration (PRD §4.4).
    """
    settings = {
        "agent_settings": {
            "model": "claude-opus-4-7",
            "mcp_config": {
                "servers": {
                    # A catalog opt-in entry (server-written, has X-User-Id).
                    "sentinel": {
                        "url": "http://oh-mcp-sentinel:9100",
                        "headers": {"X-User-Id": "joseph-lewis"},
                    },
                }
            },
        }
    }
    out = add_remote_mcp_server(
        settings,
        "my-self-hosted",
        "https://mcp.example.com/shttp",
        api_key="secret-token",
    )

    # Identity preserved (in-place mutation) + Part 1 sibling field untouched.
    assert out is settings
    assert out["agent_settings"]["model"] == "claude-opus-4-7"

    servers = out["agent_settings"]["mcp_config"]["servers"]
    # The sibling catalog entry is byte-for-byte intact.
    assert servers["sentinel"] == {
        "url": "http://oh-mcp-sentinel:9100",
        "headers": {"X-User-Id": "joseph-lewis"},
    }
    # The new remote landed in the §4.3 shape.
    assert servers["my-self-hosted"] == {
        "url": "https://mcp.example.com/shttp",
        "headers": {"Authorization": "Bearer secret-token"},
    }


def test_add_remote_no_api_key_yields_empty_headers():
    settings = {"agent_settings": {"mcp_config": {"servers": {}}}}
    add_remote_mcp_server(settings, "plain", "https://mcp.example.com/sse")
    assert settings["agent_settings"]["mcp_config"]["servers"]["plain"] == {
        "url": "https://mcp.example.com/sse",
        "headers": {},
    }


def test_add_remote_no_x_user_id_injected():
    """PRD §4.3: a user-added remote gets NO X-User-Id header."""
    settings = {"agent_settings": {"mcp_config": {"servers": {}}}}
    add_remote_mcp_server(
        settings, "mine", "https://mcp.example.com", api_key="k"
    )
    headers = settings["agent_settings"]["mcp_config"]["servers"]["mine"]["headers"]
    assert "X-User-Id" not in headers


def test_add_remote_explicit_headers_merge_and_win():
    settings = {"agent_settings": {"mcp_config": {"servers": {}}}}
    add_remote_mcp_server(
        settings,
        "mine",
        "https://mcp.example.com",
        api_key="from-key",
        headers={"Authorization": "Bearer explicit", "X-Trace": "1"},
    )
    entry = settings["agent_settings"]["mcp_config"]["servers"]["mine"]
    # Explicit header wins over the api_key-derived one; extra header kept.
    assert entry["headers"] == {"Authorization": "Bearer explicit", "X-Trace": "1"}


def test_add_remote_creates_mcp_config_when_absent():
    settings = {"agent_settings": {"model": "m"}}
    add_remote_mcp_server(settings, "mine", "https://mcp.example.com")
    assert settings["agent_settings"]["mcp_config"]["servers"]["mine"]["url"] == (
        "https://mcp.example.com"
    )


def test_add_remote_creates_agent_settings_when_absent():
    settings: dict = {}
    add_remote_mcp_server(settings, "mine", "https://mcp.example.com")
    assert (
        settings["agent_settings"]["mcp_config"]["servers"]["mine"]["url"]
        == "https://mcp.example.com"
    )


def test_add_remote_re_add_overwrites_only_that_key():
    settings = {
        "agent_settings": {
            "mcp_config": {
                "servers": {
                    "keep": {"url": "https://keep.example.com", "headers": {}},
                    "mine": {"url": "https://old.example.com", "headers": {}},
                }
            }
        }
    }
    add_remote_mcp_server(settings, "mine", "https://new.example.com", api_key="k")
    servers = settings["agent_settings"]["mcp_config"]["servers"]
    assert servers["keep"] == {"url": "https://keep.example.com", "headers": {}}
    assert servers["mine"] == {
        "url": "https://new.example.com",
        "headers": {"Authorization": "Bearer k"},
    }


def test_add_remote_folds_legacy_list_servers_preserving_siblings():
    """A legacy list-shaped `servers` folds to a name-keyed map without loss."""
    settings = {
        "agent_settings": {
            "mcp_config": {
                "servers": [
                    {"name": "fetch", "command": "uvx", "args": ["mcp-server-fetch"], "env": {}},
                ]
            }
        }
    }
    add_remote_mcp_server(settings, "mine", "https://mcp.example.com")
    servers = settings["agent_settings"]["mcp_config"]["servers"]
    assert isinstance(servers, dict)
    # Pre-existing stdio sibling folded in (name became the key, dropped from value).
    assert servers["fetch"] == {"command": "uvx", "args": ["mcp-server-fetch"], "env": {}}
    assert servers["mine"]["url"] == "https://mcp.example.com"


def test_add_remote_round_trips_through_json():
    settings = {"agent_settings": {"mcp_config": {"servers": {}}}}
    add_remote_mcp_server(settings, "mine", "https://mcp.example.com", api_key="k")
    reloaded = json.loads(json.dumps(settings))
    assert reloaded["agent_settings"]["mcp_config"]["servers"]["mine"] == {
        "url": "https://mcp.example.com",
        "headers": {"Authorization": "Bearer k"},
    }


def test_add_remote_rejects_bad_name():
    with pytest.raises(ValueError):
        add_remote_mcp_server({}, "bad name!", "https://mcp.example.com")


def test_add_remote_rejects_non_https_url():
    with pytest.raises(ValueError):
        add_remote_mcp_server({}, "mine", "http://insecure.example.com")
    with pytest.raises(ValueError):
        add_remote_mcp_server({}, "mine", "")
