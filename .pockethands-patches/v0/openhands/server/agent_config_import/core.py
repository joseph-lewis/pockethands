"""Agent config import — PocketHands Phase E.

Reads from the cloned repo:
  - <repo>/.cursor/mcp.json              → mcp servers
  - <repo>/.openhands/microagents/*.md   → rules (filename = stem; priority 1)
  - <repo>/.claude/rules/*.md|*.mdc      → rules (priority 2)
  - <repo>/.cursor/rules/*.md|*.mdc      → rules (priority 3)
  - <repo>/AGENTS.md, <repo>/CLAUDE.md, <repo>/.claude/CLAUDE.md
                                         → system-prompt fragments (counted)
  - <repo>/.claude/skills/*/SKILL.md     → skills (detected + reported only)

Writes to (per-user-namespaced server-side):
  - User's `agent_settings.mcp_config.mcpServers` (the SDK-canonical
    name-keyed map the conversation builder injects via
    `_merge_custom_mcp_config`; dedup by name — ALSO against the separate
    PocketHands catalog map `mcp_config.servers`, which this importer never
    writes: PRD §3.1 "do not merge them")
  - User's `~/.openhands/users/<user_id>/microagents/*.md` (dedup by filename)

The settings store handed in is an ALREADY-AWAITED ``FileSettingsStore``
instance; its REAL interface is ``await load() -> Settings | None`` and
``await store(settings: Settings) -> None`` (pydantic ``Settings`` model —
see app_server/settings/file_settings_store.py + settings_store.py). The MCP
merge therefore round-trips ``agent_settings`` through the same
dump→validate cycle ``Settings.update()`` uses, preserving every other field.
Because the SDK agent-settings model is ``extra='ignore'``, dict-level
``agent_settings`` keys OTHER subsystems write into the same settings.json
(``mcp_opt_ins``, ``mcp_resources``, ``mcp_opt_in_history``,
``memory_enabled``, profile defaults, ...) would be stripped by that
round-trip — ``_store_preserving_agent_extras`` re-attaches them from a raw
pre-store snapshot, under the same per-user flock the opt-in subsystem takes.

Dedup rule: NEVER overwrite an existing entry. If `<name>` already exists
in mcp_config.mcpServers (or in the catalog's mcp_config.servers map), skip
with reason="duplicate". If `<filename>.md` already exists in user's
microagents/, skip with reason="duplicate". Rule files with the same stem
across source dirs are deduped in-batch (first dir in priority order wins)
and counted as skipped duplicates.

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
    parsed MCP entries + microagents + system-prompt fragments (+ detected
    skill names) and writes them into the caller's namespace, returning an
    `ImportResult`. It is ASYNC (patches-v72): the settings store's
    load/store are coroutines, and calling them without await was the
    patches-v71 prod bug ("'coroutine' object has no attribute 'load'").
Both paste (§7.2) and repo (§7.3) import flow through the same core:
`import_agent_config_from_repo` is now a thin async caller that reads the
repo and delegates to `import_into_user_namespace`.
"""

from __future__ import annotations

import fcntl
import json
import logging
import os
import random
import re
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)

# Pydantic is always present on the production stack (the settings models are
# pydantic), but core.py itself must stay importable without it (it is
# otherwise stdlib-only), so the ValidationError import is guarded.
try:
    from pydantic import ValidationError as _PydanticValidationError
except ImportError:  # pragma: no cover — prod always ships pydantic
    _PydanticValidationError = None  # type: ignore[assignment]

# Exception classes the merged-agent-settings re-validation catches; an empty
# tuple (pydantic absent) simply never matches.
_VALIDATION_ERRORS: tuple[type[BaseException], ...] = (
    (_PydanticValidationError,) if _PydanticValidationError is not None else ()
)


def _sanitized_validation_error(exc: Any) -> str:
    """Sanitise a pydantic ValidationError to error types + field paths ONLY.

    ``str(exc)`` embeds ``input=...`` reprs — for MCP entries those carry the
    entry's ``env`` values (secrets), and the resulting message is returned to
    the client in ``ImportResult.errors`` — so the raw message must never
    escape. ``errors(include_input=False, include_url=False)`` keeps only the
    structural facts (which field, which error type).
    """
    try:
        errors = exc.errors(include_input=False, include_url=False)
    except Exception:  # noqa: BLE001 — sanitiser must never raise
        return "validation failed"
    parts: list[str] = []
    for err in errors:
        loc = ".".join(str(seg) for seg in (err.get("loc") or ()))
        parts.append(f"{loc or '<root>'}: {err.get('type', 'invalid')}")
    return "; ".join(parts) or "validation failed"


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


