"""T-8 (Issue #9b) — the per-user Memory toggle gates the memory MCPs.

When a user has ``memory_enabled=false`` in their settings, the desired-state
builder must DROP the memory MCPs (mempalace + obsidian) so the reconciler
deprovisions their per-user resources. The single toggle thus drives both the
managed memory rule (see tests/settings/test_memory_enabled_setting.py) and the
MCP provisioning (PRD T-8 item 2).

ZERO-REGRESSION guard: a settings doc with NO ``memory_enabled`` key (the default
today) leaves desired state unchanged — proven by the default-on test below and
by the pre-existing test_per_user_desired_state.py suite still passing.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserResourceEntry,
    SharedContainerEntry,
    build_desired_state,
)


def _catalog(catalog_dir: Path) -> None:
    import yaml as _yaml

    for name, category, rtype in [
        ("mempalace", "A", "sqlite_file"),
        ("obsidian", "A", "vault_dir"),
        ("shadcn", "D", None),
    ]:
        body: dict[str, Any] = {
            "name": name,
            "image": f"pockethands-mcp-{name}:test",
            "port": 9000,
            "isolation": {"category": category},
        }
        if rtype is not None:
            body["isolation"]["per_user_resource"] = {"type": rtype}
        (catalog_dir / f"{name}.yml").write_text(_yaml.safe_dump(body))


def _write_user(
    settings_dir: Path, uid: str, opt_ins: list[str], *, memory: object = "absent"
) -> None:
    agent: dict[str, Any] = {"mcp_opt_ins": opt_ins}
    if memory != "absent":
        agent["memory_enabled"] = memory
    (settings_dir / f"{uid}.json").write_text(
        json.dumps({"user_id": uid, "agent_settings": agent})
    )


@pytest.fixture
def dirs(tmp_path: Path) -> dict[str, Path]:
    catalog_dir = tmp_path / "catalog"
    settings_dir = tmp_path / "settings"
    catalog_dir.mkdir()
    settings_dir.mkdir()
    _catalog(catalog_dir)
    return {"catalog": catalog_dir, "settings": settings_dir}


def _names(report: Any) -> set[str]:
    out: set[str] = set()
    for e in report.entries:
        out.add(e.mcp_name)
    return out


def test_default_on_keeps_memory_mcps(dirs: dict[str, Path]) -> None:
    """No memory_enabled key → default ON → mempalace/obsidian present."""
    _write_user(dirs["settings"], "alice", ["mempalace", "obsidian", "shadcn"])
    report = build_desired_state(dirs["settings"], dirs["catalog"])
    assert {"mempalace", "obsidian", "shadcn"} <= _names(report)


def test_explicit_true_keeps_memory_mcps(dirs: dict[str, Path]) -> None:
    _write_user(
        dirs["settings"], "alice", ["mempalace", "obsidian"], memory=True
    )
    report = build_desired_state(dirs["settings"], dirs["catalog"])
    assert {"mempalace", "obsidian"} <= _names(report)


def test_disabled_drops_memory_mcps_only(dirs: dict[str, Path]) -> None:
    """memory_enabled=false → mempalace/obsidian dropped, other MCPs kept."""
    _write_user(
        dirs["settings"],
        "alice",
        ["mempalace", "obsidian", "shadcn"],
        memory=False,
    )
    report = build_desired_state(dirs["settings"], dirs["catalog"])
    names = _names(report)
    assert "mempalace" not in names
    assert "obsidian" not in names
    # Non-memory MCP is untouched.
    assert "shadcn" in names
    # No per-user resource entry for the dropped MCPs either.
    assert not any(
        isinstance(e, PerUserResourceEntry)
        and e.mcp_name in ("mempalace", "obsidian")
        for e in report.entries
    )


def test_disabled_logs_skip(
    dirs: dict[str, Path], caplog: pytest.LogCaptureFixture
) -> None:
    _write_user(
        dirs["settings"], "alice", ["mempalace", "obsidian"], memory=False
    )
    with caplog.at_level("INFO"):
        build_desired_state(dirs["settings"], dirs["catalog"])
    assert any(
        "memory_disabled_skip user=alice" in m for m in caplog.messages
    )


def test_per_user_isolation_one_user_off_other_on(dirs: dict[str, Path]) -> None:
    """User A off, user B on → A loses memory MCPs, B keeps them."""
    _write_user(
        dirs["settings"], "alice", ["mempalace", "obsidian"], memory=False
    )
    _write_user(dirs["settings"], "bob", ["mempalace", "obsidian"])
    report = build_desired_state(dirs["settings"], dirs["catalog"])
    per_user = {
        (e.mcp_name, e.user_safe_id)
        for e in report.entries
        if isinstance(e, PerUserResourceEntry)
    }
    assert ("mempalace", "bob") in per_user
    assert ("obsidian", "bob") in per_user
    assert ("mempalace", "alice") not in per_user
    assert ("obsidian", "alice") not in per_user
    # Shared container for the category-A MCP still appears (driven by bob).
    assert any(
        isinstance(e, SharedContainerEntry) and e.mcp_name == "mempalace"
        for e in report.entries
    )
