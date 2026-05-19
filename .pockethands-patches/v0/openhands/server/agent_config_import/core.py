"""Agent config import — PocketHands Phase E.

Reads from the cloned repo:
  - <repo>/.cursor/mcp.json            → mcp servers
  - <repo>/.cursor/rules/*.md          → rules (filename = stem)
  - <repo>/.claude/CLAUDE.md           → fold into user's global system prompt
  - <repo>/.openhands/microagents/*.md → already auto-loaded by upstream;
                                          we copy to the user's namespace so
                                          they survive past this repo
  - <repo>/AGENTS.md                   → fold into user's global system prompt

Writes to (per-user-namespaced server-side):
  - User's `agent_settings.mcp_config.servers` (dedup by `name`)
  - User's `~/.openhands/users/<user_id>/microagents/*.md` (dedup by filename)
  - User's `agent_settings.global_system_prompt` (append blocks, dedup by
    repo-path-prefixed heading)

Dedup rule: NEVER overwrite an existing entry. If `<name>` already exists
in mcp_config.servers, skip with reason="duplicate". If `<filename>.md`
already exists in user's microagents/, skip with reason="duplicate".

Portability filter for MCP (per user instruction "copy ALL verbatim",
this filter is logging-only — it DOES NOT skip non-portable servers,
just tags them in the result so the UI can warn the user):
  - command starts with /Users/, /home/<user>/, or C:\\ → "mac-path"
  - args contain "127.0.0.1" or "localhost" → "mac-localhost"
  - env values contain "127.0.0.1" or "localhost" → "mac-localhost"
"""

from __future__ import annotations

import json
import logging
import os
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)


@dataclass
class ImportResult:
    synced_rules: int = 0
    synced_skills: int = 0
    synced_mcp_servers: int = 0
    skipped_duplicate: int = 0
    skipped_non_portable: int = 0
    errors: list[str] = field(default_factory=list)
    portability_warnings: list[str] = field(default_factory=list)
    timestamp_iso: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "synced": {
                "rules": self.synced_rules,
                "skills": self.synced_skills,
                "mcp_servers": self.synced_mcp_servers,
            },
            "skipped": {
                "duplicate": self.skipped_duplicate,
                "non_portable": self.skipped_non_portable,
            },
            "errors": self.errors,
            "portability_warnings": self.portability_warnings,
            "timestamp": self.timestamp_iso,
        }


def _is_non_portable_mcp(server: dict[str, Any]) -> str | None:
    """Returns reason string if non-portable, else None."""
    cmd = server.get("command", "")
    if isinstance(cmd, str) and (
        cmd.startswith("/Users/") or cmd.startswith("/home/")
        or cmd.startswith("C:\\") or cmd.startswith("C:/")
    ):
        return f"mac-path command: {cmd[:60]}"
    args = server.get("args", [])
    if isinstance(args, list):
        for a in args:
            if isinstance(a, str) and ("/Users/" in a or "/home/" in a):
                return f"mac-path arg: {a[:60]}"
            if isinstance(a, str) and ("127.0.0.1" in a or "localhost" in a):
                return f"mac-localhost arg: {a[:60]}"
    env = server.get("env", {})
    if isinstance(env, dict):
        for k, v in env.items():
            if isinstance(v, str) and ("127.0.0.1" in v or "localhost" in v):
                return f"mac-localhost env {k}: {v[:60]}"
    return None


def _load_repo_mcp(repo_path: Path) -> list[dict[str, Any]]:
    """Read .cursor/mcp.json and convert to OpenHands' mcp_config.servers
    list shape: [{name, command, args, env}, ...].

    Cursor's format is `{ "mcpServers": { "<name>": {command, args, env} } }`.
    OpenHands' format is `{ "servers": [{name, command, args, env}] }`.
    """
    p = repo_path / ".cursor" / "mcp.json"
    if not p.exists():
        return []
    try:
        with p.open() as f:
            data = json.load(f)
    except Exception as e:
        logger.warning("Could not parse %s: %s", p, e)
        return []
    raw = data.get("mcpServers", {})
    if not isinstance(raw, dict):
        return []
    out: list[dict[str, Any]] = []
    for name, server in raw.items():
        if not isinstance(server, dict):
            continue
        out.append({
            "name": name,
            "command": server.get("command", ""),
            "args": server.get("args", []),
            "env": server.get("env", {}),
        })
    return out