def _is_unsafe_repo_path(p: Path, repo_root: Path) -> bool:
    """True when ``p`` is a symlink or resolves outside ``repo_root``.

    Symlink hardening for the on-host repo loaders: a crafted repo must never
    make the importer read a file outside its own clone (e.g. a rule symlinked
    at ``~/.ssh/id_rsa`` or ``/etc/passwd`` whose contents would then be
    written into the user's microagents dir / surfaced in results).
    ``repo_root`` must already be ``repo_path.resolve()``.
    """
    try:
        if p.is_symlink():
            return True
        return not p.resolve().is_relative_to(repo_root)
    except OSError:
        return True


# Rule-source dirs, highest priority first: when the same stem appears in
# several dirs, the first dir's copy wins and the later ones count as
# in-batch duplicates (a Cursor-and-Claude dual-config repo typically mirrors
# the same rules under both .claude/rules and .cursor/rules).
_RULE_DIRS: tuple[str, ...] = (
    ".openhands/microagents",
    ".claude/rules",
    ".cursor/rules",
)

# Both Markdown rule extensions: Cursor uses .mdc (with frontmatter), the
# others plain .md. Frontmatter is copied verbatim — OpenHands microagents
# tolerate (and themselves use) YAML frontmatter.
_RULE_GLOBS: tuple[str, ...] = ("*.md", "*.mdc")


def _load_repo_microagents(repo_path: Path) -> tuple[list[tuple[str, str]], int]:
    """Returns ``(rules, in_batch_dup_count)``.

    ``rules`` is a list of ``(filename_without_ext, content)`` collected from
    `_RULE_DIRS` in priority order, globbing `_RULE_GLOBS`. Within the batch,
    stems are deduped — first occurrence wins — and every skipped later
    occurrence is counted in ``in_batch_dup_count`` so the caller can fold it
    into ``ImportResult.skipped_duplicate``.
    """
    out: list[tuple[str, str]] = []
    seen_stems: set[str] = set()
    dup_count = 0
    repo_root = repo_path.resolve()
    for sub in _RULE_DIRS:
        d = repo_path / sub
        if not d.is_dir():
            continue
        files = sorted(
            (p for g in _RULE_GLOBS for p in d.glob(g)),
            key=lambda p: p.name,
        )
        for md in files:
            if _is_unsafe_repo_path(md, repo_root):
                logger.warning(
                    "Skipping symlinked/out-of-tree rule %s", md
                )
                continue
            if md.stem in seen_stems:
                dup_count += 1
                continue
            try:
                content = md.read_text(encoding="utf-8")
            except Exception as e:
                logger.warning("Could not read %s: %s", md, e)
                continue
            seen_stems.add(md.stem)
            out.append((md.stem, content))
    return out, dup_count


def _load_repo_system_prompt_fragments(repo_path: Path) -> list[tuple[str, str]]:
    """Returns list of (source_label, content) for system-prompt-folding.
    Sources: AGENTS.md, CLAUDE.md, .claude/CLAUDE.md."""
    out: list[tuple[str, str]] = []
    repo_root = repo_path.resolve()
    for rel in ("AGENTS.md", "CLAUDE.md", ".claude/CLAUDE.md"):
        p = repo_path / rel
        if p.exists():
            if _is_unsafe_repo_path(p, repo_root):
                logger.warning(
                    "Skipping symlinked/out-of-tree prompt fragment %s", p
                )
                continue
            try:
                out.append((rel, p.read_text(encoding="utf-8")))
            except Exception as e:
                logger.warning("Could not read %s: %s", p, e)
    return out


def _load_repo_skills(repo_path: Path) -> list[str]:
    """Names of dirs under ``<repo>/.claude/skills/`` that contain a SKILL.md.

    Detection only: skills are NOT imported (no server-side skill namespace
    yet) — `import_into_user_namespace` reports them in ONE portability
    warning and `synced.skills` stays honestly at 0. They still auto-load
    inside chats started from this repo, because the sandbox clones the repo
    with its `.claude/skills/` tree intact.
    """
    skills_dir = repo_path / ".claude" / "skills"
    if not skills_dir.is_dir():
        return []
    names: list[str] = []
    repo_root = repo_path.resolve()
    try:
        children = sorted(skills_dir.iterdir(), key=lambda p: p.name)
    except Exception as e:
        logger.warning("Could not list %s: %s", skills_dir, e)
        return []
    for child in children:
        if _is_unsafe_repo_path(child, repo_root):
            logger.warning(
                "Skipping symlinked/out-of-tree skill dir %s", child
            )
            continue
        skill_md = child / "SKILL.md"
        if (
            child.is_dir()
            and skill_md.is_file()
            and not _is_unsafe_repo_path(skill_md, repo_root)
        ):
            names.append(child.name)
    return names


