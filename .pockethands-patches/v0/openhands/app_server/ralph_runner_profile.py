"""Server-side accessor for the per-user "Default Ralph Wiggums Loop Model".

MULTI_MODEL_RUNNER PRD §7.1 / §7.3 / §10.5.

The setting is a single optional string — the NAME of the user's `LlmProfile`
that Ralph uses as the default model for new loops. `None` (or blank) means
"use the user's active profile" (the runner falls through to it).

Storage shape (source of truth = the plain per-user settings JSON dict, the
same Part-1 ``agent_settings`` blob that ``agent_settings_part2`` documents):

    ~/.openhands/users/<user_id>/settings.json
    {
      "agent_settings": {
        ...                                       # model, mcp_config, ...
        "default_ralph_runner_profile": "opus"    # this PRD's field; null = active
      }
    }

Wire contract (matches the Flutter client shipped in iter-002 — see
``pockethands/lib/features/settings/system_prompt/settings_service.dart``):

  * WRITE (``PUT /api/v1/settings``)::

        { "agent_settings_diff": { "default_ralph_runner_profile": "opus" } }

    deep-merges into the stored ``agent_settings`` (never clobbering siblings).
  * READ (``GET /api/v1/settings``)::

        { ..., "default_ralph_runner_profile": "opus" }

    the field is SURFACED to the TOP LEVEL of the response model; the client
    reads it there (``raw['default_ralph_runner_profile']``).

Both ends apply the SAME forgiving normalization: a non-empty trimmed string
wins; anything else (missing key, null, blank, non-string) reads as ``None``.

Why stdlib, not pydantic: Part-1 settings are stored as a plain JSON dict
(see ``agent_settings_part2`` docstring) — the dict is the source of truth, so
this accessor is dict-native and import-light. The pydantic ``Field(...)`` in
PRD §7.1 is merely the upstream response-model representation of the same
value; the persisted shape this module reads/writes is the dict above.

This module sits ALONGSIDE upstream ``openhands.app_server`` (it does not
override an existing file), exactly like ``agent_settings_part2``.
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
FIELD = "default_ralph_runner_profile"

#: Per-user state tree — mirror ``provider_token_store`` so both stores resolve
#: the SAME ``~/.openhands/users/<user_id>`` dir. ``OPENHANDS_USERS_DIR`` lets
#: the container deploy point at the persisted ``/.openhands/users`` volume;
#: the ``$HOME``-derived default keeps tests isolated.
ENV_USERS_DIR = "OPENHANDS_USERS_DIR"
_OPENHANDS_USERS_SUBPATH = (".openhands", "users")
SETTINGS_FILENAME = "settings.json"

#: Path-traversal guard on the JWT-``sub``-derived ``user_id`` (AGENTS.md rule
#: 3; identical shape to ``provider_token_store._USER_ID_RE``). ``\A``/``\Z``
#: rather than ``^``/``$`` so a trailing newline cannot satisfy the anchor.
_USER_ID_RE = re.compile(r"\A[a-z]+:[0-9]+\Z")


class InvalidUserId(ValueError):
    """The ``user_id`` argument failed the path-traversal-safe regex.

    Raised BEFORE any filesystem interaction so a malformed user_id can never
    construct a path outside ``~/.openhands/users/``. PRD §7.4 / AGENTS.md
    rule 3 (per-user isolation) — mirrors ``provider_token_store.InvalidUserId``.
    """


class SettingsFileCorrupted(RuntimeError):
    """``settings.json`` exists but is not a valid JSON object.

    Operator-triage error: never auto-clobber (that would lose the user's
    model / mcp_config / prompt). Callers surface HTTP 500; manual repair.
    """


# ── Path resolution ──────────────────────────────────────────────────────────


def _validate_user_id(user_id: object) -> str:
    if not isinstance(user_id, str) or not _USER_ID_RE.match(user_id):
        raise InvalidUserId(
            f"user_id must match {_USER_ID_RE.pattern}; got {user_id!r}"
        )
    return user_id


def _users_root(users_root: str | Path | None = None) -> Path:
    """Resolve the per-user state-tree root (parent of every ``<user_id>``).

    Explicit ``users_root`` (tests) wins; then ``OPENHANDS_USERS_DIR``; then the
    ``Path.home()``-derived default. Mirrors ``provider_token_store._users_root``
    so the two stores always agree on where ``<user_id>/`` lives.
    """
    if users_root is not None:
        return Path(users_root)
    override = os.environ.get(ENV_USERS_DIR)
    if override:
        return Path(override).expanduser()
    return Path.home().joinpath(*_OPENHANDS_USERS_SUBPATH)


def _settings_path(user_id: str, users_root: str | Path | None = None) -> Path:
    return _users_root(users_root) / user_id / SETTINGS_FILENAME


# ── Normalization ──────────────────────────────────────────────────────────


def normalize_profile_value(value: Any) -> str | None:
    """A non-empty trimmed string wins; everything else → ``None``.

    Byte-for-byte the same rule the Flutter client applies on read
    (``UserSettings.fromJson``: ``ralph is String && ralph.trim().isNotEmpty
    ? ralph.trim() : null``) so the two ends never disagree on what a stored
    value "means".
    """
    if isinstance(value, str):
        stripped = value.strip()
        if stripped:
            return stripped
    return None


# ── Pure dict helpers (GET/PUT semantics, store-agnostic) ────────────────────


def get_profile_from_settings(settings: Any) -> str | None:
    """Read the stored field out of a settings dict (``agent_settings.<FIELD>``),
    normalized. Tolerant of a missing/null key or a non-dict input → ``None``."""
    if not isinstance(settings, dict):
        return None
    agent_settings = settings.get("agent_settings")
    if not isinstance(agent_settings, dict):
        return None
    return normalize_profile_value(agent_settings.get(FIELD))


def set_profile_in_settings(settings: dict, value: Any) -> dict:
    """Apply this field's ``agent_settings_diff`` into ``settings`` IN PLACE.

    Merges into ``agent_settings``, NEVER clobbering sibling keys (``model``,
    ``mcp_config``, ``global_system_prompt``, ...). Stores the normalized value
    (blank → ``None``). Returns ``settings`` (in-place + return, matching the
    ``normalize_agent_settings`` idiom in ``agent_settings_part2``).
    """
    if not isinstance(settings, dict):
        raise TypeError(f"settings must be a dict; got {type(settings).__name__}")
    agent_settings = settings.setdefault("agent_settings", {})
    if not isinstance(agent_settings, dict):
        raise TypeError("settings['agent_settings'] must be a dict")
    agent_settings[FIELD] = normalize_profile_value(value)
    return settings


def settings_diff_for_profile(value: Any) -> dict:
    """The ``agent_settings_diff`` payload the PUT body carries for this field
    (what the Flutter ``updateField`` client sends). The server deep-merges it
    into the stored ``agent_settings``."""
    return {FIELD: normalize_profile_value(value)}


def project_get_settings_response(settings: Any) -> dict:
    """Surface the stored field to the TOP LEVEL of the ``GET /settings``
    response (where the Flutter client reads it: ``raw['<FIELD>']``). Returns a
    slice dict so callers can splice it into the full response model."""
    return {FIELD: get_profile_from_settings(settings)}


# ── File-backed per-user accessors (the server-side read path + PUT) ─────────


def _load_settings_file(path: Path) -> dict:
    """Decode ``settings.json``; ``{}`` if absent/empty. Raises
    :class:`SettingsFileCorrupted` for a non-object or invalid JSON root."""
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
    """Serialise ``data`` to ``path`` atomically (write-temp + ``os.replace``)
    so a crash mid-write never leaves a half-written ``settings.json``."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    tmp.write_text(
        json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False),
        encoding="utf-8",
    )
    os.replace(tmp, path)


def read_user_default_profile(
    user_id: str, *, users_root: str | Path | None = None
) -> str | None:
    """GET — the server-side READ path (e.g. ``ralph_supervisor.start_loop``
    reads this for the JWT's user). Returns the normalized profile name, or
    ``None`` when unset / blank / no settings file. Per-user isolated by path."""
    _validate_user_id(user_id)
    return get_profile_from_settings(
        _load_settings_file(_settings_path(user_id, users_root))
    )


def write_user_default_profile(
    user_id: str, value: Any, *, users_root: str | Path | None = None
) -> str | None:
    """PUT — apply this field's ``agent_settings_diff`` to the user's
    ``settings.json`` via read-modify-write, preserving ALL other keys.

    Behaviourally identical to a ``PUT /api/v1/settings`` carrying
    ``{agent_settings_diff: {FIELD: value}}``. Returns the stored (normalized)
    value so callers can echo it. Per-user isolated by path — writing user A's
    file never touches user B's.
    """
    _validate_user_id(user_id)
    path = _settings_path(user_id, users_root)
    settings = _load_settings_file(path)
    set_profile_in_settings(settings, value)
    _atomic_write_settings_file(path, settings)
    return get_profile_from_settings(settings)
