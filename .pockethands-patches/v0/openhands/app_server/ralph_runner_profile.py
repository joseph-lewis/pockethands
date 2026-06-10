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

#: The top-level / agent_settings key this PRD adds — the WORKER profile (the
#: model each Ralph iteration uses to do the bulk coding). Kept as ``FIELD`` for
#: byte-for-byte backwards-compatibility with every existing caller/test.
FIELD = "default_ralph_runner_profile"

#: The ORACLE profile (ORACLE_WORKER PRD §4.1) — the (typically stronger) model
#: used ONLY when the loop escalates a question / scope-fence override. Stored
#: in the SAME per-user ``agent_settings`` blob, with the SAME normalization,
#: path-traversal guard, and atomic write. ``None`` (or blank) means "fall back
#: to the worker profile" (§4.2) — today's behaviour exactly.
ORACLE_FIELD = "default_ralph_oracle_profile"

#: The ORACLE PRIME profile (ORACLE_PRIME PRD §4.5) — the (typically strongest)
#: model that TAKES OVER when the worker spirals at either altitude (in-iter or
#: loop-level), surgically fixes the blocker, then hands back. Stored in the SAME
#: per-user ``agent_settings`` blob, with the SAME normalization, path-traversal
#: guard, and atomic write. ``None`` (or blank) means "fall back to the oracle
#: profile" (which itself falls back to the worker, §4.5) — so with nothing set
#: all three tiers resolve to the user's active profile.
PRIME_FIELD = "default_ralph_oracle_prime_profile"

#: PER_ROLE_CASCADE (Phase 2) — the ordered per-role FALLBACK profile-name
#: lists. The PRIMARY for each role stays in the scalar ``*_FIELD`` keys above;
#: these arrays are the cascade *tail* the runner falls through to, in order,
#: when the primary errors / rate-limits / can't tool-call. Stored in the SAME
#: per-user ``agent_settings`` blob. ``[]`` / missing means "no extra
#: fallbacks" — today's behaviour exactly. Read-only on the server side (the
#: Flutter client owns the writes via ``updateField``); we only READ + project
#: them here, so there is intentionally no ``write_user_*_fallback`` helper.
RUNNER_FALLBACK_FIELD = "default_ralph_runner_fallback_profiles"
ORACLE_FALLBACK_FIELD = "default_ralph_oracle_fallback_profiles"
PRIME_FALLBACK_FIELD = "default_ralph_oracle_prime_fallback_profiles"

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


def normalize_profile_list(value: Any) -> list[str]:
    """PER_ROLE_CASCADE — normalize a stored fallback-list value to a clean
    ``list[str]``. Byte-for-byte the same rule the Flutter client applies on
    read (``_parseProfileList``: a JSON array whose elements are non-empty
    trimmed strings, blanks/non-strings dropped, duplicates removed first-wins,
    order preserved). A missing / null / non-list value → ``[]`` ("no extra
    fallbacks"), so the two ends never disagree on what a stored value means."""
    if not isinstance(value, list):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for el in value:
        if isinstance(el, str):
            s = el.strip()
            if s and s not in seen:
                seen.add(s)
                out.append(s)
    return out


# ── Pure dict helpers (GET/PUT semantics, store-agnostic) ────────────────────


def get_profile_from_settings(settings: Any, field: str = FIELD) -> str | None:
    """Read a stored profile field out of a settings dict
    (``agent_settings.<field>``), normalized. Tolerant of a missing/null key or
    a non-dict input → ``None``. ``field`` defaults to the worker field so every
    existing caller is unchanged; pass ``ORACLE_FIELD`` for the oracle profile."""
    if not isinstance(settings, dict):
        return None
    agent_settings = settings.get("agent_settings")
    if not isinstance(agent_settings, dict):
        return None
    return normalize_profile_value(agent_settings.get(field))


def get_profile_list_from_settings(
    settings: Any, field: str = RUNNER_FALLBACK_FIELD
) -> list[str]:
    """PER_ROLE_CASCADE — read a stored fallback-list field out of a settings
    dict (``agent_settings.<field>``), normalized to ``list[str]``. Tolerant of
    a missing/null key or a non-dict input → ``[]``. ``field`` defaults to the
    worker fallback list; pass ``ORACLE_FALLBACK_FIELD`` / ``PRIME_FALLBACK_FIELD``
    for the others."""
    if not isinstance(settings, dict):
        return []
    agent_settings = settings.get("agent_settings")
    if not isinstance(agent_settings, dict):
        return []
    return normalize_profile_list(agent_settings.get(field))


