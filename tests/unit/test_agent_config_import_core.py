"""End-to-end unit tests for the PocketHands agent-config import core
(`.pockethands-patches/v0/openhands/server/agent_config_import/core.py`,
async since patches-v72) against a repo fixture mirroring the user's real
hub2one layout: Cursor `.mdc` rules with frontmatter mirrored as `.md` under
`.claude/rules` (in-batch duplicates), an `.openhands` microagent, a
`.cursor/mcp.json` with one portable and one non-portable server, root
CLAUDE.md + AGENTS.md, and a `.claude/skills/playwright-cli` skill.

Settings-store stand-in note (REQUIRED reading before editing):
the REAL store is `FileSettingsStore` (overlay
`openhands/app_server/settings/file_settings_store.py`): `await load()`
returns the pydantic `Settings` model or None, `await store(settings)`
persists it. We do NOT use the real `Settings` class here because importing
it pulls in fastmcp + the whole openhands SDK (`from fastmcp.mcp_config
import MCPConfig`, `from openhands.sdk.settings import ...`) which are not
installed on this dev box — so `StubSettings`/`StubAgentSettings`/
`StubMCPConfig` below are faithful pydantic stand-ins reproducing exactly
the model surface core.py touches: `.agent_settings`,
`type(...).model_fields` membership of `mcp_config`,
`.model_dump(mode='json', context=...)`, `type(...).model_validate(...)`,
and fastmcp `MCPConfig`'s name-keyed `mcpServers` map with `extra='allow'`
(which preserves the separate PocketHands catalog `servers` map).
"""
from __future__ import annotations

import asyncio
import json
import sys
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel, ConfigDict, Field

# Repo-relative (this file lives at <repo>/tests/unit/...): keeps the suite
# runnable from any checkout location instead of one hardcoded absolute path.
OVERLAY_ROOT = str(
    Path(__file__).resolve().parents[2] / ".pockethands-patches" / "v0"
)
if OVERLAY_ROOT not in sys.path:
    sys.path.insert(0, OVERLAY_ROOT)

from openhands.server.agent_config_import.core import (  # noqa: E402
    ImportResult,
    _is_non_portable_mcp,
    import_agent_config_from_repo,
)


# ─── Faithful stand-ins for the REAL settings models (see module docstring) ──


class StubMCPConfig(BaseModel):
    model_config = ConfigDict(extra="allow")
    mcpServers: dict[str, Any] = Field(default_factory=dict)


class StubAgentSettings(BaseModel):
    model_config = ConfigDict(extra="allow")
    agent_kind: str = "openhands"
    llm: dict[str, Any] = Field(default_factory=lambda: {"model": "stub-model"})
    mcp_config: StubMCPConfig | None = None


class StubSettings(BaseModel):
    model_config = ConfigDict(extra="allow")
    language: str | None = None
    agent_settings: StubAgentSettings = Field(default_factory=StubAgentSettings)


class FakeSettingsStore:
    """Async in-memory mirror of the REAL FileSettingsStore contract:
    `await load() -> Settings | None`, `await store(settings) -> None`."""

    def __init__(self, initial: StubSettings | None = None) -> None:
        self._settings = initial if initial is not None else StubSettings()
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


# ─── hub2one-style repo fixture ───────────────────────────────────────────────

_CURSOR_FRONTMATTER = """---
description: {desc}
globs:
alwaysApply: true
---
"""

# The non-portable entry: command is an absolute host path AND its env leaks
# a host path — both §4.2 host-path blocks. Sanity-checked by a dedicated
# test against `_is_non_portable_mcp` below so the fixture can never drift
# out from under the BLOCK semantics.
_NON_PORTABLE_ENTRY: dict[str, Any] = {
    "command": "/Users/bigsms/.local/bin/marionette_mcp",
    "args": ["--port", "5901"],
    "env": {"MARIONETTE_HOME": "/Users/bigsms/.marionette"},
}

_PORTABLE_ENTRY: dict[str, Any] = {
    "command": "npx",
    "args": ["-y", "@upstash/context7-mcp"],
    "env": {},
}


@pytest.fixture
def hub2one_repo(tmp_path: Path) -> Path:
    """Mirror of the user's real hub2one repo layout."""
    repo = tmp_path / "hub2one"

    # 2x Cursor .mdc rules (with Cursor frontmatter) ...
    cursor_rules = repo / ".cursor" / "rules"
    cursor_rules.mkdir(parents=True)
    for stem in ("flutter-style", "supabase-access"):
        (cursor_rules / f"{stem}.mdc").write_text(
            _CURSOR_FRONTMATTER.format(desc=stem) + f"# {stem} (cursor copy)\n",
            encoding="utf-8",
        )

    # ... mirrored as .md under .claude/rules (same stems → in-batch dups),
    # plus one rule unique to .claude/rules.
    claude_rules = repo / ".claude" / "rules"
    claude_rules.mkdir(parents=True)
    for stem in ("flutter-style", "supabase-access"):
        (claude_rules / f"{stem}.md").write_text(
            f"# {stem} (claude copy)\n", encoding="utf-8"
        )
    (claude_rules / "unique.md").write_text(
        "# unique claude-only rule\n", encoding="utf-8"
    )

    # One OpenHands-native microagent (highest-priority rules dir).
    oh_dir = repo / ".openhands" / "microagents"
    oh_dir.mkdir(parents=True)
    (oh_dir / "oh.md").write_text("# oh microagent\n", encoding="utf-8")

    # .cursor/mcp.json: one portable stdio + one host-path-blocked entry.
    (repo / ".cursor" / "mcp.json").write_text(
        json.dumps(
            {
                "mcpServers": {
                    "context7": _PORTABLE_ENTRY,
                    "marionette-local": _NON_PORTABLE_ENTRY,
                }
            }
        ),
        encoding="utf-8",
    )

    # Root system-prompt fragments.
    (repo / "CLAUDE.md").write_text("# hub2one Claude notes\n", encoding="utf-8")
    (repo / "AGENTS.md").write_text("# hub2one agent notes\n", encoding="utf-8")

    # One Claude skill.
    skill_dir = repo / ".claude" / "skills" / "playwright-cli"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text(
        "# playwright-cli skill\n", encoding="utf-8"
    )

    return repo


