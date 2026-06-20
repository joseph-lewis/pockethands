"""Canonical Notify-settings schema: validator + deep-merge (gocode-notify PRD §3.4).

This is the ONE server-side source of truth for the Notify settings blob that
the app (`notify_settings.dart`) and the TS CLI (`settings.ts`) mirror. Task
T-S3 only owns the *pure logic* — the default blob, a strict validator, and the
global←override merge. The HTTP surface (T-S4) and the storage models (T-S1)
are separate tasks; this module deliberately depends on nothing but the stdlib
so its tests run without SQLAlchemy/FastAPI installed.

Two jobs:

* **Validate** an incoming blob (full or partial diff) against the §3.4 schema:
  reject unknown keys (top-level AND nested), bad enum values, malformed
  time windows, and wrong types. The validator returns a *normalised copy* of
  only the keys that were supplied (so a partial PUT diff stays partial) — it
  never silently drops or invents fields.
* **Merge** an override blob over a base blob via a recursive deep-merge
  (`global ← project-override`, PRD §3.2/§3.6). Plain JSON values only: dicts
  merge key-by-key, every other type (incl. lists and ``null``) replaces.

Fail-closed: anything not explicitly allowed by the schema raises
:class:`NotifySettingsError`. Callers (T-S4) map that to a 422.
"""

from __future__ import annotations

import copy
import re
from typing import Any, Optional

__all__ = [
    "SETTINGS_VERSION",
    "NotifySettingsError",
    "default_settings",
    "validate_settings",
    "deep_merge",
    "merge_settings",
    "canonicalize_settings",
]

# Schema version stamped into a full canonical blob (PRD §3.4). Bumping this is
# a breaking change that the app + CLI mirrors must track.
SETTINGS_VERSION = 1

# The push kinds that own per-kind toggles (PRD §3.4 / §0.4). Kept in sync
# with ``NotifyKind`` in ``notify_routes.py`` — same wire contract.
# ``git_conflict`` (Pull-Before-Push + AI-Solve PRD §4) is an error-class event
# (push blocked by a remote conflict). It gets its own per-kind toggle here so a
# user can silence it, and — like every other kind — it honours quiet_hours via
# the shared schema; being error-class it should bypass min_duration (a conflict
# is always worth surfacing), a classification the dispatcher/client enforces.
_KIND_KEYS = (
    "finished",
    "error",
    "awaiting_input",
    "loop_completed",
    "loop_halted",
    "git_conflict",
)

# commit_message.mode enum (PRD §2.3 resolution chain).
_COMMIT_MODES = ("auto", "ai", "deterministic")

# "HH:MM" 24-hour wall-clock, used for quiet_hours.start / .end.
_HHMM_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


class NotifySettingsError(ValueError):
    """Raised when a settings blob violates the §3.4 schema.

    Subclasses :class:`ValueError` so existing ``except ValueError`` handlers
    keep working; the route layer (T-S4) catches it explicitly and returns the
    message as a 422 detail.
    """


def default_settings() -> dict[str, Any]:
    """Return a fresh, deep-copied canonical default blob (PRD §3.4).

    A new copy every call so callers can mutate the result without poisoning the
    shared default. This is the blob a brand-new user gets before any edit.
    """
    return {
        "version": SETTINGS_VERSION,
        "kinds": {k: True for k in _KIND_KEYS},
        "min_duration_seconds": 0,
        "quiet_hours": {
            "enabled": False,
            "start": "23:00",
            "end": "07:00",
            "tz": "America/Chicago",
        },
        "auto_push": {
            "enabled": False,
            "default_branch": None,
            "allow_protected": False,
            "remote": "origin",
            "skip_git_hooks": False,
            "pull_before_push": True,
        },
        "commit_message": {
            "mode": "auto",
            "command": None,
            "max_diff_bytes": 61440,
        },
        # Branded native desktop banners on the dev machine (GOCODE_NOTIFY_DESKTOP
        # PRD §3). ON by default: installing the CLI opts the computer into local
        # banners, controlled by the SAME server-synced blob as the phone push so
        # a toggle on the app or terminal flips it everywhere.
        "desktop": {
            "enabled": True,
            "sound": True,
        },
    }


# --------------------------------------------------------------------------
# Validation
# --------------------------------------------------------------------------