def set_profile_in_settings(settings: dict, value: Any, field: str = FIELD) -> dict:
    """Apply a profile field's ``agent_settings_diff`` into ``settings`` IN PLACE.

    Merges into ``agent_settings``, NEVER clobbering sibling keys (``model``,
    ``mcp_config``, ``global_system_prompt``, and — crucially — the OTHER Ralph
    profile field, so worker and oracle stay independent). Stores the normalized
    value (blank → ``None``). Returns ``settings`` (in-place + return, matching
    the ``normalize_agent_settings`` idiom in ``agent_settings_part2``). ``field``
    defaults to the worker field; pass ``ORACLE_FIELD`` for the oracle profile.
    """
    if not isinstance(settings, dict):
        raise TypeError(f"settings must be a dict; got {type(settings).__name__}")
    agent_settings = settings.setdefault("agent_settings", {})
    if not isinstance(agent_settings, dict):
        raise TypeError("settings['agent_settings'] must be a dict")
    agent_settings[field] = normalize_profile_value(value)
    return settings


def settings_diff_for_profile(value: Any, field: str = FIELD) -> dict:
    """The ``agent_settings_diff`` payload the PUT body carries for a profile
    field (what the Flutter ``updateField`` client sends). The server deep-merges
    it into the stored ``agent_settings``. ``field`` defaults to the worker
    field; pass ``ORACLE_FIELD`` for the oracle profile."""
    return {field: normalize_profile_value(value)}


def project_get_settings_response(settings: Any, field: str = FIELD) -> dict:
    """Surface a stored profile field to the TOP LEVEL of the ``GET /settings``
    response (where the Flutter client reads it: ``raw['<field>']``). Returns a
    slice dict so callers can splice it into the full response model. ``field``
    defaults to the worker field; pass ``ORACLE_FIELD`` for the oracle profile."""
    return {field: get_profile_from_settings(settings, field)}


def project_ralph_profiles_get_response(settings: Any) -> dict:
    """Surface ALL THREE Ralph profile fields (worker + oracle + oracle prime) to
    the TOP LEVEL of the ``GET /settings`` response in one slice — the projection
    the settings-response overlay splices in so the Flutter client reads each at
    ``raw['default_ralph_runner_profile']`` / ``raw['default_ralph_oracle_profile']``
    / ``raw['default_ralph_oracle_prime_profile']`` (ORACLE_WORKER PRD §4.1 +
    ORACLE_PRIME PRD §4.5 / tracker T1–T2). Oracle ``None`` means "same as worker"
    and prime ``None`` means "same as oracle" (§4.5); the client/runner applies
    those fallbacks — the wire stays honest (``null`` = unset), never pre-resolving
    a tier to a parent value here."""
    return {
        **project_get_settings_response(settings, FIELD),
        **project_get_settings_response(settings, ORACLE_FIELD),
        **project_get_settings_response(settings, PRIME_FIELD),
    }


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


def _read_user_profile_field(
    user_id: str, field: str, *, users_root: str | Path | None = None
) -> str | None:
    """Generic per-user GET for any profile ``field`` — the SINGLE place the
    path-traversal guard + file decode live, so worker and oracle reads share
    one code path (no duplicated path logic, per PRD §7.1 / tracker T1)."""
    _validate_user_id(user_id)
    return get_profile_from_settings(
        _load_settings_file(_settings_path(user_id, users_root)), field
    )


def _write_user_profile_field(
    user_id: str, field: str, value: Any, *, users_root: str | Path | None = None
) -> str | None:
    """Generic per-user PUT for any profile ``field`` via read-modify-write,
    preserving ALL other keys (including the sibling Ralph profile field — worker
    and oracle never clobber each other). The SINGLE place the path guard +
    atomic write live, so both fields share one code path."""
    _validate_user_id(user_id)
    path = _settings_path(user_id, users_root)
    settings = _load_settings_file(path)
    set_profile_in_settings(settings, value, field)
    _atomic_write_settings_file(path, settings)
    return get_profile_from_settings(settings, field)


def read_user_default_profile(
    user_id: str, *, users_root: str | Path | None = None
) -> str | None:
    """GET the WORKER profile — the server-side READ path (e.g.
    ``ralph_supervisor.start_loop`` reads this for the JWT's user). Returns the
    normalized profile name, or ``None`` when unset / blank / no settings file.
    Per-user isolated by path."""
    return _read_user_profile_field(user_id, FIELD, users_root=users_root)


def write_user_default_profile(
    user_id: str, value: Any, *, users_root: str | Path | None = None
) -> str | None:
    """PUT the WORKER profile — apply this field's ``agent_settings_diff`` to the
    user's ``settings.json`` via read-modify-write, preserving ALL other keys.

    Behaviourally identical to a ``PUT /api/v1/settings`` carrying
    ``{agent_settings_diff: {FIELD: value}}``. Returns the stored (normalized)
    value so callers can echo it. Per-user isolated by path — writing user A's
    file never touches user B's.
    """
    return _write_user_profile_field(user_id, FIELD, value, users_root=users_root)


