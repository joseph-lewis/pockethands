"""Unit tests for agent_config_import.core (PRD §8 T-AP-E2b).

Covers the 8 cases enumerated in the PRD:
1. Empty settings store → fresh import (3 MCP + 5 microagents).
2. Dedup MCP servers by name.
3. Dedup microagents by filename.
4. Non-portable MCP imported with portability_warning entry.
5. Dry-run does not write to disk or call save().
6. Missing repo_path → result.errors populated, all counts zero.
7. Malformed `.cursor/mcp.json` → mcp count zero, no exception.
8. AGENTS.md + .claude/CLAUDE.md present → portability_warnings notes
   the fragments but they are not folded in v1.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from openhands.server.agent_config_import.core import (
    ImportResult,
    classify,
    import_agent_config_from_repo,
    import_into_user_namespace,
    parse_mcp_json,
)


class FakeSettingsStore:
    """In-memory stand-in for FileSettingsStore. Tracks save() calls."""

    def __init__(self, initial: dict[str, Any] | None = None) -> None:
        self._data: dict[str, Any] = (
            json.loads(json.dumps(initial)) if initial else {}
        )
        self.save_calls = 0
        self.saved_with: dict[str, Any] | None = None

    def load(self) -> dict[str, Any]:
        return json.loads(json.dumps(self._data))

    def save(self, data: dict[str, Any]) -> None:
        self.save_calls += 1
        self.saved_with = json.loads(json.dumps(data))
        self._data = json.loads(json.dumps(data))


def _seed_mcp_json(repo: Path, servers: dict[str, dict[str, Any]]) -> None:
    cursor_dir = repo / ".cursor"
    cursor_dir.mkdir(parents=True, exist_ok=True)
    (cursor_dir / "mcp.json").write_text(
        json.dumps({"mcpServers": servers}),
        encoding="utf-8",
    )


def _seed_microagents(repo: Path, names: list[str]) -> None:
    d = repo / ".openhands" / "microagents"
    d.mkdir(parents=True, exist_ok=True)
    for n in names:
        (d / n).write_text(f"# {n}\nBody for {n}\n", encoding="utf-8")


# ─── Test 1 ───────────────────────────────────────────────────────────────────

def test_import_into_empty_settings_store(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}},
            "bravo": {"command": "npx", "args": ["-y", "@b/mcp"], "env": {}},
            "charlie": {"command": "npx", "args": ["-y", "@c/mcp"], "env": {}},
        },
    )
    _seed_microagents(
        repo, ["one.md", "two.md", "three.md", "four.md", "five.md"]
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert isinstance(result, ImportResult)
    assert result.synced_mcp_servers == 3
    assert result.synced_rules == 5
    assert result.skipped_duplicate == 0
    assert result.errors == []
    assert store.save_calls == 1
    md_files = sorted(p.name for p in user_microagents.glob("*.md"))
    assert md_files == ["five.md", "four.md", "one.md", "three.md", "two.md"]


# ─── Test 2 ───────────────────────────────────────────────────────────────────

def test_dedup_by_name_for_mcp(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "obsidian": {"command": "npx", "args": ["-y", "@ob/mcp"], "env": {}},
            "mempalace": {"command": "npx", "args": ["-y", "@mp/mcp"], "env": {}},
        },
    )

    store = FakeSettingsStore(
        initial={
            "agent_settings": {
                "mcp_config": {
                    "servers": [
                        {
                            "name": "obsidian",
                            "command": "npx",
                            "args": [],
                            "env": {},
                        }
                    ]
                }
            }
        }
    )
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.synced_mcp_servers == 1
    assert result.skipped_duplicate == 1
    assert result.errors == []
    assert store.saved_with is not None
    names = [
        s["name"]
        for s in store.saved_with["agent_settings"]["mcp_config"]["servers"]
    ]
    assert sorted(names) == ["mempalace", "obsidian"]


# ─── Test 3 ───────────────────────────────────────────────────────────────────

def test_dedup_by_filename_for_microagents(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_microagents(repo, ["sentinel.md", "e2e-testing.md"])

    user_microagents = tmp_path / "user_microagents"
    user_microagents.mkdir()
    (user_microagents / "sentinel.md").write_text(
        "# pre-existing\n", encoding="utf-8"
    )

    store = FakeSettingsStore()

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.synced_rules == 1
    assert result.skipped_duplicate == 1
    assert result.errors == []
    assert (user_microagents / "sentinel.md").read_text(encoding="utf-8") == (
        "# pre-existing\n"
    )
    assert (user_microagents / "e2e-testing.md").exists()


# ─── Test 4 (T19: §7.3/§4.2 BLOCK semantics) ───────────────────────────────────

def test_non_portable_mcp_skipped_and_reported(tmp_path: Path) -> None:
    """Non-portable entries are SKIPPED + reported, never imported (T19).

    Per PRD §7.3 the repo importer now BLOCKS non-portable MCPs instead of the
    legacy warn-and-import. The localhost-referencing `obsidian` entry must be
    skipped (counted in `skipped_non_portable`, reason recorded) and must NOT
    appear in the saved settings; the portable `shadcn` entry still imports.
    """
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "obsidian": {
                "command": "npx",
                "args": ["-y", "obsidian-mcp", "http://localhost:27123"],
                "env": {},
            },
            "shadcn": {
                "command": "npx",
                "args": ["-y", "@shadcn/mcp"],
                "env": {},
            },
        },
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    # Only the portable entry imported; the non-portable one was skipped.
    assert result.synced_mcp_servers == 1
    assert result.skipped_non_portable == 1
    obsidian_warnings = [
        w for w in result.portability_warnings if w.startswith("obsidian:")
    ]
    shadcn_warnings = [
        w for w in result.portability_warnings if w.startswith("shadcn:")
    ]
    assert len(obsidian_warnings) == 1
    assert shadcn_warnings == []

    # The blocked entry must NOT have landed in the user's saved settings.
    assert store.saved_with is not None
    saved_names = [
        s["name"]
        for s in store.saved_with["agent_settings"]["mcp_config"]["servers"]
    ]
    assert saved_names == ["shadcn"]


# ─── Test 4b (T19: dedup-never-overwrite preserved alongside BLOCK) ─────────────

def test_dedup_preserved_with_non_portable_block(tmp_path: Path) -> None:
    """A duplicate, a blocked non-portable, and a fresh portable entry are
    each handled by the correct branch (T19 must not regress dedup)."""
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "mempalace": {"command": "npx", "args": ["-y", "@mp/mcp"], "env": {}},
            "local-tool": {
                "command": "/Users/joseph/bin/local-mcp",
                "args": [],
                "env": {},
            },
            "fresh": {"command": "uvx", "args": ["fresh-mcp"], "env": {}},
        },
    )

    store = FakeSettingsStore(
        initial={
            "agent_settings": {
                "mcp_config": {
                    "servers": [
                        {
                            "name": "mempalace",
                            "command": "npx",
                            "args": [],
                            "env": {},
                        }
                    ]
                }
            }
        }
    )
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.synced_mcp_servers == 1  # only "fresh"
    assert result.skipped_duplicate == 1   # "mempalace" already present
    assert result.skipped_non_portable == 1  # "local-tool" host path
    assert result.errors == []
    assert store.saved_with is not None
    saved_names = sorted(
        s["name"]
        for s in store.saved_with["agent_settings"]["mcp_config"]["servers"]
    )
    # Pre-existing mempalace untouched; fresh added; local-tool never landed.
    assert saved_names == ["fresh", "mempalace"]


# ─── Test 5 ───────────────────────────────────────────────────────────────────

def test_dry_run_does_not_write(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}},
            "bravo": {"command": "npx", "args": ["-y", "@b/mcp"], "env": {}},
            "charlie": {"command": "npx", "args": ["-y", "@c/mcp"], "env": {}},
        },
    )
    _seed_microagents(
        repo, ["one.md", "two.md", "three.md", "four.md", "five.md"]
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"  # intentionally not created

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=True,
    )

    assert result.synced_mcp_servers == 3
    assert result.synced_rules == 5
    assert store.save_calls == 0
    assert (not user_microagents.exists()) or list(
        user_microagents.glob("*.md")
    ) == []


# ─── Test 6 ───────────────────────────────────────────────────────────────────

def test_missing_repo_returns_error(tmp_path: Path) -> None:
    missing = tmp_path / "does_not_exist"
    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=missing,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.errors
    assert result.synced_mcp_servers == 0
    assert result.synced_rules == 0
    assert result.synced_skills == 0
    assert result.skipped_duplicate == 0
    assert store.save_calls == 0


# ─── Test 7 ───────────────────────────────────────────────────────────────────

def test_malformed_mcp_json_logged_not_crashed(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    (repo / ".cursor").mkdir(parents=True)
    (repo / ".cursor" / "mcp.json").write_text(
        "{not valid json", encoding="utf-8"
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.synced_mcp_servers == 0
    mcp_errors = [
        e for e in result.errors if e.startswith("mcp import failed:")
    ]
    assert mcp_errors == []


# ─── Test 8 ───────────────────────────────────────────────────────────────────

def test_system_prompt_fragments_warned_but_not_folded(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    (repo / "AGENTS.md").write_text(
        "# Agent instructions\n", encoding="utf-8"
    )
    (repo / ".claude").mkdir(parents=True)
    (repo / ".claude" / "CLAUDE.md").write_text(
        "# Claude instructions\n", encoding="utf-8"
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    fragment_warnings = [
        w
        for w in result.portability_warnings
        if "system-prompt fragments seen" in w
    ]
    assert len(fragment_warnings) == 1
    assert "(2)" in fragment_warnings[0]


# ─── T20 (§7.5): shared importer contract ──────────────────────────────────────


def test_parse_mcp_json_cursor_shape_str() -> None:
    """parse_mcp_json accepts the Cursor/Claude `{"mcpServers": {...}}` shape
    from a raw string and normalises to classifier-shaped entries with names."""
    text = json.dumps(
        {
            "mcpServers": {
                "alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}},
                "remote": {"url": "https://mcp.example.com/sse"},
            }
        }
    )
    entries = parse_mcp_json(text)
    assert [e["name"] for e in entries] == ["alpha", "remote"]
    assert entries[0]["command"] == "npx"
    assert entries[0]["args"] == ["-y", "@a/mcp"]
    assert entries[1]["url"] == "https://mcp.example.com/sse"
    # Each normalised entry runs cleanly through classify.
    assert classify(entries[0])["portable"] is True   # npx self-contained
    assert classify(entries[1])["portable"] is True   # url-remote


def test_parse_mcp_json_openhands_native_shape_dict() -> None:
    """parse_mcp_json accepts an already-decoded dict in the OpenHands native
    `*_servers` shape and normalises sse/shttp/stdio entries."""
    data = {
        "sse_servers": ["https://sse.example.com/mcp"],
        "shttp_servers": [
            {"url": "https://shttp.example.com", "api_key": "secret-key"}
        ],
        "stdio_servers": [
            {"name": "tool", "command": "uvx", "args": ["tool-mcp"], "env": {}}
        ],
    }
    entries = parse_mcp_json(data)
    names = [e["name"] for e in entries]
    # sse first, then shttp, then stdio (source order).
    assert names[0] == "sse.example.com"
    assert names[1] == "shttp.example.com"
    assert names[2] == "tool"
    # api_key folded into a Bearer header on the remote entry.
    assert entries[1]["headers"] == {"Authorization": "Bearer secret-key"}
    assert entries[2]["command"] == "uvx"


def test_parse_mcp_json_malformed_and_unrecognised_return_empty() -> None:
    """Total parser: blank, malformed JSON, wrong top-level type, and an
    unrecognised shape all return [] (no exception)."""
    assert parse_mcp_json("") == []
    assert parse_mcp_json("   ") == []
    assert parse_mcp_json("{not valid json") == []
    assert parse_mcp_json("[1, 2, 3]") == []          # not an object
    assert parse_mcp_json(123) == []                   # type: ignore[arg-type]
    assert parse_mcp_json({"unrelated": "value"}) == []
    assert parse_mcp_json({"mcpServers": "not-a-map"}) == []


def test_import_into_user_namespace_writes_to_caller(tmp_path: Path) -> None:
    """The shared core writes MCP + microagents + counts prompts directly from
    already-parsed inputs, without any repo on disk."""
    entries = parse_mcp_json(
        {
            "mcpServers": {
                "alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}},
                "local": {"command": "/Users/joseph/bin/x", "args": [], "env": {}},
            }
        }
    )
    microagents = [("sentinel", "# sentinel\n"), ("e2e", "# e2e\n")]
    prompts = [("AGENTS.md", "# agents\n")]

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = import_into_user_namespace(
        user_id="joseph-lewis",
        entries=entries,
        microagents=microagents,
        prompts=prompts,
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    )

    assert result.synced_mcp_servers == 1        # alpha imported, local blocked
    assert result.skipped_non_portable == 1
    assert result.synced_rules == 2
    assert any("system-prompt fragments seen (1)" in w
               for w in result.portability_warnings)
    saved_names = [
        s["name"]
        for s in store.saved_with["agent_settings"]["mcp_config"]["servers"]
    ]
    assert saved_names == ["alpha"]


def test_both_callers_produce_same_import_result_shape(tmp_path: Path) -> None:
    """Both callers (repo importer + direct shared core) return the SAME
    `ImportResult.to_dict()` structure (PRD §7.5 acceptance criterion)."""
    servers = {
        "alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}},
        "local": {"command": "/Users/joseph/bin/x", "args": [], "env": {}},
    }

    # --- Caller A: repo importer (reads .cursor/mcp.json + microagents) ---
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(repo, servers)
    _seed_microagents(repo, ["one.md", "two.md"])
    repo_store = FakeSettingsStore()
    repo_result = import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=repo_store,
        user_microagents_dir=tmp_path / "repo_microagents",
        dry_run=False,
    )

    # --- Caller B: shared core directly (paste-style parsed inputs) ---
    entries = parse_mcp_json({"mcpServers": servers})
    microagents = [("one", "# one\nBody for one.md\n"), ("two", "# two\nBody for two.md\n")]
    paste_store = FakeSettingsStore()
    paste_result = import_into_user_namespace(
        user_id="joseph-lewis",
        entries=entries,
        microagents=microagents,
        prompts=[],
        settings_store=paste_store,
        user_microagents_dir=tmp_path / "paste_microagents",
        dry_run=False,
    )

    # Same dict KEYS (shape), regardless of the timestamp value.
    repo_d = repo_result.to_dict()
    paste_d = paste_result.to_dict()
    assert set(repo_d.keys()) == set(paste_d.keys())
    assert set(repo_d["synced"].keys()) == set(paste_d["synced"].keys())
    assert set(repo_d["skipped"].keys()) == set(paste_d["skipped"].keys())

    # And the SAME counts: 1 imported MCP, 1 blocked, 2 rules.
    assert repo_d["synced"] == paste_d["synced"] == {
        "rules": 2,
        "skills": 0,
        "mcp_servers": 1,
    }
    assert repo_d["skipped"] == paste_d["skipped"] == {
        "duplicate": 0,
        "non_portable": 1,
    }