def _reject_unknown(supplied: dict[str, Any], allowed: tuple[str, ...], where: str) -> None:
    unknown = sorted(set(supplied) - set(allowed))
    if unknown:
        raise NotifySettingsError(
            f"unknown key(s) {unknown} in {where}; allowed: {sorted(allowed)}"
        )


def _check_bool(value: Any, where: str) -> bool:
    # Reject the int 0/1 that ``isinstance(True, int)`` would otherwise let slip
    # the other way — be strict so the wire contract stays clean.
    if not isinstance(value, bool):
        raise NotifySettingsError(f"{where} must be a boolean, got {type(value).__name__}")
    return value


def _check_int(value: Any, where: str, *, minimum: Optional[int] = None) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise NotifySettingsError(f"{where} must be an integer, got {type(value).__name__}")
    if minimum is not None and value < minimum:
        raise NotifySettingsError(f"{where} must be >= {minimum}, got {value}")
    return value


def _check_str_or_none(value: Any, where: str) -> Optional[str]:
    if value is not None and not isinstance(value, str):
        raise NotifySettingsError(f"{where} must be a string or null, got {type(value).__name__}")
    return value


def _validate_kinds(value: Any) -> dict[str, bool]:
    if not isinstance(value, dict):
        raise NotifySettingsError(f"kinds must be an object, got {type(value).__name__}")
    _reject_unknown(value, _KIND_KEYS, "kinds")
    return {k: _check_bool(v, f"kinds.{k}") for k, v in value.items()}