def _run_import(
    repo: Path,
    store: FakeSettingsStore,
    microagents_dir: Path,
    dry_run: bool = False,
) -> ImportResult:
    return asyncio.run(
        import_agent_config_from_repo(
            repo_path=repo,
            user_id="github:42229769",
            settings_store=store,
            user_microagents_dir=microagents_dir,
            dry_run=dry_run,
        )
    )


# ─── Fixture sanity: the crafted entry really IS blocked ──────────────────────


def test_fixture_non_portable_entry_is_blocked() -> None:
    assert _is_non_portable_mcp({"name": "marionette-local", **_NON_PORTABLE_ENTRY})
    assert _is_non_portable_mcp({"name": "context7", **_PORTABLE_ENTRY}) is None


# ─── The headline import ──────────────────────────────────────────────────────


def test_hub2one_full_import(tmp_path: Path, hub2one_repo: Path) -> None:
    store = FakeSettingsStore()
    user_dir = tmp_path / "user_microagents"

    result = _run_import(hub2one_repo, store, user_dir)

    assert result.errors == []

    # Rules: unique stems only — oh (.openhands), flutter-style +
    # supabase-access (first hit in .claude/rules), unique (.claude/rules).
    # The two .cursor/rules/*.mdc copies are in-batch duplicates.
    assert result.synced_rules == 4
    assert result.skipped_duplicate >= 2
    written = sorted(p.name for p in user_dir.glob("*.md"))
    assert written == ["flutter-style.md", "oh.md", "supabase-access.md", "unique.md"]
    # Priority: the .claude/rules copy won over the .cursor .mdc copy.
    assert "claude copy" in (user_dir / "flutter-style.md").read_text(
        encoding="utf-8"
    )

    # MCP: the portable npx entry imported into mcpServers; the host-path
    # entry blocked + reported.
    assert result.synced_mcp_servers == 1
    assert result.skipped_non_portable == 1
    assert store.store_calls == 1
    assert store.stored_with is not None
    servers = store.stored_with.agent_settings.mcp_config.mcpServers
    assert sorted(servers) == ["context7"]
    assert servers["context7"] == _PORTABLE_ENTRY
    blocked = [
        w for w in result.portability_warnings
        if w.startswith("marionette-local:")
    ]
    assert len(blocked) == 1

    # Skills: detected + reported in ONE warning, never counted as synced.
    assert result.synced_skills == 0
    assert (
        "skills detected (1): playwright-cli — skills import is not yet "
        "supported here; they still auto-load inside chats started from "
        "this repo." in result.portability_warnings
    )

    # System-prompt fragments: AGENTS.md + CLAUDE.md (no .claude/CLAUDE.md in
    # this fixture) counted, not folded.
    fragment_warnings = [
        w for w in result.portability_warnings
        if "system-prompt fragments seen" in w
    ]
    assert len(fragment_warnings) == 1
    assert "(2)" in fragment_warnings[0]

    # to_dict keys: the exact contract Flutter parses.
    d = result.to_dict()
    assert set(d.keys()) == {
        "synced", "skipped", "errors", "portability_warnings", "timestamp",
    }
    assert d["synced"] == {"rules": 4, "skills": 0, "mcp_servers": 1}
    assert d["skipped"]["non_portable"] == 1
    assert d["skipped"]["duplicate"] >= 2


def test_hub2one_import_is_idempotent(tmp_path: Path, hub2one_repo: Path) -> None:
    """Second run over the same repo: everything dedups, nothing overwrites."""
    store = FakeSettingsStore()
    user_dir = tmp_path / "user_microagents"

    first = _run_import(hub2one_repo, store, user_dir)
    second = _run_import(hub2one_repo, store, user_dir)

    assert first.errors == [] and second.errors == []
    assert second.synced_rules == 0
    assert second.synced_mcp_servers == 0
    # 4 rules now pre-existing + 2 in-batch dups + 1 mcp name taken.
    assert second.skipped_duplicate == 7
    # No second settings write: nothing was added.
    assert store.store_calls == 1


def test_dry_run_reports_without_writing(
    tmp_path: Path, hub2one_repo: Path
) -> None:
    store = FakeSettingsStore()
    user_dir = tmp_path / "user_microagents"

    result = _run_import(hub2one_repo, store, user_dir, dry_run=True)

    assert result.errors == []
    assert result.synced_rules == 4
    assert result.synced_mcp_servers == 1
    assert store.store_calls == 0
    assert not user_dir.exists() or list(user_dir.glob("*.md")) == []


def test_missing_repo_path_reports_error(tmp_path: Path) -> None:
    store = FakeSettingsStore()

    result = asyncio.run(
        import_agent_config_from_repo(
            repo_path=tmp_path / "nope" / "missing",
            user_id="github:42229769",
            settings_store=store,
            user_microagents_dir=tmp_path / "user_microagents",
            dry_run=False,
        )
    )

    assert len(result.errors) == 1
    assert "does not exist" in result.errors[0]
    assert result.synced_rules == 0
    assert result.synced_skills == 0
    assert result.synced_mcp_servers == 0
    assert result.skipped_duplicate == 0
    assert store.load_calls == 0 and store.store_calls == 0