def _catalog_server_names(mcp_dump: dict[str, Any]) -> set[str]:
    """Names already taken by the PocketHands catalog map
    ``mcp_config.servers`` (PRD §3.1 — a SEPARATE subsystem this importer
    never writes to, but must not collide with). Tolerates both the §4.3
    name-keyed map shape and the legacy list-of-{name,...} shape."""
    raw = mcp_dump.get("servers")
    names: set[str] = set()
    if isinstance(raw, dict):
        names.update(str(k) for k in raw)
    elif isinstance(raw, list):
        for entry in raw:
            if isinstance(entry, dict) and isinstance(entry.get("name"), str):
                names.add(entry["name"])
    return names


# ─── Per-user settings flock + agent_settings extras preservation ─────────────
#
# The MCP merge persists through the pydantic ``Settings`` model. The SDK
# ``OpenHandsAgentSettings`` model defaults to ``extra='ignore'``, so dict-level
# keys OTHER PocketHands subsystems write into the SAME
# ``users/<id>/settings.json`` ``agent_settings`` block — ``mcp_opt_ins`` /
# ``mcp_resources`` / ``mcp_opt_in_history`` (mcp_opt_ins/router.py),
# ``memory_enabled`` (app_server/memory_setting.py),
# ``default_ralph_runner_profile`` / ``default_sentinel_review_profile`` — are
# stripped at ``load()`` and a plain ``store()`` would rewrite the file without
# them (catalog opt-in state erased → the reconciler would DEPROVISION the
# user's MCP containers). ``_store_preserving_agent_extras`` is the
# store-then-restore hybrid fix: the model-based ``store()`` runs unchanged
# (OH_SECRET_KEY encryption handling stays inside the store), then any
# top-level ``agent_settings`` keys present in the raw pre-store snapshot but
# missing afterwards are re-attached verbatim and the file is atomically
# rewritten — all under the SAME per-user flock the opt-in subsystem takes, so
# a concurrent opt-in toggle cannot race this read-modify-write.

# Lock-file convention — byte-compatible replicas of
# ``openhands/server/mcp_opt_ins/router.py`` (``LOCKS_DIR_ENV`` /
# ``DEFAULT_LOCKS_DIR`` / ``_USER_SAFE_ID_RE`` / ``_sanitize_user_safe_id`` /
# ``_user_lock``). Replicated rather than imported because that module drags in
# fastapi + yaml + the opt-in queue; if the original ever changes its path
# convention this copy MUST change with it, or the two subsystems stop
# excluding each other.
_LOCKS_DIR_ENV = "OH_USER_LOCKS_DIR"
_DEFAULT_LOCKS_DIR = Path("/data/openhands/.locks")
_USER_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}$")


