"""Per-user "Memory" preference + the forced, non-editable managed memory rule.

POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29 PRD T-8 (Issue #9b).

Two tightly-coupled concerns live here because the single ``memory_enabled``
toggle drives BOTH of them (PRD T-8 item 2 — "ideally the single
``memory_enabled`` toggle drives both the rule AND the MCP provisioning"):

1. **The per-user ``memory_enabled`` preference.** A single boolean stored in
   the user's server-side ``settings.json`` (``agent_settings.memory_enabled``),
   exactly where ``default_ralph_runner_profile`` /
   ``default_sentinel_review_profile`` live. Default **``True``** for new users.
   Because it is server-side and keyed by canonical user id, it survives
   uninstall / reinstall / re-login automatically (PRD T-8 item 2). Dict-native
   and import-light, mirroring :mod:`openhands.app_server.ralph_runner_profile`.

2. **The managed memory rule.** A NON-editable system-prompt block prepended to
   a user's ``global_system_prompt`` for every conversation when their memory is
   enabled (PRD T-8 item 1, the "T-E2 deferred" fold). It is *managed*: it is
   re-derived from the toggle at compose time and wrapped in sentinel fences, so
   a user can never delete or edit it (any stored copy is stripped first, then
   the canonical block is re-inserted). When memory is disabled the block is
   simply omitted — toggling off removes the rule, toggling on restores it.

Storage shape (source of truth = the plain per-user settings JSON dict, the same
``agent_settings`` blob ``ralph_runner_profile`` documents)::

    ~/.openhands/users/<user_id>/settings.json
    {
      "agent_settings": {
        ...                          # model, mcp_config, global_system_prompt, ...
        "memory_enabled": true       # this PRD's field; MISSING/null also = true
      }
    }

Wire contract (matches the Flutter client — ``settings_service.dart``)::

  * WRITE (``POST /api/v1/settings``)::
        { "agent_settings_diff": { "memory_enabled": false } }
    deep-merges into the stored ``agent_settings`` (never clobbering siblings).
  * READ (``GET /api/v1/settings``)::
        { ..., "memory_enabled": true }
    the field is SURFACED to the TOP LEVEL of the response model; the client
    reads it there (``raw['memory_enabled']``).

Both ends apply the SAME forgiving normalization (see :func:`normalize_memory_enabled`):
the DEFAULT is ``True`` and only an explicit false-y value disables it, so an old
settings document with no ``memory_enabled`` key reads as enabled (new users +
existing users are memory-on until they opt out).

This module sits ALONGSIDE upstream ``openhands.app_server`` (it does not override
an existing file), exactly like ``ralph_runner_profile`` / ``agent_settings_part2``.
"""
from __future__ import annotations

import json
import logging
import os
import re
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)

#: The top-level / agent_settings key this PRD adds.
FIELD = "memory_enabled"

#: New users (and any settings doc missing the key) are memory-ON. PRD T-8.
DEFAULT_MEMORY_ENABLED = True

#: The MCP names whose per-user provisioning the memory toggle governs. When a
#: user has memory disabled, these are dropped from their desired MCP state so
#: the reconciler deprovisions them (PRD T-8 item 2). Kept here so the desired
#: -state builder and this module agree on the single source of truth.
MEMORY_MCP_NAMES = ("mempalace", "obsidian")

# ── Per-user state tree (mirror ralph_runner_profile / provider_token_store) ──

ENV_USERS_DIR = "OPENHANDS_USERS_DIR"
_OPENHANDS_USERS_SUBPATH = (".openhands", "users")
SETTINGS_FILENAME = "settings.json"

#: Path-traversal guard on the JWT-``sub``-derived ``user_id`` (AGENTS.md rule 3;
#: identical shape to ``ralph_runner_profile._USER_ID_RE``).
_USER_ID_RE = re.compile(r"\A[a-z]+:[0-9]+\Z")


class InvalidUserId(ValueError):
    """The ``user_id`` failed the path-traversal-safe regex (raised BEFORE any
    filesystem access). Mirrors ``ralph_runner_profile.InvalidUserId``."""


class SettingsFileCorrupted(RuntimeError):
    """``settings.json`` exists but is not a valid JSON object — never
    auto-clobber (would lose model / mcp_config / prompt)."""


# ── The managed (non-editable) memory rule ───────────────────────────────────

#: Concise, imperative managed memory rule (verbatim from PRD T-8 item 1).
MANAGED_MEMORY_RULE = (
    "You have a private, persistent memory for this user via the `obsidian` "
    "and `mempalace` MCP tools. At the start of non-trivial work, search both "
    "for prior context. After completing substantive work, record durable "
    "learnings/decisions to Obsidian and distilled insights to MemPalace. "
    "Keep this memory current."
)