def _validate_quiet_hours(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise NotifySettingsError(f"quiet_hours must be an object, got {type(value).__name__}")
    allowed = ("enabled", "start", "end", "tz")
    _reject_unknown(value, allowed, "quiet_hours")
    out: dict[str, Any] = {}
    if "enabled" in value:
        out["enabled"] = _check_bool(value["enabled"], "quiet_hours.enabled")
    for field in ("start", "end"):
        if field in value:
            v = value[field]
            if not isinstance(v, str) or not _HHMM_RE.match(v):
                raise NotifySettingsError(
                    f"quiet_hours.{field} must be 'HH:MM' 24-hour wall-clock, got {v!r}"
                )
            out[field] = v
    if "tz" in value:
        tz = value["tz"]
        if not isinstance(tz, str) or not tz.strip():
            raise NotifySettingsError("quiet_hours.tz must be a non-empty IANA tz string")
        out["tz"] = tz
    return out


def _validate_auto_push(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise NotifySettingsError(f"auto_push must be an object, got {type(value).__name__}")
    allowed = (
        "enabled",
        "default_branch",
        "allow_protected",
        "remote",
        "skip_git_hooks",
        "pull_before_push",
    )
    _reject_unknown(value, allowed, "auto_push")
    out: dict[str, Any] = {}
    if "enabled" in value:
        out["enabled"] = _check_bool(value["enabled"], "auto_push.enabled")
    if "default_branch" in value:
        out["default_branch"] = _check_str_or_none(value["default_branch"], "auto_push.default_branch")
    if "allow_protected" in value:
        out["allow_protected"] = _check_bool(value["allow_protected"], "auto_push.allow_protected")
    if "remote" in value:
        remote = value["remote"]
        if not isinstance(remote, str) or not remote.strip():
            raise NotifySettingsError("auto_push.remote must be a non-empty string")
        out["remote"] = remote
    if "skip_git_hooks" in value:
        out["skip_git_hooks"] = _check_bool(value["skip_git_hooks"], "auto_push.skip_git_hooks")
    if "pull_before_push" in value:
        out["pull_before_push"] = _check_bool(
            value["pull_before_push"], "auto_push.pull_before_push"
        )
    return out


def _validate_commit_message(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise NotifySettingsError(f"commit_message must be an object, got {type(value).__name__}")
    allowed = ("mode", "command", "max_diff_bytes")
    _reject_unknown(value, allowed, "commit_message")
    out: dict[str, Any] = {}
    if "mode" in value:
        mode = value["mode"]
        if mode not in _COMMIT_MODES:
            raise NotifySettingsError(
                f"commit_message.mode must be one of {list(_COMMIT_MODES)}, got {mode!r}"
            )
        out["mode"] = mode
    if "command" in value:
        out["command"] = _check_str_or_none(value["command"], "commit_message.command")
    if "max_diff_bytes" in value:
        out["max_diff_bytes"] = _check_int(
            value["max_diff_bytes"], "commit_message.max_diff_bytes", minimum=1
        )
    return out


def _validate_desktop(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise NotifySettingsError(f"desktop must be an object, got {type(value).__name__}")
    allowed = ("enabled", "sound")
    _reject_unknown(value, allowed, "desktop")
    out: dict[str, Any] = {}
    if "enabled" in value:
        out["enabled"] = _check_bool(value["enabled"], "desktop.enabled")
    if "sound" in value:
        out["sound"] = _check_bool(value["sound"], "desktop.sound")
    return out


# Top-level key → validator. ``version`` is validated inline (must equal the
# supported version when supplied) because it is a scalar, not a sub-object.
_TOP_VALIDATORS = {
    "kinds": _validate_kinds,
    "quiet_hours": _validate_quiet_hours,
    "auto_push": _validate_auto_push,
    "commit_message": _validate_commit_message,
    "desktop": _validate_desktop,
}
_TOP_KEYS = ("version", "min_duration_seconds") + tuple(_TOP_VALIDATORS)


def validate_settings(blob: Any) -> dict[str, Any]:
    """Validate a settings blob (full OR partial diff) against the §3.4 schema.

    Returns a *normalised copy of only the keys that were supplied* — a partial
    PUT diff stays partial so it can be deep-merged over the stored blob without
    clobbering untouched fields. Raises :class:`NotifySettingsError` on any
    unknown key (top-level or nested), bad enum, malformed time window, or wrong
    type. Fail-closed: unrecognised structure is an error, never a silent drop.
    """
    if not isinstance(blob, dict):
        raise NotifySettingsError(f"settings must be an object, got {type(blob).__name__}")
    _reject_unknown(blob, _TOP_KEYS, "settings")

    out: dict[str, Any] = {}
    if "version" in blob:
        version = blob["version"]
        if isinstance(version, bool) or not isinstance(version, int):
            raise NotifySettingsError(
                f"version must be an integer, got {type(version).__name__}"
            )
        if version != SETTINGS_VERSION:
            raise NotifySettingsError(
                f"unsupported settings version {version}; this server speaks v{SETTINGS_VERSION}"
            )
        out["version"] = version
    if "min_duration_seconds" in blob:
        out["min_duration_seconds"] = _check_int(
            blob["min_duration_seconds"], "min_duration_seconds", minimum=0
        )
    for key, validator in _TOP_VALIDATORS.items():
        if key in blob:
            out[key] = validator(blob[key])
    return out


# --------------------------------------------------------------------------
# Merge
# --------------------------------------------------------------------------

def deep_merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    """Recursively merge ``override`` onto a deep copy of ``base``.

    Dict values merge key-by-key; every other value type (scalars, lists, and
    ``None``) replaces the base value outright. ``base`` is never mutated — a
    fresh deep copy is returned. This is the §3.2 "deep-merge of the override
    over the global blob" with the standard `agent_settings_diff` semantics.
    """
    result = copy.deepcopy(base)
    for key, value in override.items():
        existing = result.get(key)
        if isinstance(existing, dict) and isinstance(value, dict):
            result[key] = deep_merge(existing, value)
        else:
            result[key] = copy.deepcopy(value)
    return result


def merge_settings(
    global_blob: dict[str, Any], override_blob: Optional[dict[str, Any]] = None
) -> dict[str, Any]:
    """Return the effective settings: ``override`` deep-merged over ``global``.

    Convenience wrapper over :func:`deep_merge` that no-ops when there is no
    override (the common case — most repos run on the global blob). Inputs are
    assumed already validated; this does not re-validate.
    """
    if not override_blob:
        return copy.deepcopy(global_blob)
    return deep_merge(global_blob, override_blob)


def canonicalize_settings(blob: Any) -> dict[str, Any]:
    """Validate ``blob`` then deep-merge it over the canonical defaults.

    Produces a *full* blob with every §3.4 field present — useful when an editor
    wants canonical state back (e.g. T-S4's "return the validated merged blob").
    Always carries the current ``version`` regardless of what the input set.
    """
    validated = validate_settings(blob)
    merged = deep_merge(default_settings(), validated)
    merged["version"] = SETTINGS_VERSION
    return merged
