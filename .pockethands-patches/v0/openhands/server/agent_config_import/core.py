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

Shared importer contract (PRD §7.5, tracker T20):
  - `parse_mcp_json(text|dict) -> list[entry]` normalises a pasted/loaded MCP
    JSON blob (Cursor/Claude `mcpServers` OR OpenHands native `*_servers`) into
    classifier-shaped entries (mirror of the Dart `parseMcpPasteJson`).
  - `classify(entry)` is the §4.2 portability gate (alias of
    `classify_mcp_entry`).
  - `import_into_user_namespace(...)` is the ONE write path: it takes already
    parsed MCP entries + microagents + system-prompt fragments and writes them
    into the caller's namespace, returning an `ImportResult`.
Both paste (§7.2) and repo (§7.3) import flow through the same core:
`import_agent_config_from_repo` is now a thin caller that reads the repo and
delegates to `import_into_user_namespace`.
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


# Public §7.5 contract alias: callers refer to the classification step as
# `classify(entry)` (matches the PRD §7.5 / Dart naming). Same function, same
# return shape.
classify = classify_mcp_entry


# ─── §7.5 shared parser (mirror of Dart parseMcpPasteJson) ────────────────────


def _name_from_url(url: str) -> str | None:
    """Short name from a URL host, e.g. https://mcp.example.com/x →
    mcp.example.com. Returns None if no host can be read. Mirror of the Dart
    `_nameFromUrl`."""
    from urllib.parse import urlparse
    try:
        host = urlparse(url).hostname
    except Exception:
        return None
    return host or None


def _normalise_server(name: str, server: dict[str, Any]) -> dict[str, Any]:
    """Normalise one Cursor/Claude `mcpServers` value into a classifier entry.
    A `url` makes it remote; otherwise it is treated as stdio. Mirror of the
    Dart `_normaliseServer` (with the entry's `name` folded in for dedup)."""
    url = server.get("url")
    if isinstance(url, str) and url.strip():
        out: dict[str, Any] = {"name": name, "url": url}
        headers = server.get("headers")
        if isinstance(headers, dict):
            out["headers"] = {str(k): v for k, v in headers.items()}
        return out
    raw_args = server.get("args")
    raw_env = server.get("env")
    return {
        "name": name,
        "command": server.get("command", ""),
        "args": raw_args if isinstance(raw_args, list) else [],
        "env": raw_env if isinstance(raw_env, dict) else {},
    }


def _append_remote_servers(
    items: list[Any], source_key: str, out: list[dict[str, Any]]
) -> None:
    """Append OpenHands `sse_servers`/`shttp_servers` items as remote entries.
    Each item is a bare URL string or `{url, api_key, name?}`. Mirror of the
    Dart `_appendRemoteServers`."""
    prefix = "sse" if source_key == "sse_servers" else "shttp"
    for i, item in enumerate(items):
        url: str | None = None
        api_key: str | None = None
        name: str | None = None
        if isinstance(item, str):
            url = item
        elif isinstance(item, dict):
            if isinstance(item.get("url"), str):
                url = item["url"]
            if isinstance(item.get("api_key"), str):
                api_key = item["api_key"]
            if isinstance(item.get("name"), str):
                name = item["name"]
        else:
            continue
        if not url or not url.strip():
            continue
        entry: dict[str, Any] = {
            "name": name or _name_from_url(url) or f"{prefix}-{i + 1}",
            "url": url,
        }
        if api_key:
            entry["headers"] = {"Authorization": f"Bearer {api_key}"}
        out.append(entry)


def _append_stdio_servers(items: list[Any], out: list[dict[str, Any]]) -> None:
    """Append OpenHands `stdio_servers` items as stdio entries. Each item is
    `{name, command, args, env}`. Mirror of the Dart `_appendStdioServers`."""
    for i, item in enumerate(items):
        if not isinstance(item, dict):
            continue
        raw_name = item.get("name")
        name = raw_name if isinstance(raw_name, str) and raw_name else f"stdio-{i + 1}"
        raw_args = item.get("args")
        raw_env = item.get("env")
        out.append({
            "name": name,
            "command": item.get("command", ""),
            "args": raw_args if isinstance(raw_args, list) else [],
            "env": raw_env if isinstance(raw_env, dict) else {},
        })