def _load_repo_microagents(repo_path: Path) -> list[tuple[str, str]]:
    """Returns list of (filename_without_ext, content). Reads BOTH:
      - <repo>/.openhands/microagents/*.md (preferred — already OpenHands format)
      - <repo>/.cursor/rules/*.md          (fallback; treated as always-on rules)
    """
    out: list[tuple[str, str]] = []
    for sub in (".openhands/microagents", ".cursor/rules"):
        d = repo_path / sub
        if not d.is_dir():
            continue
        for md in sorted(d.glob("*.md")):
            try:
                content = md.read_text(encoding="utf-8")
            except Exception as e:
                logger.warning("Could not read %s: %s", md, e)
                continue
            out.append((md.stem, content))
    return out


def _load_repo_system_prompt_fragments(repo_path: Path) -> list[tuple[str, str]]:
    """Returns list of (source_label, content) for system-prompt-folding.
    Sources: AGENTS.md, .claude/CLAUDE.md."""
    out: list[tuple[str, str]] = []
    for rel in ("AGENTS.md", ".claude/CLAUDE.md"):
        p = repo_path / rel
        if p.exists():
            try:
                out.append((rel, p.read_text(encoding="utf-8")))
            except Exception as e:
                logger.warning("Could not read %s: %s", p, e)
    return out


def import_agent_config_from_repo(
    repo_path: str | Path,
    user_id: str,
    settings_store: Any,   # FileSettingsStore (per-user-namespaced post-patches-v3)
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
) -> ImportResult:
    """Top-level entry point. Idempotent. Never overwrites."""
    from datetime import datetime, timezone
    result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())
    repo_path = Path(repo_path)
    if not repo_path.is_dir():
        result.errors.append(f"repo_path {repo_path} does not exist")
        return result

    # --- 1. MCP servers ---
    try:
        repo_mcp = _load_repo_mcp(repo_path)
        # Pull current user settings to read existing servers
        current_settings = settings_store.load() or {}
        agent_settings = current_settings.setdefault("agent_settings", {})
        mcp_config = agent_settings.setdefault("mcp_config", {})
        existing_servers = mcp_config.setdefault("servers", [])
        existing_names = {s.get("name") for s in existing_servers if isinstance(s, dict)}

        for server in repo_mcp:
            name = server.get("name")
            if not name:
                continue
            if name in existing_names:
                result.skipped_duplicate += 1
                continue
            warn = _is_non_portable_mcp(server)
            if warn:
                result.portability_warnings.append(f"{name}: {warn}")
                # NOTE: per user instruction, we IMPORT ANYWAY. The warning
                # is informational so the Flutter UI can render "this won't
                # work until Phase F installs the docker-compose host".
            if not dry_run:
                existing_servers.append(server)
            result.synced_mcp_servers += 1

        if not dry_run:
            settings_store.save(current_settings)
    except Exception as e:
        result.errors.append(f"mcp import failed: {e}")

    # --- 2. Microagents / rules ---
    try:
        if not dry_run:
            user_microagents_dir.mkdir(parents=True, exist_ok=True)
        existing_md = {p.stem for p in user_microagents_dir.glob("*.md")} if user_microagents_dir.exists() else set()
        for stem, content in _load_repo_microagents(repo_path):
            if stem in existing_md:
                result.skipped_duplicate += 1
                continue
            if not dry_run:
                target = user_microagents_dir / f"{stem}.md"
                target.write_text(content, encoding="utf-8")
            result.synced_rules += 1
    except Exception as e:
        result.errors.append(f"microagents import failed: {e}")

    # --- 3. System-prompt fragments ---
    # We don't actually fold these in v1 (depends on T-E2 from sibling plan
    # being shipped — global_system_prompt field on Settings). For now,
    # we just count them as "would-be-synced" so the user sees we noticed
    # them.
    try:
        fragments = _load_repo_system_prompt_fragments(repo_path)
        if fragments:
            result.portability_warnings.append(
                f"system-prompt fragments seen ({len(fragments)}) — folding "
                f"deferred until T-E2 (global_system_prompt field) ships"
            )
    except Exception as e:
        result.errors.append(f"system-prompt scan failed: {e}")

    return result
