"""Part 2 agent_settings additions (T-AP2-S1, PRD §7).

Part 1 stores per-user settings as a plain JSON dict via FileSettingsStore;
agent_config_import/core.py reads/writes them at the dict level and that
remains the source-of-truth shape.

Part 2 adds three new top-level keys under `agent_settings`:

    {
      "agent_settings": {
        ...                                  # Part 1 keys (model, mcp_config, ...)
        "mcp_opt_ins":         [...],        # list[str | dict] — see PRD §7 + §8.3
        "mcp_resources":       {...},        # dict — see PRD §7
        "mcp_opt_in_history":  [...]         # list[dict]
      }
    }

Backward-compat contract (this module's reason to exist):
- A pre-Part-2 settings JSON (no `mcp_opt_ins` key) must load without crash.
  `normalize_agent_settings()` fills the three keys with empty defaults.
- A T-AP2-RC2-era settings JSON (string opt-in entries) must still load after
  the schema flips to object entries; `opt_ins_as_strings()` /
  `opt_ins_as_entries()` accept both forms.

This module sits ALONGSIDE upstream openhands.app_server (it does not
override an existing file). Server code that needs Part 2 fields imports
`normalize_agent_settings` and treats the result as a dict, matching the
existing Part 1 read/write pattern.
"""
from __future__ import annotations

import logging
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict

logger = logging.getLogger(__name__)


# ─── Constants ────────────────────────────────────────────────────────────────

PART2_FIELDS: tuple[str, str, str] = (
    "mcp_opt_ins",
    "mcp_resources",
    "mcp_opt_in_history",
)

OptInStatus = Literal[
    "active",
    "provisioning",
    "provisioning_queued",
    "provisioning_failed",
    "archiving",
]


# ─── Models for individual entries / sub-objects ─────────────────────────────


class McpOptInEntry(BaseModel):
    """Object form of mcp_opt_ins[i] (T-AP2-RC2 flips array elements to dicts).

    String-only entries (pre-RC2) are still accepted by `opt_ins_as_entries()`
    / `opt_ins_as_strings()`; this model only constrains the dict form.
    """

    model_config = ConfigDict(extra="forbid")

    name: str
    status: OptInStatus = "active"


class McpOptInHistoryEntry(BaseModel):
    """Per PRD §7.2 — appended on toggle ON; `opted_out_at` set on toggle OFF."""

    model_config = ConfigDict(extra="forbid")

    name: str
    opted_in_at: str  # ISO-8601 UTC
    opted_out_at: str | None = None


class DbmcpProjectEntry(BaseModel):
    """One per-user-per-project DBMCP container (PRD §4.4)."""

    model_config = ConfigDict(extra="allow")  # forward-compat: future fields ok

    name: str
    container: str | None = None
    port: int | None = None


# ─── Backward-compat normalizer (the heart of T-AP2-S1) ──────────────────────


def normalize_agent_settings(settings: dict[str, Any]) -> dict[str, Any]:
    """Ensure all Part 2 fields exist under `agent_settings` with defaults.

    In-place mutation AND returns the dict (mirrors `dict.setdefault` ergonomics).
    Idempotent: calling twice yields the same result.

    If `settings["agent_settings"]` is missing or non-dict, the input is
    returned unchanged (the caller's overall shape is preserved — Part 1's
    FileSettingsStore tolerates the missing key the same way).

    Garbage types (string where list expected, etc.) are coerced to empty
    defaults rather than raising — this matches Part 1's lenient load behavior
    and prevents a single corrupt user settings file from breaking the boot
    of an unrelated user's session.
    """
    if not isinstance(settings, dict):
        return settings
    agent = settings.get("agent_settings")
    if not isinstance(agent, dict):
        return settings

    for field, expected_type, default in (
        ("mcp_opt_ins", list, []),
        ("mcp_resources", dict, {}),
        ("mcp_opt_in_history", list, []),
    ):
        current = agent.get(field)
        if not isinstance(current, expected_type):
            if field in agent:
                # Don't silently swallow wrong-typed persisted data —
                # operators need a trail if MCP state vanishes mid-debug.
                logger.warning(
                    "normalize_agent_settings: discarding %s of wrong type %s; "
                    "replacing with empty default",
                    field,
                    type(current).__name__,
                )
            agent[field] = default

    return settings


# ─── Opt-in entry helpers (handle both string and dict forms) ────────────────


def opt_ins_as_strings(opt_ins: list[Any] | None) -> list[str]:
    """Return the list of MCP names from an `mcp_opt_ins` array.

    Accepts mixed string + dict entries. Invalid entries (no `name`, or wrong
    type) are dropped silently — same lenient policy as `normalize_agent_settings`.
    """
    names: list[str] = []
    for entry in opt_ins or []:
        if isinstance(entry, str):
            names.append(entry)
        elif isinstance(entry, dict):
            n = entry.get("name")
            if isinstance(n, str):
                names.append(n)
    return names


def opt_ins_as_entries(opt_ins: list[Any] | None) -> list[McpOptInEntry]:
    """Return `mcp_opt_ins` array as validated McpOptInEntry objects.

    String entries upgrade to {name=entry, status="active"} (the implicit
    default before T-AP2-RC2 added the status field). Dict entries are
    validated against the McpOptInEntry model — unknown status values
    or unknown fields raise pydantic.ValidationError.
    """
    entries: list[McpOptInEntry] = []
    for entry in opt_ins or []:
        if isinstance(entry, str):
            entries.append(McpOptInEntry(name=entry))
        elif isinstance(entry, dict):
            entries.append(McpOptInEntry(**entry))
    return entries
