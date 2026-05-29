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

Portability filter for MCP (PRD §7.3 / §4.2 BLOCK semantics, tracker T19):
non-portable servers are SKIPPED + reported (counted in
`skipped_non_portable` with a `portability_warnings` entry), never imported,
so dead entries that can't run in the server sandbox never land in the
user's settings. The §4.2 classification (mirrored from the Dart side) drives
the decision via `classify_mcp_entry`:
  - command starts with /Users/, /home/<user>/, or C:\\ → host-path → blocked
  - args/env contain "127.0.0.1" or "localhost" → local-network ref → blocked
  - known local-only launcher / package → blocked
  - recognised self-contained runner (uvx/npx/bunx/pipx) or url-remote → import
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


# ─── §4.2 portability classifier (server-authoritative) ───────────────────────
#
# `classify_mcp_entry` is the Python mirror of the Flutter/Dart
# `classifyMcpEntry` (pockethands/lib/features/settings/mcp/mcp_classify.dart,
# tracker T1). It is the SINGLE source of truth the server uses to decide
# whether a user-supplied MCP entry may be added (PRD §4.2 / §4.4 — "never
# trust the client"). Both this and the Dart version MUST agree on the §10.2
# truth table: remote ok, stdio host-path blocked, uvx-package allowed,
# localhost blocked, Windows path blocked, conservative-default blocked.
#
# It is pure + total: any shape it can't read becomes a non-portable
# `transport='unknown'` result rather than an exception.

# Self-contained package runners: download + run a package in the sandbox with
# no pre-installed host dependency. Conservative allowlist — anything not here
# is treated as non-portable (mirrors Dart `_selfContainedRunners`).
_SELF_CONTAINED_RUNNERS: frozenset[str] = frozenset(
    {"uvx", "npx", "bunx", "pipx"}
)

# Bare interpreters / launchers that run a LOCAL script or a tool whose system
# dependencies are absent in the user's sandbox container — non-portable even
# though they aren't host paths (mirrors Dart `_localOnlyCommands`).
_LOCAL_ONLY_COMMANDS: frozenset[str] = frozenset(
    {"node", "python", "python3", "deno", "ruby", "go", "dart", "flutter",
     "marionette_mcp"}
)

# Substrings that, anywhere in command/args, flag a known local-only tool whose
# deps are absent in the sandbox (mirrors Dart `_localOnlyPackagePatterns`).
_LOCAL_ONLY_PACKAGE_PATTERNS: tuple[str, ...] = ("@playwright/mcp", "marionette")


def _looks_like_host_path(s: str) -> bool:
    return (
        s.startswith("/Users/")
        or s.startswith("/home/")
        or s.startswith("C:\\")
        or s.startswith("C:/")
    )


def _looks_like_local_network_ref(s: str) -> bool:
    lower = s.lower()
    return "localhost" in lower or "127.0.0.1" in lower


def _command_basename(command: str) -> str:
    """Last path segment of [command], tolerant of `/` and `\\`, lower-cased."""
    base = command
    fwd = base.rfind("/")
    if fwd >= 0:
        base = base[fwd + 1:]
    back = base.rfind("\\")
    if back >= 0:
        base = base[back + 1:]
    return base.lower()


def classify_mcp_entry(entry: dict[str, Any]) -> dict[str, Any]:
    """Classify a single MCP entry for portability (PRD §4.2).

    Returns `{"transport": "remote"|"stdio"|"unknown", "portable": bool,
    "reason": str | None}`. `reason` is None iff `portable` is True. Pure +
    total — never raises. Mirror of the Dart `classifyMcpEntry`.
    """
    if not isinstance(entry, dict):
        return {
            "transport": "unknown",
            "portable": False,
            "reason": "Entry is not an object, so its transport could not be "
            "determined.",
        }

    # --- Remote (url-based) → always portable (§4.2 / §4.3). --------------
    url = entry.get("url")
    if isinstance(url, str) and url.strip():
        return {"transport": "remote", "portable": True, "reason": None}

    # --- stdio path -------------------------------------------------------
    command = entry.get("command")
    if not isinstance(command, str) or not command.strip():
        return {
            "transport": "unknown",
            "portable": False,
            "reason": "Entry has neither a URL nor a command, so its transport "
            "could not be determined.",
        }
    cmd = command.strip()

    args: list[str] = [a for a in entry.get("args", []) if isinstance(a, str)] \
        if isinstance(entry.get("args"), list) else []
    env_values: list[str] = []
    raw_env = entry.get("env")
    if isinstance(raw_env, dict):
        env_values = [v for v in raw_env.values() if isinstance(v, str)]

    # (1) command is an absolute host path.
    if _looks_like_host_path(cmd):
        shown = cmd if len(cmd) <= 60 else f"{cmd[:60]}…"
        return {
            "transport": "stdio",
            "portable": False,
            "reason": f'The command is an absolute path on your own machine '
            f'("{shown}"), which does not exist in the server sandbox.',
        }

    # (2) host-path / localhost references anywhere in command / args / env.
    for s in (cmd, *args, *env_values):
        if _looks_like_host_path(s):
            return {
                "transport": "stdio",
                "portable": False,
                "reason": "This entry references a path on your own machine, "
                "which does not exist in the server sandbox.",
            }
        if _looks_like_local_network_ref(s):
            return {
                "transport": "stdio",
                "portable": False,
                "reason": "This entry points at localhost / 127.0.0.1, which on "
                "the server refers to the sandbox, not your machine.",
            }

    # (3) known local-only launcher / package.
    base = _command_basename(cmd)
    if base in _LOCAL_ONLY_COMMANDS:
        return {
            "transport": "stdio",
            "portable": False,
            "reason": f'"{base}" runs a local tool whose dependencies are not '
            "installed in the server sandbox.",
        }
    for s in (cmd, *args):
        lower = s.lower()
        for pat in _LOCAL_ONLY_PACKAGE_PATTERNS:
            if pat in lower:
                return {
                    "transport": "stdio",
                    "portable": False,
                    "reason": "This looks like a tool that runs on your own "
                    f'machine ("{pat}"); a server-side version may be available '
                    "under Recommended MCPs.",
                }

    # (4) recognised self-contained package runner → portable.
    if base in _SELF_CONTAINED_RUNNERS:
        return {"transport": "stdio", "portable": True, "reason": None}

    # (5) conservative default — unrecognised stdio command is non-portable.
    return {
        "transport": "stdio",
        "portable": False,
        "reason": "This stdio command is not a recognised self-contained "
        "package runner, so it may not work in the server sandbox. Request it "
        "and we'll look at adding a server-side version.",
    }


def _is_non_portable_mcp(server: dict[str, Any]) -> str | None:
    """Returns reason string if non-portable, else None.

    Thin wrapper over `classify_mcp_entry` (T3) so the repo-import path and the
    validate-on-add endpoint share ONE classification. The repo importer now
    BLOCKS non-portable entries (skip + report; PRD §7.3 / §4.2, tracker T19) —
    a non-None reason means the entry is not imported.
    """
    classification = classify_mcp_entry(server)
    return None if classification["portable"] else classification["reason"]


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
            reason = _is_non_portable_mcp(server)
            if reason:
                # §7.3 / §4.2 BLOCK semantics (T19): non-portable entries are
                # SKIPPED + reported, never imported. A dead entry that can't
                # run in the server sandbox must not land in the user's
                # settings. The reason is surfaced so the UI can offer
                # "enable Recommended MCPs" / "Request them".
                result.skipped_non_portable += 1
                result.portability_warnings.append(f"{name}: {reason}")
                continue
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