def parse_mcp_json(source: str | dict[str, Any]) -> list[dict[str, Any]]:
    """Parse a pasted/loaded MCP JSON blob into normalised entries (PRD §7.5).

    Accepts EITHER a raw JSON string (the §7.2 paste flow) OR an already-decoded
    dict (the §7.3 repo flow / a settings round-trip). Recognises BOTH shapes a
    user is likely to copy-paste:
      - Cursor / Claude:  {"mcpServers": {"<name>": {command|url, args, env}}}
      - OpenHands native: {"sse_servers": [...], "shttp_servers": [...],
                           "stdio_servers": [...]}

    Returns a list of normalised entries, each a dict carrying a "name" plus the
    classifier-shaped fields (remote → {url, headers}; stdio → {command, args,
    env}) so every entry can be run straight through `classify` (§4.2).

    Pure + total: blank input, malformed JSON, a wrong top-level type, or an
    unrecognised shape return `[]` (logged), never raise. Mirror of the Dart
    `parseMcpPasteJson` / `parseMcpConfigMap` (mcp_paste_parser.dart).
    """
    if isinstance(source, str):
        text = source.strip()
        if not text:
            return []
        try:
            data: Any = json.loads(text)
        except Exception as e:
            logger.warning("parse_mcp_json: invalid JSON: %s", e)
            return []
    elif isinstance(source, dict):
        data = source
    else:
        return []

    if not isinstance(data, dict):
        return []

    # --- Cursor / Claude shape: {"mcpServers": {"<name>": {...}}} ----------
    mcp_servers = data.get("mcpServers")
    if mcp_servers is not None:
        if not isinstance(mcp_servers, dict):
            return []
        out: list[dict[str, Any]] = []
        for name, server in mcp_servers.items():
            if isinstance(server, dict):
                out.append(_normalise_server(str(name), server))
        return out

    # --- OpenHands native shape: {"sse_servers": [...], ...} ----------------
    remote_keys = ("sse_servers", "shttp_servers")
    stdio_key = "stdio_servers"
    has_native = stdio_key in data or any(k in data for k in remote_keys)
    if has_native:
        out = []
        for key in remote_keys:
            lst = data.get(key)
            if isinstance(lst, list):
                _append_remote_servers(lst, key, out)
        stdio_list = data.get(stdio_key)
        if isinstance(stdio_list, list):
            _append_stdio_servers(stdio_list, out)
        return out

    logger.warning(
        "parse_mcp_json: no mcpServers / *_servers key — not an MCP config"
    )
    return []


def _load_repo_mcp(repo_path: Path) -> list[dict[str, Any]]:
    """Read .cursor/mcp.json and normalise to classifier-shaped entries via the
    shared `parse_mcp_json` (§7.5) — the same parser the paste flow uses, so
    repo + paste import are guaranteed to normalise identically.

    Cursor's format is `{ "mcpServers": { "<name>": {command|url, args, env} } }`.
    Returns `[{name, command, args, env}, ...]` for stdio entries (and
    `{name, url, headers}` for any url-based entry). Malformed/missing → [].
    """
    p = repo_path / ".cursor" / "mcp.json"
    if not p.exists():
        return []
    try:
        text = p.read_text(encoding="utf-8")
    except Exception as e:
        logger.warning("Could not read %s: %s", p, e)
        return []
    return parse_mcp_json(text)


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


def import_into_user_namespace(
    user_id: str,
    entries: list[dict[str, Any]],
    microagents: list[tuple[str, str]],
    prompts: list[tuple[str, str]],
    settings_store: Any,   # FileSettingsStore (per-user-namespaced post-patches-v3)
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
) -> ImportResult:
    """Shared importer core (PRD §7.5, tracker T20).

    The ONE write path both paste (§7.2) and repo (§7.3) import flow through.
    Takes already-parsed inputs:
      - `entries`     — MCP entries (from `parse_mcp_json` or the repo loader),
                        each a dict carrying a "name" + classifier-shaped fields.
      - `microagents` — list of `(stem, content)`; written as user microagents.
      - `prompts`     — list of `(label, content)` system-prompt fragments;
                        folding is deferred until T-E2 (counted only).

    Writes ONLY to the caller's own namespace (settings_store + the user's
    microagents dir). Idempotent; NEVER overwrites — dedup by MCP `name` and by
    microagent filename. Non-portable MCPs are SKIPPED + reported (§4.2 BLOCK,
    T19). Each section is independently guarded so one failure can't abort the
    others.
    """
    from datetime import datetime, timezone
    result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())

    # --- 1. MCP servers ---
    try:
        # Pull current user settings to read existing servers
        current_settings = settings_store.load() or {}
        agent_settings = current_settings.setdefault("agent_settings", {})
        mcp_config = agent_settings.setdefault("mcp_config", {})
        existing_servers = mcp_config.setdefault("servers", [])
        existing_names = {s.get("name") for s in existing_servers if isinstance(s, dict)}

        for server in entries:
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
        for stem, content in microagents:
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
        if prompts:
            result.portability_warnings.append(
                f"system-prompt fragments seen ({len(prompts)}) — folding "
                f"deferred until T-E2 (global_system_prompt field) ships"
            )
    except Exception as e:
        result.errors.append(f"system-prompt scan failed: {e}")

    return result


def import_agent_config_from_repo(
    repo_path: str | Path,
    user_id: str,
    settings_store: Any,   # FileSettingsStore (per-user-namespaced post-patches-v3)
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
) -> ImportResult:
    """Top-level repo entry point (PRD §7.3). Idempotent. Never overwrites.

    Now a THIN caller of the shared `import_into_user_namespace` (§7.5, T20):
    it reads the MCP / microagent / system-prompt sources out of the cloned
    repo, then delegates ALL write/dedup/classify logic to the shared core so
    paste (§7.2) and repo (§7.3) produce an identical `ImportResult`.
    """
    repo_path = Path(repo_path)
    if not repo_path.is_dir():
        from datetime import datetime, timezone
        result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())
        result.errors.append(f"repo_path {repo_path} does not exist")
        return result

    entries = _load_repo_mcp(repo_path)
    microagents = _load_repo_microagents(repo_path)
    prompts = _load_repo_system_prompt_fragments(repo_path)

    return import_into_user_namespace(
        user_id=user_id,
        entries=entries,
        microagents=microagents,
        prompts=prompts,
        settings_store=settings_store,
        user_microagents_dir=user_microagents_dir,
        dry_run=dry_run,
    )
