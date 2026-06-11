"""Unit tests for agent_config_import.core (PRD §8 T-AP-E2b; async patches-v72).

Covers the cases enumerated in the PRD plus the patches-v72 rewrite:
1. Empty settings → fresh import (3 MCP + 5 microagents) into
   `agent_settings.mcp_config.mcpServers` (the SDK-canonical map).
2. Dedup MCP servers by name — against BOTH `mcpServers` and the separate
   PocketHands catalog map `mcp_config.servers` (never written, only read).
3. Dedup microagents by filename.
4. Non-portable MCP skipped with portability_warning entry (T19 BLOCK).
5. Dry-run does not write to disk or call store().
6. Missing repo_path → result.errors populated, all counts zero.
7. Malformed `.cursor/mcp.json` → mcp count zero, no exception.
8. AGENTS.md + CLAUDE.md + .claude/CLAUDE.md → portability_warnings notes the
   fragments but they are not folded in v1.
9. Rule-dir priority + in-batch stem dedup (.openhands > .claude > .cursor,
   *.md and *.mdc).
10. Skills detection (.claude/skills/*/SKILL.md) → ONE warning, synced.skills
    stays 0.
11. Sibling settings fields survive the MCP merge round-trip.
12. ACP agent settings (no mcp_config field) → actionable mcp error, other
    sections still run.

Stand-in note: the REAL `FileSettingsStore.load()` returns the pydantic
`Settings` model (`await`ed; `await store(settings)` persists). Importing the
real `Settings` drags in fastmcp + the whole openhands SDK, which this
standalone overlay checkout does not carry — so `StubSettings` /
`StubAgentSettings` / `StubMCPConfig` below are faithful pydantic stand-ins
mirroring exactly the surface core.py touches: `.agent_settings`,
`type(...).model_fields`, `.model_dump(mode='json', context=...)`,
`type(...).model_validate(...)`, and fastmcp `MCPConfig`'s
`mcpServers`-map-plus-extra='allow' shape (the extra keeps the catalog
`servers` map round-tripping, same as the real model).

EXTRA-FIELD FIDELITY (the blocker this suite must keep catching): the real
SDK `OpenHandsAgentSettings` is `extra='ignore'` (the pydantic default) — it
STRIPS unknown `agent_settings` keys on validation. Only fastmcp's
`MCPConfig` is `extra='allow'`. The stubs mirror that exactly:
`extra='allow'` lives ONLY on `StubMCPConfig`; every other stub uses the
default `extra='ignore'`, so a settings round-trip in these tests is exactly
as lossy as production — which is what
`test_agent_level_extra_keys_survive_mcp_merge` relies on.
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from openhands.server.agent_config_import.core import (
    ImportResult,
    classify,
    import_agent_config_from_repo,
    import_into_user_namespace,
    parse_mcp_json,
)


# ─── Faithful pydantic stand-ins for the REAL settings models ────────────────


class StubMCPConfig(BaseModel):
    """Mirror of fastmcp.mcp_config.MCPConfig: name-keyed `mcpServers` map +
    extra='allow' (which is what preserves the separate PocketHands catalog
    `servers` map across load/store round-trips)."""

    model_config = ConfigDict(extra="allow")
    mcpServers: dict[str, Any] = Field(default_factory=dict)


class StubAgentSettings(BaseModel):
    """Mirror of the SDK OpenHandsAgentSettings surface core.py touches.

    Deliberately NO `extra='allow'`: the real model is `extra='ignore'`, so
    unknown agent_settings keys (mcp_opt_ins, memory_enabled, ...) are
    stripped on validation exactly like production — the round-trip loss the
    blocker regression test below exercises.
    """

    agent_kind: str = "openhands"
    llm: dict[str, Any] = Field(default_factory=lambda: {"model": "stub-model"})
    mcp_config: StubMCPConfig | None = None


class StubACPAgentSettings(BaseModel):
    """Mirror of ACPAgentSettings: NO mcp_config field (the real ACP variant
    has nowhere to put MCP servers — `_merge_custom_mcp_config` skips it).
    Same `extra='ignore'` default as the real model."""

    agent_kind: str = "acp"


class StubSettings(BaseModel):
    """Mirror of app_server Settings (what FileSettingsStore.load returns).
    Same `extra='ignore'` default as the real model."""

    language: str | None = None
    agent_settings: StubAgentSettings | StubACPAgentSettings = Field(
        default_factory=StubAgentSettings
    )


class FakeSettingsStore:
    """In-memory stand-in for the REAL (already-awaited) FileSettingsStore:
    `await load() -> Settings | None`, `await store(settings)`. Tracks calls."""

    def __init__(self, initial: StubSettings | None = None) -> None:
        self._settings: StubSettings = (
            initial if initial is not None else StubSettings()
        )
        self.load_calls = 0
        self.store_calls = 0
        self.stored_with: StubSettings | None = None

    async def load(self) -> StubSettings | None:
        self.load_calls += 1
        return self._settings.model_copy(deep=True)

    async def store(self, settings: StubSettings) -> None:
        self.store_calls += 1
        self.stored_with = settings
        self._settings = settings


def _run(coro):
    return asyncio.run(coro)


def _stored_mcp_servers(store: FakeSettingsStore) -> dict[str, Any]:
    assert store.stored_with is not None, "store() was never called"
    agent = store.stored_with.agent_settings
    assert isinstance(agent, StubAgentSettings)
    assert agent.mcp_config is not None
    return agent.mcp_config.mcpServers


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

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert isinstance(result, ImportResult)
    assert result.synced_mcp_servers == 3
    assert result.synced_rules == 5
    assert result.skipped_duplicate == 0
    assert result.errors == []
    assert store.store_calls == 1
    assert sorted(_stored_mcp_servers(store)) == ["alpha", "bravo", "charlie"]
    # The map value is the entry minus its name (fastmcp map shape).
    assert _stored_mcp_servers(store)["alpha"] == {
        "command": "npx", "args": ["-y", "@a/mcp"], "env": {},
    }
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
        initial=StubSettings(
            agent_settings=StubAgentSettings(
                mcp_config=StubMCPConfig(
                    mcpServers={
                        "obsidian": {"command": "npx", "args": [], "env": {}}
                    }
                )
            )
        )
    )
    user_microagents = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert result.synced_mcp_servers == 1
    assert result.skipped_duplicate == 1
    assert result.errors == []
    servers = _stored_mcp_servers(store)
    assert sorted(servers) == ["mempalace", "obsidian"]
    # Never overwrites: the pre-existing entry is byte-identical.
    assert servers["obsidian"] == {"command": "npx", "args": [], "env": {}}


def test_dedup_against_catalog_servers_map(tmp_path: Path) -> None:
    """A name already taken by the SEPARATE PocketHands catalog map
    (`mcp_config.servers`, written by the opt-in engine) is skipped as a
    duplicate — and the catalog map itself is never touched (PRD §3.1)."""
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo,
        {
            "sentinel": {"command": "npx", "args": ["-y", "@s/mcp"], "env": {}},
            "fresh": {"command": "uvx", "args": ["fresh-mcp"], "env": {}},
        },
    )

    catalog_map = {
        "sentinel": {
            "url": "http://oh-mcp-sentinel:7777",
            "headers": {"X-User-Id": "joseph-lewis"},
        }
    }
    store = FakeSettingsStore(
        initial=StubSettings(
            agent_settings=StubAgentSettings(
                mcp_config=StubMCPConfig(servers=catalog_map)  # extra field
            )
        )
    )

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.synced_mcp_servers == 1   # only "fresh"
    assert result.skipped_duplicate == 1    # "sentinel" taken by the catalog
    assert result.errors == []
    servers = _stored_mcp_servers(store)
    assert sorted(servers) == ["fresh"]
    # The catalog map round-tripped untouched (extra='allow' preservation).
    stored_agent = store.stored_with.agent_settings
    assert isinstance(stored_agent, StubAgentSettings)
    dumped = stored_agent.mcp_config.model_dump()
    assert dumped["servers"] == catalog_map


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

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert result.synced_rules == 1
    assert result.skipped_duplicate == 1
    assert result.errors == []
    assert (user_microagents / "sentinel.md").read_text(encoding="utf-8") == (
        "# pre-existing\n"
    )
    assert (user_microagents / "e2e-testing.md").exists()
    # Rules-only import: the settings store must never be touched.
    assert store.load_calls == 0 and store.store_calls == 0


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

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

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
    assert sorted(_stored_mcp_servers(store)) == ["shadcn"]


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
        initial=StubSettings(
            agent_settings=StubAgentSettings(
                mcp_config=StubMCPConfig(
                    mcpServers={
                        "mempalace": {"command": "npx", "args": [], "env": {}}
                    }
                )
            )
        )
    )
    user_microagents = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert result.synced_mcp_servers == 1  # only "fresh"
    assert result.skipped_duplicate == 1   # "mempalace" already present
    assert result.skipped_non_portable == 1  # "local-tool" host path
    assert result.errors == []
    # Pre-existing mempalace untouched; fresh added; local-tool never landed.
    assert sorted(_stored_mcp_servers(store)) == ["fresh", "mempalace"]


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

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=True,
    ))

    assert result.synced_mcp_servers == 3
    assert result.synced_rules == 5
    assert store.store_calls == 0
    assert (not user_microagents.exists()) or list(
        user_microagents.glob("*.md")
    ) == []


# ─── Test 6 ───────────────────────────────────────────────────────────────────

def test_missing_repo_returns_error(tmp_path: Path) -> None:
    missing = tmp_path / "does_not_exist"
    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=missing,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert result.errors
    assert result.synced_mcp_servers == 0
    assert result.synced_rules == 0
    assert result.synced_skills == 0
    assert result.skipped_duplicate == 0
    assert store.load_calls == 0 and store.store_calls == 0


# ─── Test 7 ───────────────────────────────────────────────────────────────────

def test_malformed_mcp_json_logged_not_crashed(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    (repo / ".cursor").mkdir(parents=True)
    (repo / ".cursor" / "mcp.json").write_text(
        "{not valid json", encoding="utf-8"
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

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
    (repo / "CLAUDE.md").write_text(
        "# Root Claude instructions\n", encoding="utf-8"
    )
    (repo / ".claude").mkdir(parents=True)
    (repo / ".claude" / "CLAUDE.md").write_text(
        "# Claude instructions\n", encoding="utf-8"
    )

    store = FakeSettingsStore()
    user_microagents = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    fragment_warnings = [
        w
        for w in result.portability_warnings
        if "system-prompt fragments seen" in w
    ]
    assert len(fragment_warnings) == 1
    assert "(3)" in fragment_warnings[0]


# ─── Test 9: rule-dir priority + in-batch stem dedup (patches-v72) ────────────

def test_rule_dirs_priority_and_in_batch_dedup(tmp_path: Path) -> None:
    """Same stem mirrored across .openhands/.claude/.cursor rule dirs: the
    highest-priority dir wins, later copies count as skipped duplicates, and
    `.mdc` files (Cursor) are picked up alongside `.md`."""
    repo = tmp_path / "repo"
    (repo / ".openhands" / "microagents").mkdir(parents=True)
    (repo / ".claude" / "rules").mkdir(parents=True)
    (repo / ".cursor" / "rules").mkdir(parents=True)

    (repo / ".openhands" / "microagents" / "style.md").write_text(
        "openhands copy\n", encoding="utf-8"
    )
    (repo / ".claude" / "rules" / "style.md").write_text(
        "claude copy\n", encoding="utf-8"
    )
    (repo / ".cursor" / "rules" / "style.mdc").write_text(
        "---\ndescription: x\n---\ncursor copy\n", encoding="utf-8"
    )
    (repo / ".claude" / "rules" / "claude-only.md").write_text(
        "claude only\n", encoding="utf-8"
    )
    (repo / ".cursor" / "rules" / "cursor-only.mdc").write_text(
        "cursor only\n", encoding="utf-8"
    )

    store = FakeSettingsStore()
    user_dir = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_dir,
        dry_run=False,
    ))

    assert result.errors == []
    assert result.synced_rules == 3  # style, claude-only, cursor-only
    assert result.skipped_duplicate == 2  # two later 'style' copies
    # Highest-priority (.openhands) copy won, written under the stem + .md.
    assert (user_dir / "style.md").read_text(encoding="utf-8") == (
        "openhands copy\n"
    )
    assert (user_dir / "claude-only.md").exists()
    assert (user_dir / "cursor-only.md").exists()


# ─── Test 10: skills detection (patches-v72) ──────────────────────────────────

def test_skills_detected_reported_not_imported(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    for skill in ("playwright-cli", "release-notes"):
        d = repo / ".claude" / "skills" / skill
        d.mkdir(parents=True)
        (d / "SKILL.md").write_text(f"# {skill}\n", encoding="utf-8")
    # A dir WITHOUT SKILL.md is not a skill.
    (repo / ".claude" / "skills" / "not-a-skill").mkdir(parents=True)

    store = FakeSettingsStore()

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.errors == []
    assert result.synced_skills == 0  # honest: nothing imported
    skills_warnings = [
        w for w in result.portability_warnings if w.startswith("skills detected")
    ]
    assert skills_warnings == [
        "skills detected (2): playwright-cli, release-notes — skills import "
        "is not yet supported here; they still auto-load inside chats "
        "started from this repo."
    ]


# ─── Test 11: sibling settings fields survive the merge ───────────────────────

def test_sibling_settings_fields_survive_mcp_merge(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo, {"alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}}}
    )

    initial = StubSettings(
        language="en",
        agent_settings=StubAgentSettings(
            llm={"model": "claude-opus-4-8", "api_key": "sk-secret"},
            mcp_config=None,
        ),
    )
    store = FakeSettingsStore(initial=initial)

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.errors == []
    assert result.synced_mcp_servers == 1
    stored = store.stored_with
    assert stored is not None
    assert stored.language == "en"
    agent = stored.agent_settings
    assert isinstance(agent, StubAgentSettings)
    assert agent.llm == {"model": "claude-opus-4-8", "api_key": "sk-secret"}
    assert sorted(agent.mcp_config.mcpServers) == ["alpha"]


# ─── Test 12: ACP agent settings have no mcp_config ───────────────────────────

def test_acp_agent_settings_reports_mcp_error_but_rules_still_import(
    tmp_path: Path,
) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    _seed_mcp_json(
        repo, {"alpha": {"command": "npx", "args": ["-y", "@a/mcp"], "env": {}}}
    )
    _seed_microagents(repo, ["rule.md"])

    store = FakeSettingsStore(
        initial=StubSettings(agent_settings=StubACPAgentSettings())
    )

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.synced_mcp_servers == 0
    assert len(result.errors) == 1
    assert result.errors[0].startswith("mcp import failed:")
    assert "do not support MCP servers" in result.errors[0]
    # Sections are independently guarded: rules still imported.
    assert result.synced_rules == 1
    assert store.store_calls == 0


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

    result = _run(import_into_user_namespace(
        user_id="joseph-lewis",
        entries=entries,
        microagents=microagents,
        prompts=prompts,
        settings_store=store,
        user_microagents_dir=user_microagents,
        dry_run=False,
    ))

    assert result.synced_mcp_servers == 1        # alpha imported, local blocked
    assert result.skipped_non_portable == 1
    assert result.synced_rules == 2
    assert any("system-prompt fragments seen (1)" in w
               for w in result.portability_warnings)
    assert sorted(_stored_mcp_servers(store)) == ["alpha"]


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
    repo_result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=repo_store,
        user_microagents_dir=tmp_path / "repo_microagents",
        dry_run=False,
    ))

    # --- Caller B: shared core directly (paste-style parsed inputs) ---
    entries = parse_mcp_json({"mcpServers": servers})
    microagents = [("one", "# one\nBody for one.md\n"), ("two", "# two\nBody for two.md\n")]
    paste_store = FakeSettingsStore()
    paste_result = _run(import_into_user_namespace(
        user_id="joseph-lewis",
        entries=entries,
        microagents=microagents,
        prompts=[],
        settings_store=paste_store,
        user_microagents_dir=tmp_path / "paste_microagents",
        dry_run=False,
    ))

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


# ─── BLOCKER regression: dict-level agent_settings keys survive the merge ─────
#
# Other PocketHands subsystems write dict-level keys into the SAME
# users/<id>/settings.json agent_settings block: mcp_opt_ins / mcp_resources /
# mcp_opt_in_history (mcp_opt_ins/router.py), memory_enabled
# (app_server/memory_setting.py), default_ralph_runner_profile /
# default_sentinel_review_profile. The SDK agent-settings model is
# extra='ignore', so the import's load→mutate→store round-trip used to strip
# them — erasing catalog opt-in state (the reconciler would then DEPROVISION
# the user's MCP containers). The store-then-restore hybrid in core.py must
# re-attach them; this test drives it through a file-backed store whose
# load/store is exactly as lossy as the real FileSettingsStore + Settings.


class _LocalFileStoreStub:
    """Minimal mirror of upstream LocalFileStore (app_server/file_store/
    local.py): `root` + `get_full_path(path)` (leading '/' stripped) +
    read/write — the surface both FileSettingsStore and core.py's
    `_raw_settings_path` touch."""

    def __init__(self, root: Path) -> None:
        self.root = str(root)

    def get_full_path(self, path: str) -> str:
        return str(Path(self.root) / path.lstrip("/"))

    def read(self, path: str) -> str:
        full = Path(self.get_full_path(path))
        if not full.exists():
            raise FileNotFoundError(path)
        return full.read_text(encoding="utf-8")

    def write(self, path: str, contents: str) -> None:
        full = Path(self.get_full_path(path))
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(contents, encoding="utf-8")


class FileBackedFakeSettingsStore:
    """File-backed mirror of the REAL FileSettingsStore: `load()` parses
    settings.json through the (extra-stripping) StubSettings model and
    `store()` dumps the model back — reproducing the lossy round-trip the real
    `Settings(**json.loads(...))` / `model_dump_json()` pair performs."""

    def __init__(self, file_store: _LocalFileStoreStub, path: str) -> None:
        self.file_store = file_store
        self.path = path

    async def load(self) -> StubSettings | None:
        try:
            raw = self.file_store.read(self.path)
        except FileNotFoundError:
            return None
        return StubSettings(**json.loads(raw))

    async def store(self, settings: StubSettings) -> None:
        self.file_store.write(self.path, settings.model_dump_json())


def test_agent_level_extra_keys_survive_mcp_merge(
    tmp_path: Path, monkeypatch: Any
) -> None:
    monkeypatch.setenv("OH_USER_LOCKS_DIR", str(tmp_path / "locks"))

    file_store = _LocalFileStoreStub(tmp_path / "file_store")
    rel_path = "users/github-42229769/settings.json"
    original_agent: dict[str, Any] = {
        "agent_kind": "openhands",
        "llm": {"model": "claude-opus-4-8"},
        "mcp_config": {
            "mcpServers": {},
            # The separate PocketHands catalog map (extra on MCPConfig).
            "servers": {"sentinel": {"url": "http://oh-mcp-sentinel:7777"}},
        },
        # Dict-level keys OTHER subsystems own — NOT agent-settings model
        # fields, so the model round-trip strips them without the fix.
        "mcp_opt_ins": [{"name": "sentinel", "status": "active"}],
        "mcp_opt_in_history": [
            {
                "name": "sentinel",
                "opted_in_at": "2026-01-01T00:00:00Z",
                "opted_out_at": None,
            }
        ],
        "mcp_resources": {"sentinel": {"size_bytes": 123}},
        "memory_enabled": True,
        "default_ralph_runner_profile": "Ralph",
    }
    file_store.write(
        rel_path,
        json.dumps({"language": "en", "agent_settings": original_agent}),
    )
    store = FileBackedFakeSettingsStore(file_store, rel_path)

    # Sanity (the precondition that made the blocker possible): the stub
    # model really IS as lossy as the real one — extras vanish on load.
    loaded = _run(store.load())
    assert loaded is not None
    assert "memory_enabled" not in loaded.agent_settings.model_dump()

    result = _run(import_into_user_namespace(
        user_id="github:42229769",
        entries=[
            {"name": "alpha", "command": "npx", "args": ["-y", "@a/mcp"],
             "env": {}},
        ],
        microagents=[],
        prompts=[],
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.errors == []
    assert result.synced_mcp_servers == 1

    final_agent = json.loads(file_store.read(rel_path))["agent_settings"]
    # The import landed in mcpServers...
    assert final_agent["mcp_config"]["mcpServers"]["alpha"] == {
        "command": "npx", "args": ["-y", "@a/mcp"], "env": {},
    }
    # ...the catalog map survived (extra='allow' on MCPConfig)...
    assert final_agent["mcp_config"]["servers"] == {
        "sentinel": {"url": "http://oh-mcp-sentinel:7777"}
    }
    # ...and EVERY dict-level subsystem key survived the round-trip.
    for key in (
        "mcp_opt_ins",
        "mcp_opt_in_history",
        "mcp_resources",
        "memory_enabled",
        "default_ralph_runner_profile",
    ):
        assert final_agent[key] == original_agent[key], key
    # The persist ran under the SAME lock-file convention the opt-in
    # subsystem uses: <locks_dir>/<user_safe_id>.lock.
    assert (tmp_path / "locks" / "github-42229769.lock").exists()


def test_rules_only_import_leaves_settings_file_untouched(
    tmp_path: Path, monkeypatch: Any
) -> None:
    """entries == [] keeps the OLD behavior: the settings file is never read,
    written, locked, or rewritten — byte-identical before and after."""
    monkeypatch.setenv("OH_USER_LOCKS_DIR", str(tmp_path / "locks"))

    file_store = _LocalFileStoreStub(tmp_path / "file_store")
    rel_path = "users/github-42229769/settings.json"
    file_store.write(
        rel_path,
        json.dumps({"agent_settings": {"memory_enabled": True}}),
    )
    before = file_store.read(rel_path)
    store = FileBackedFakeSettingsStore(file_store, rel_path)

    result = _run(import_into_user_namespace(
        user_id="github:42229769",
        entries=[],
        microagents=[("rule", "# rule\n")],
        prompts=[],
        settings_store=store,
        user_microagents_dir=tmp_path / "user_microagents",
        dry_run=False,
    ))

    assert result.errors == []
    assert result.synced_rules == 1
    assert file_store.read(rel_path) == before
    assert not (tmp_path / "locks").exists()


# ─── Symlink hardening: symlinked sources are never read ──────────────────────


def test_symlinked_sources_are_ignored(tmp_path: Path) -> None:
    """A rule / prompt fragment / skill dir that is a symlink (e.g. pointing
    at a secret outside the repo) is skipped — never read, never written,
    never counted."""
    secret = tmp_path / "outside-secret.md"
    secret.write_text("SECRET-CONTENT\n", encoding="utf-8")

    repo = tmp_path / "repo"
    rules = repo / ".openhands" / "microagents"
    rules.mkdir(parents=True)
    (rules / "real.md").write_text("# real\n", encoding="utf-8")
    (rules / "evil.md").symlink_to(secret)

    # Prompt-fragment symlink (CLAUDE.md → outside file) is ignored too.
    (repo / "CLAUDE.md").symlink_to(secret)

    # Symlinked skill dir is ignored.
    outside_skill = tmp_path / "outside-skill"
    outside_skill.mkdir()
    (outside_skill / "SKILL.md").write_text("# evil skill\n", encoding="utf-8")
    skills = repo / ".claude" / "skills"
    skills.mkdir(parents=True)
    (skills / "evil-skill").symlink_to(outside_skill, target_is_directory=True)

    store = FakeSettingsStore()
    user_dir = tmp_path / "user_microagents"

    result = _run(import_agent_config_from_repo(
        repo_path=repo,
        user_id="joseph-lewis",
        settings_store=store,
        user_microagents_dir=user_dir,
        dry_run=False,
    ))

    assert result.errors == []
    # Only the real rule synced; the symlinked one neither synced nor
    # counted as a duplicate.
    assert result.synced_rules == 1
    assert result.skipped_duplicate == 0
    assert sorted(p.name for p in user_dir.glob("*.md")) == ["real.md"]
    assert "SECRET-CONTENT" not in (user_dir / "real.md").read_text(
        encoding="utf-8"
    )
    # No prompt-fragment warning (the symlinked CLAUDE.md was skipped) and
    # no skills warning (the symlinked skill dir was skipped).
    assert result.portability_warnings == []