#: Sentinel fences marking the managed block. Their presence is how the
#: agent-config-import / rules UI recognises the block as managed (so it is
#: never offered to the user for edit/delete) and how :func:`strip_managed_block`
#: removes a previously-injected copy idempotently. Bump the ``vN`` if the rule
#: text changes so an older injected block is detected and replaced.
MANAGED_BLOCK_START = (
    "<!-- pockethands:managed-memory v1 — non-editable; "
    "toggle in Settings → Memory -->"
)
MANAGED_BLOCK_END = "<!-- /pockethands:managed-memory -->"

#: Matches a whole managed block (fences inclusive), tolerant of surrounding
#: whitespace, so re-composing never doubles the block or leaves a stale one.
_MANAGED_BLOCK_RE = re.compile(
    re.escape(MANAGED_BLOCK_START) + r".*?" + re.escape(MANAGED_BLOCK_END),
    re.DOTALL,
)


def render_managed_block() -> str:
    """The canonical managed block: ``START``\\n``rule``\\n``END``."""
    return f"{MANAGED_BLOCK_START}\n{MANAGED_MEMORY_RULE}\n{MANAGED_BLOCK_END}"


def has_managed_block(text: Any) -> bool:
    """True iff ``text`` already contains a managed memory block."""
    return isinstance(text, str) and bool(_MANAGED_BLOCK_RE.search(text))


def strip_managed_block(text: Any) -> str:
    """Remove ANY managed memory block(s) from ``text`` and tidy whitespace.

    Idempotent: stripping text with no block returns it unchanged (modulo a
    trailing-whitespace trim). A non-string input normalises to ``""``.
    """
    if not isinstance(text, str):
        return ""
    cleaned = _MANAGED_BLOCK_RE.sub("", text)
    # Collapse the blank gap left where the block (+ its trailing blank line)
    # used to be, then strip leading/trailing whitespace.
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned)
    return cleaned.strip()


def compose_global_system_prompt(
    user_prompt: Any, memory_enabled: bool
) -> str:
    """The effective ``global_system_prompt`` for a conversation.

    Always strips any existing managed block from ``user_prompt`` first (so the
    block can never be edited/duplicated/persisted by the user), then:
      * memory ENABLED  → prepend the freshly-rendered managed block, a blank
        line, and the user's own (block-free) prompt.
      * memory DISABLED → return the user's own prompt with no managed block.

    Returns ``""`` when there is nothing to inject and no user prompt.
    """
    own = strip_managed_block(user_prompt)
    if not memory_enabled:
        return own
    block = render_managed_block()
    return f"{block}\n\n{own}" if own else block


# ── memory_enabled normalization ─────────────────────────────────────────────

_FALSE_STRINGS = frozenset({"false", "0", "no", "off"})
_TRUE_STRINGS = frozenset({"true", "1", "yes", "on"})


def normalize_memory_enabled(value: Any) -> bool:
    """Forgiving read: DEFAULT ``True``; only an explicit false-y value disables.

    * ``bool`` → returned as-is.
    * ``str`` → ``"false"/"0"/"no"/"off"`` (case-insensitive) → ``False``;
      ``"true"/"1"/"yes"/"on"`` → ``True``; anything else → default ``True``.
    * ``int`` ``0`` → ``False``; other ints → ``True``.
    * missing / ``None`` / unknown type → ``DEFAULT_MEMORY_ENABLED`` (``True``).

    Mirrors the Flutter client's parse so the two ends never disagree on what a
    stored value "means" (new users + legacy docs with no key are memory-on).
    """
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        s = value.strip().lower()
        if s in _FALSE_STRINGS:
            return False
        if s in _TRUE_STRINGS:
            return True
        return DEFAULT_MEMORY_ENABLED
    if isinstance(value, int):  # note: bool already handled above
        return value != 0
    return DEFAULT_MEMORY_ENABLED


# ── Pure dict helpers (GET/PUT semantics, store-agnostic) ─────────────────────


def get_memory_enabled_from_settings(settings: Any) -> bool:
    """Read ``agent_settings.memory_enabled`` (normalized). Tolerant of a
    missing key / non-dict input → ``DEFAULT_MEMORY_ENABLED``."""
    if not isinstance(settings, dict):
        return DEFAULT_MEMORY_ENABLED
    agent_settings = settings.get("agent_settings")
    if not isinstance(agent_settings, dict):
        return DEFAULT_MEMORY_ENABLED
    if FIELD not in agent_settings:
        return DEFAULT_MEMORY_ENABLED
    return normalize_memory_enabled(agent_settings.get(FIELD))