def read_user_oracle_profile(
    user_id: str, *, users_root: str | Path | None = None
) -> str | None:
    """GET the ORACLE profile (ORACLE_WORKER PRD §4.1) — the model the loop's
    escalation/oracle arm uses. Returns the normalized profile name, or ``None``
    when unset / blank (caller then falls back to the worker profile, §4.2).
    Same path-traversal guard + per-user isolation as the worker read."""
    return _read_user_profile_field(user_id, ORACLE_FIELD, users_root=users_root)


def write_user_oracle_profile(
    user_id: str, value: Any, *, users_root: str | Path | None = None
) -> str | None:
    """PUT the ORACLE profile — apply ``{agent_settings_diff:
    {ORACLE_FIELD: value}}`` to the user's ``settings.json`` via
    read-modify-write, preserving ALL other keys (the worker field included, so
    the two stay independent). Returns the stored (normalized) value. Same
    path-traversal guard + atomic write + per-user isolation as the worker."""
    return _write_user_profile_field(
        user_id, ORACLE_FIELD, value, users_root=users_root
    )


def read_user_oracle_prime_profile(
    user_id: str, *, users_root: str | Path | None = None
) -> str | None:
    """GET the ORACLE PRIME profile (ORACLE_PRIME PRD §4.5) — the model the loop's
    spiral-rescue arm takes over with. Returns the normalized profile name, or
    ``None`` when unset / blank (caller then falls back to the oracle profile, and
    in turn the worker, §4.5). Same path-traversal guard + per-user isolation as
    the worker/oracle reads."""
    return _read_user_profile_field(user_id, PRIME_FIELD, users_root=users_root)


def write_user_oracle_prime_profile(
    user_id: str, value: Any, *, users_root: str | Path | None = None
) -> str | None:
    """PUT the ORACLE PRIME profile — apply ``{agent_settings_diff:
    {PRIME_FIELD: value}}`` to the user's ``settings.json`` via read-modify-write,
    preserving ALL other keys (the worker AND oracle fields included, so all three
    stay independent). Returns the stored (normalized) value. Same path-traversal
    guard + atomic write + per-user isolation as the worker/oracle."""
    return _write_user_profile_field(
        user_id, PRIME_FIELD, value, users_root=users_root
    )


# ── PER_ROLE_CASCADE (Phase 2) — fallback-list READ accessors ────────────────
# Read-only: the Flutter client owns writes (via ``updateField``). These mirror
# the scalar reads (same path guard + per-user isolation + file decode), but
# return a normalized ``list[str]`` (``[]`` when unset/blank/absent).


def _read_user_profile_list_field(
    user_id: str, field: str, *, users_root: str | Path | None = None
) -> list[str]:
    """Generic per-user GET for a fallback-LIST ``field`` — shares the SAME
    path-traversal guard + file decode as the scalar reads."""
    _validate_user_id(user_id)
    return get_profile_list_from_settings(
        _load_settings_file(_settings_path(user_id, users_root)), field
    )


def read_user_runner_fallback_profiles(
    user_id: str, *, users_root: str | Path | None = None
) -> list[str]:
    """GET the WORKER fallback cascade (PER_ROLE_CASCADE) — the ordered profile
    names the worker falls through to after its primary fails. ``[]`` when
    unset. Per-user isolated by path."""
    return _read_user_profile_list_field(
        user_id, RUNNER_FALLBACK_FIELD, users_root=users_root
    )


def read_user_oracle_fallback_profiles(
    user_id: str, *, users_root: str | Path | None = None
) -> list[str]:
    """GET the ORACLE fallback cascade (PER_ROLE_CASCADE). ``[]`` when unset."""
    return _read_user_profile_list_field(
        user_id, ORACLE_FALLBACK_FIELD, users_root=users_root
    )


def read_user_oracle_prime_fallback_profiles(
    user_id: str, *, users_root: str | Path | None = None
) -> list[str]:
    """GET the ORACLE PRIME fallback cascade (PER_ROLE_CASCADE). ``[]`` when
    unset."""
    return _read_user_profile_list_field(
        user_id, PRIME_FALLBACK_FIELD, users_root=users_root
    )


def project_ralph_fallback_profiles_get_response(settings: Any) -> dict:
    """Surface ALL THREE fallback-list fields to the TOP LEVEL of the
    ``GET /settings`` response (where the Flutter client reads them at
    ``raw['default_ralph_<role>_fallback_profiles']``). Splice alongside
    :func:`project_ralph_profiles_get_response`. Returns the normalized lists
    (``[]`` for unset), so the wire is always a well-typed array."""
    return {
        RUNNER_FALLBACK_FIELD: get_profile_list_from_settings(
            settings, RUNNER_FALLBACK_FIELD
        ),
        ORACLE_FALLBACK_FIELD: get_profile_list_from_settings(
            settings, ORACLE_FALLBACK_FIELD
        ),
        PRIME_FALLBACK_FIELD: get_profile_list_from_settings(
            settings, PRIME_FALLBACK_FIELD
        ),
    }
