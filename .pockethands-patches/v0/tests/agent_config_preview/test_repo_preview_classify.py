"""Tests for the per-project "read config live from git" classifier.

`repo_preview._classify_repo_tree` runs the SAME loaders + portability
classifier the importer uses over an extracted repo tree, producing per-category
NAMES (not just counts). These tests build a fake repo tree on disk and assert
the preview lists exactly what a `/sync` would import — pure logic, no network,
no tarball, no FastAPI.

Also covers `_safe_extract`'s path-traversal hardening and `_archive_root`'s
single-top-level-dir unwrap, since those are the only non-pure helpers that
don't need a live provider.
"""
from __future__ import annotations

import io
import tarfile
from pathlib import Path

from openhands.server.agent_config_import import repo_preview


def _write(p: Path, content: str) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(content, encoding="utf-8")


def test_classify_lists_rules_skills_mcp_and_notes(tmp_path: Path) -> None:
    repo = tmp_path / "acme-app"
    # A portable rule (openhands microagents — highest priority).
    _write(repo / ".openhands" / "microagents" / "style.md", "# style rule")
    # A Cursor rule with a DIFFERENT stem (so not an in-batch dup).
    _write(repo / ".cursor" / "rules" / "security.mdc", "---\n---\nsec")
    # A portable remote MCP + a non-portable localhost MCP.
    _write(
        repo / ".cursor" / "mcp.json",
        """
        {
          "mcpServers": {
            "remote-ok": { "url": "https://mcp.example.com/shttp" },
            "local-bad": { "command": "node", "args": ["server.js"] }
          }
        }
        """,
    )
    # A detected-only skill.
    _write(repo / ".claude" / "skills" / "playwright-cli" / "SKILL.md", "skill")
    # A system-prompt fragment.
    _write(repo / "AGENTS.md", "# agents")

    preview = repo_preview._classify_repo_tree(repo, "acme/app", "github")

    assert preview.repo == "acme/app"
    assert preview.provider == "github"
    # Both distinct-stem rules import.
    assert sorted(preview.rules) == ["security", "style"]
    # The remote MCP imports; the node one is non-portable.
    assert preview.mcp_servers == ["remote-ok"]
    assert preview.non_portable_mcp == ["local-bad"]
    # Skill is detected-only.
    assert preview.skills == ["playwright-cli"]
    # AGENTS.md seen.
    assert preview.system_prompt_fragments == ["AGENTS.md"]
    # Notes mention BOTH the skill explainer and the non-portable MCP reason.
    joined = " ".join(preview.notes)
    assert "skills detected" in joined
    assert "local-bad:" in joined
    assert not preview.is_empty


def test_classify_empty_repo_is_empty(tmp_path: Path) -> None:
    repo = tmp_path / "bare"
    repo.mkdir()
    _write(repo / "README.md", "nothing to see")

    preview = repo_preview._classify_repo_tree(repo, "x/bare", "github")

    assert preview.rules == []
    assert preview.skills == []
    assert preview.mcp_servers == []
    assert preview.non_portable_mcp == []
    assert preview.system_prompt_fragments == []
    assert preview.is_empty
    # is_empty repos must surface no error — they're a legit state.
    assert preview.error is None


def test_to_dict_shape_matches_wire_contract(tmp_path: Path) -> None:
    repo = tmp_path / "r"
    _write(repo / ".openhands" / "microagents" / "a.md", "rule")
    preview = repo_preview._classify_repo_tree(repo, "o/r", "github")
    d = preview.to_dict()
    assert set(d.keys()) == {
        "repo",
        "provider",
        "rules",
        "skills",
        "mcp_servers",
        "non_portable_mcp",
        "system_prompt_fragments",
        "notes",
        "error",
    }
    assert d["rules"] == ["a"]


def test_safe_extract_drops_path_traversal_and_symlink(tmp_path: Path) -> None:
    # Build a malicious tar with a ../ escape and a symlink member.
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        good = tarfile.TarInfo("repo/.openhands/microagents/ok.md")
        data = b"# ok"
        good.size = len(data)
        tar.addfile(good, io.BytesIO(data))

        evil = tarfile.TarInfo("repo/../../../etc/evil.md")
        evil.size = 4
        tar.addfile(evil, io.BytesIO(b"evil"))

        link = tarfile.TarInfo("repo/link")
        link.type = tarfile.SYMTYPE
        link.linkname = "/etc/passwd"
        tar.addfile(link)
    buf.seek(0)

    dest = tmp_path / "out"
    dest.mkdir()
    with tarfile.open(fileobj=buf, mode="r") as tar:
        repo_preview._safe_extract(tar, dest)

    # The good file landed…
    assert (dest / "repo" / ".openhands" / "microagents" / "ok.md").is_file()
    # …the traversal escape did NOT write outside dest.
    assert not (tmp_path / "etc" / "evil.md").exists()
    # …and the symlink was dropped.
    assert not (dest / "repo" / "link").exists()


def test_archive_root_unwraps_single_top_level_dir(tmp_path: Path) -> None:
    inner = tmp_path / "acme-app-deadbeef"
    (inner / ".openhands").mkdir(parents=True)
    assert repo_preview._archive_root(tmp_path) == inner


def test_archive_url_github_and_gitlab() -> None:
    gh = repo_preview._archive_url("github", "github.com", "acme/app")
    assert gh == "https://api.github.com/repos/acme/app/tarball"
    gl = repo_preview._archive_url("gitlab", "gitlab.com", "acme/app")
    assert gl is not None and "api/v4/projects/acme%2Fapp/repository/archive" in gl
    # Unsupported provider → None (caller surfaces a friendly note).
    assert repo_preview._archive_url("bitbucket", "", "a/b") is None