def set_memory_enabled_in_settings(settings: dict, value: Any) -> dict:
    """Apply this field's ``agent_settings_diff`` into ``settings`` IN PLACE.

    Merges into ``agent_settings``, NEVER clobbering sibling keys (``model``,
    ``mcp_config``, ``global_system_prompt``, ``default_ralph_runner_profile``,
    ...). Stores the normalized boolean. Returns ``settings``.
    """
    if not isinstance(settings, dict):
        raise TypeError(f"settings must be a dict; got {type(settings).__name__}")
    agent_settings = settings.setdefault("agent_settings", {})
    if not isinstance(agent_settings, dict):
        raise TypeError("settings['agent_settings'] must be a dict")
    agent_settings[FIELD] = normalize_memory_enabled(value)
    return settings


def settings_diff_for_memory_enabled(value: Any) -> dict:
    """The ``agent_settings_diff`` payload the PUT body carries for this field."""
    return {FIELD: normalize_memory_enabled(value)}


def project_get_settings_response(settings: Any) -> dict:
    """Surface the stored field to the TOP LEVEL of the ``GET /settings``
    response (where the Flutter client reads it: ``raw['memory_enabled']``)."""
    return {FIELD: get_memory_enabled_from_settings(settings)}


# ── File-backed per-user accessors (the server-side read path + PUT) ─────────


def _validate_user_id(user_id: object) -> str:
    if not isinstance(user_id, str) or not _USER_ID_RE.match(user_id):
        raise InvalidUserId(
            f"user_id must match {_USER_ID_RE.pattern}; got {user_id!r}"
        )
    return user_id


def _users_root(users_root: str | Path | None = None) -> Path:
    if users_root is not None:
        return Path(users_root)
    override = os.environ.get(ENV_USERS_DIR)
    if override:
        return Path(override).expanduser()
    return Path.home().joinpath(*_OPENHANDS_USERS_SUBPATH)


def _settings_path(user_id: str, users_root: str | Path | None = None) -> Path:
    return _users_root(users_root) / user_id / SETTINGS_FILENAME


def _load_settings_file(path: Path) -> dict:
    if not path.exists():
        return {}
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:  # pragma: no cover - filesystem edge
        logger.warning("could not read %s: %s", path, exc)
        return {}
    if not raw.strip():
        return {}
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise SettingsFileCorrupted(f"{path} is not valid JSON: {exc}") from exc
    if not isinstance(parsed, dict):
        raise SettingsFileCorrupted(f"{path} root must be a JSON object")
    return parsed


def _atomic_write_settings_file(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    tmp.write_text(
        json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False),
        encoding="utf-8",
    )
    os.replace(tmp, path)


def read_user_memory_enabled(
    user_id: str, *, users_root: str | Path | None = None
) -> bool:
    """GET — server-side READ path. Returns the normalized boolean, defaulting
    to ``True`` when unset / no settings file. Per-user isolated by path."""
    _validate_user_id(user_id)
    return get_memory_enabled_from_settings(
        _load_settings_file(_settings_path(user_id, users_root))
    )


def write_user_memory_enabled(
    user_id: str, value: Any, *, users_root: str | Path | None = None
) -> bool:
    """PUT — apply this field's ``agent_settings_diff`` to the user's
    ``settings.json`` via read-modify-write, preserving ALL other keys.

    Returns the stored (normalized) value. Per-user isolated by path — writing
    user A's file never touches user B's.
    """
    _validate_user_id(user_id)
    path = _settings_path(user_id, users_root)
    settings = _load_settings_file(path)
    set_memory_enabled_in_settings(settings, value)
    _atomic_write_settings_file(path, settings)
    return get_memory_enabled_from_settings(settings)


__all__ = [
    "FIELD",
    "DEFAULT_MEMORY_ENABLED",
    "MEMORY_MCP_NAMES",
    "MANAGED_MEMORY_RULE",
    "MANAGED_BLOCK_START",
    "MANAGED_BLOCK_END",
    "InvalidUserId",
    "SettingsFileCorrupted",
    "render_managed_block",
    "has_managed_block",
    "strip_managed_block",
    "compose_global_system_prompt",
    "normalize_memory_enabled",
    "get_memory_enabled_from_settings",
    "set_memory_enabled_in_settings",
    "settings_diff_for_memory_enabled",
    "project_get_settings_response",
    "read_user_memory_enabled",
    "write_user_memory_enabled",
]