def _sanitize_user_safe_id(user_id: str) -> str | None:
    """Replica of mcp_opt_ins/router.py::_sanitize_user_safe_id — DO NOT DRIFT.

    ``[^A-Za-z0-9-]`` → ``-``, truncated to 32 chars; None when the result is
    not a valid safe id. The SAME sanitiser the opt-in endpoints apply to the
    SAME raw auth ``user_id`` (e.g. ``github:42229769``), so both subsystems
    derive the SAME lock-file name for the same user.
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r"[^A-Za-z0-9-]", "-", user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


@contextmanager
def _user_lock(user_safe_id: str) -> Iterator[None]:
    """Replica of mcp_opt_ins/router.py::_user_lock — DO NOT DRIFT.

    Exclusive ``fcntl.flock`` on ``<locks_dir>/<user_safe_id>.lock`` (PRD
    §8.4) — the SAME lock file the opt-in read-modify-write holds.
    """
    locks_dir = Path(os.environ.get(_LOCKS_DIR_ENV, str(_DEFAULT_LOCKS_DIR)))
    locks_dir.mkdir(parents=True, exist_ok=True)
    lock_path = locks_dir / f"{user_safe_id}.lock"
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


@contextmanager
def _best_effort_user_lock(user_id: str) -> Iterator[None]:
    """``_user_lock`` keyed by the sanitised caller id; degrades to unlocked.

    Unsanitisable ids never contend with the opt-in subsystem (its endpoints
    400 on them before touching disk), and a locks-dir failure must not turn
    an otherwise-good import into an error — the snapshot/restore still runs,
    just without the flock belt (logged). Lock holders are short-lived file
    RMWs, so the brief synchronous ``flock`` wait is acceptable on the loop
    (the opt-in endpoints offload theirs to a thread for the same reason).
    """
    safe_id = _sanitize_user_safe_id(user_id)
    if safe_id is None:
        yield
        return
    lock = _user_lock(safe_id)
    try:
        lock.__enter__()
    except OSError as exc:
        logger.warning(
            "agent_config_import: could not take per-user settings lock for "
            "%s (%s) — continuing unlocked",
            safe_id,
            exc,
        )
        yield
        return
    try:
        yield
    finally:
        lock.__exit__(None, None, None)


def _raw_settings_path(settings_store: Any) -> Path | None:
    """Absolute on-disk path of the store's settings.json, or None.

    The REAL ``FileSettingsStore`` carries ``path`` (relative, e.g.
    ``users/<safe_id>/settings.json``) + ``file_store``; the upstream
    ``LocalFileStore`` exposes ``get_full_path(path)`` (root-joined, leading
    ``/`` stripped) and a ``root``. Stores with no on-disk file (unit-test
    fakes; S3/GCS file stores) expose neither → None, and the caller falls
    back to a plain model-based ``store()`` with nothing to snapshot.
    """
    rel = getattr(settings_store, "path", None)
    if not isinstance(rel, str) or not rel:
        return None
    file_store = getattr(settings_store, "file_store", None)
    if file_store is None:
        return None
    get_full_path = getattr(file_store, "get_full_path", None)
    if callable(get_full_path):
        try:
            return Path(get_full_path(rel))
        except Exception:  # noqa: BLE001 — remote stores may raise anything
            return None
    root = getattr(file_store, "root", None)
    if isinstance(root, (str, Path)):
        # Mirror LocalFileStore.get_full_path: a leading '/' is stripped.
        return Path(root) / rel.lstrip("/")
    return None


def _read_raw_settings(path: Path) -> dict[str, Any] | None:
    """JSON-parse ``path``: ``{}`` when missing, None when unreadable/garbage."""
    try:
        raw = json.loads(path.read_bytes())
    except FileNotFoundError:
        return {}
    except Exception:  # noqa: BLE001 — unreadable/corrupt raw file
        return None
    return raw if isinstance(raw, dict) else None


def _atomic_rewrite_settings(path: Path, data: dict[str, Any]) -> None:
    """Rewrite the settings file via temp file + ``fsync`` + ``os.replace``.

    Mode 0600 — the file holds ``llm_api_key``. Mirrors
    mcp_opt_ins/router.py::_atomic_write_settings: a crash mid-write leaves
    either the prior file or the fully-written new file.
    """
    tmp = path.parent / (
        f".{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp"
    )
    try:
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600)
        os.fchmod(fd, 0o600)  # umask-proof
        with os.fdopen(fd, "w") as fh:
            json.dump(data, fh)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    finally:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


async def _store_preserving_agent_extras(
    settings_store: Any, current_settings: Any, user_id: str
) -> None:
    """Persist via the store, then re-attach dropped ``agent_settings`` keys.

    The store-then-restore hybrid (see the block comment above): under the
    SAME per-user flock the opt-in subsystem uses,
      1. snapshot the raw settings.json (missing/unreadable → ``{}``),
      2. run the model-based ``await settings_store.store(...)`` unchanged
         (keeps OH_SECRET_KEY encryption handling inside the store),
      3. re-read the raw file; any top-level ``agent_settings`` key present
         before but missing after (stripped by the model's ``extra='ignore'``)
         is re-attached verbatim and the file atomically rewritten —
         everything else in the post-store file is preserved as-is.
    """
    raw_path = _raw_settings_path(settings_store)
    if raw_path is None:
        # No on-disk file to snapshot (unit fakes / remote stores): the model
        # round-trip is the only writer, so a plain store() is all there is.
        await settings_store.store(current_settings)
        return

    with _best_effort_user_lock(user_id):
        raw_before = _read_raw_settings(raw_path) or {}
        before_agent = raw_before.get("agent_settings")
        if not isinstance(before_agent, dict):
            before_agent = {}

        await settings_store.store(current_settings)

        if not before_agent:
            return  # first-ever write / no prior agent block: nothing to lose
        raw_after = _read_raw_settings(raw_path)
        if raw_after is None:
            logger.warning(
                "agent_config_import: settings file %s unreadable after "
                "store() — cannot verify agent_settings extras survived",
                raw_path,
            )
            return
        after_agent = raw_after.get("agent_settings")
        if not isinstance(after_agent, dict):
            return
        dropped = {k: v for k, v in before_agent.items() if k not in after_agent}
        if not dropped:
            return
        after_agent.update(dropped)
        _atomic_rewrite_settings(raw_path, raw_after)
        logger.info(
            "agent_config_import: re-attached %d agent_settings key(s) the "
            "settings model round-trip dropped: %s",
            len(dropped),
            ", ".join(sorted(dropped)),
        )


async def import_into_user_namespace(
    user_id: str,
    entries: list[dict[str, Any]],
    microagents: list[tuple[str, str]],
    prompts: list[tuple[str, str]],
    settings_store: Any,   # ALREADY-AWAITED FileSettingsStore instance
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
    skills: list[str] | None = None,
) -> ImportResult:
    """Shared importer core (PRD §7.5, tracker T20). ASYNC since patches-v72.

    The ONE write path both paste (§7.2) and repo (§7.3) import flow through.
    Takes already-parsed inputs:
      - `entries`     — MCP entries (from `parse_mcp_json` or the repo loader),
                        each a dict carrying a "name" + classifier-shaped fields.
      - `microagents` — list of `(stem, content)`; written as user microagents.
      - `prompts`     — list of `(label, content)` system-prompt fragments;
                        folding is deferred until T-E2 (counted only).
      - `skills`      — optional list of detected skill names (repo flow only);
                        reported in ONE portability warning, never imported,
                        `synced.skills` stays 0.

    ``settings_store`` is an ALREADY-AWAITED ``FileSettingsStore``:
    ``await settings_store.load()`` returns the user's pydantic ``Settings``
    model (or ``None`` when no settings file exists yet) and
    ``await settings_store.store(settings)`` persists it. The patches-v71
    prod bug was calling these as sync functions ("'coroutine' object has no
    attribute 'load'") AND treating the result as a raw dict — neither ever
    worked. The merge below mutates ``agent_settings`` through the same
    dump→validate→``object.__setattr__`` cycle ``Settings.update()`` uses
    (settings_models.py), so every sibling field (llm, profiles, opt-ins,
    catalog servers map, global_system_prompt, ...) round-trips untouched.

    Writes ONLY to the caller's own namespace (settings_store + the user's
    microagents dir). Idempotent; NEVER overwrites — dedup by MCP `name`
    (against BOTH `mcp_config.mcpServers` and the catalog's
    `mcp_config.servers` map) and by microagent filename. Non-portable MCPs
    are SKIPPED + reported (§4.2 BLOCK, T19). Each section is independently
    guarded so one failure can't abort the others.
    """
    from datetime import datetime, timezone
    result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())

    # --- 1. MCP servers ---
    # Skip the settings round-trip entirely when there is nothing to merge:
    # rules-only imports must not touch (or create) the settings file.
    if entries:
        try:
            current_settings = await settings_store.load()
            if current_settings is None:
                # First-ever settings write for this user. Lazy import: the
                # Settings model drags in the whole SDK — keep it out of
                # module import time (and out of unit-test envs that fake
                # the store and never hit this branch).
                from openhands.app_server.settings.settings_models import (
                    Settings,
                )
                current_settings = Settings()

            agent_settings = current_settings.agent_settings
            if "mcp_config" not in type(agent_settings).model_fields:
                # ACPAgentSettings has no mcp_config — there is nowhere to
                # put user MCP servers for that agent kind.
                raise RuntimeError(
                    "current agent settings "
                    f"(agent_kind={getattr(agent_settings, 'agent_kind', '?')!r}) "
                    "do not support MCP servers"
                )

            # Same dump context Settings.update() uses — secrets round-trip
            # as plain values so re-validation can't corrupt them.
            agent_dump = agent_settings.model_dump(
                mode="json", context={"expose_secrets": True}
            )
            mcp_dump = agent_dump.get("mcp_config")
            if not isinstance(mcp_dump, dict):
                mcp_dump = {}
            mcp_servers = mcp_dump.get("mcpServers")
            if not isinstance(mcp_servers, dict):
                mcp_servers = {}
            mcp_dump["mcpServers"] = mcp_servers

            existing_names: set[str] = (
                {str(k) for k in mcp_servers} | _catalog_server_names(mcp_dump)
            )

            added = 0
            for server in entries:
                name = server.get("name")
                if not name:
                    continue
                if name in existing_names:
                    result.skipped_duplicate += 1
                    continue
                reason = _is_non_portable_mcp(server)
                if reason:
                    # §7.3 / §4.2 BLOCK semantics (T19): non-portable entries
                    # are SKIPPED + reported, never imported. A dead entry
                    # that can't run in the server sandbox must not land in
                    # the user's settings. The reason is surfaced so the UI
                    # can offer "enable Recommended MCPs" / "Request them".
                    result.skipped_non_portable += 1
                    result.portability_warnings.append(f"{name}: {reason}")
                    continue
                # The entry's `name` becomes the map key (fastmcp shape);
                # the rest ({command,args,env} | {url,headers}) validates as
                # Stdio/RemoteMCPServer when the model re-validates below.
                mcp_servers[name] = {
                    k: v for k, v in server.items() if k != "name"
                }
                existing_names.add(name)
                added += 1
                result.synced_mcp_servers += 1

            if added and not dry_run:
                agent_dump["mcp_config"] = mcp_dump
                try:
                    new_agent_settings = type(agent_settings).model_validate(
                        agent_dump
                    )
                except _VALIDATION_ERRORS as exc:
                    # Full detail (with inputs) stays server-side; the client
                    # only ever sees error types + field paths — a raw
                    # str(ValidationError) embeds input reprs, which for MCP
                    # entries can carry env secrets.
                    logger.exception(
                        "agent_config_import: merged agent settings failed "
                        "re-validation"
                    )
                    raise RuntimeError(
                        "merged agent settings failed re-validation: "
                        + _sanitized_validation_error(exc)
                    ) from None
                # object.__setattr__ mirrors Settings.update(): plain
                # assignment could trip validate_assignment side-effects.
                object.__setattr__(
                    current_settings, "agent_settings", new_agent_settings
                )
                # REAL persistence method is `store` (SettingsStore ABC); all
                # in-tree fakes use it too (the legacy `save` fallback is
                # gone). The helper wraps store() in the per-user flock +
                # raw snapshot/restore so dict-level agent_settings keys
                # other subsystems wrote are never stripped by the model
                # round-trip.
                await _store_preserving_agent_extras(
                    settings_store, current_settings, user_id
                )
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

    # --- 4. Skills (detected, reported, NOT imported) ---
    # ONE warning for the whole batch; synced.skills stays honestly at 0.
    if skills:
        result.portability_warnings.append(
            f"skills detected ({len(skills)}): {', '.join(skills)} — skills "
            "import is not yet supported here; they still auto-load inside "
            "chats started from this repo."
        )

    return result


async def import_agent_config_from_repo(
    repo_path: str | Path,
    user_id: str,
    settings_store: Any,   # ALREADY-AWAITED FileSettingsStore instance
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
) -> ImportResult:
    """Top-level repo entry point (PRD §7.3). ASYNC since patches-v72.
    Idempotent. Never overwrites.

    Now a THIN caller of the shared `import_into_user_namespace` (§7.5, T20):
    it reads the MCP / microagent / system-prompt / skill sources out of the
    cloned (or sandbox-staged) repo tree, then delegates ALL
    write/dedup/classify logic to the shared core so paste (§7.2) and repo
    (§7.3) produce an identical `ImportResult`. In-batch rule duplicates
    (same stem mirrored across .openhands/.claude/.cursor rule dirs) are
    folded into ``skipped_duplicate``.
    """
    repo_path = Path(repo_path)
    if not repo_path.is_dir():
        from datetime import datetime, timezone
        result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())
        result.errors.append(f"repo_path {repo_path} does not exist")
        return result

    entries = _load_repo_mcp(repo_path)
    microagents, in_batch_dups = _load_repo_microagents(repo_path)
    prompts = _load_repo_system_prompt_fragments(repo_path)
    skills = _load_repo_skills(repo_path)

    result = await import_into_user_namespace(
        user_id=user_id,
        entries=entries,
        microagents=microagents,
        prompts=prompts,
        settings_store=settings_store,
        user_microagents_dir=user_microagents_dir,
        dry_run=dry_run,
        skills=skills,
    )
    result.skipped_duplicate += in_batch_dups
    return result
