"""Canonical Project-settings schema: validator + deep-merge (GoCode Project Settings PRD §3).

This is the ONE server-side source of truth for the per-project settings blob that
the app (`project_settings_model.dart`) mirrors. Task T-A1 owns only the *pure
logic* — the default blob, a strict fail-closed validator, and the
``global ← project-override`` deep-merge. The storage layer (next task) and the
HTTP surface are separate tasks; this module deliberately depends on nothing but
the stdlib plus the sibling Notify schema, so its tests run without
SQLAlchemy / FastAPI installed.

The schema (PRD §3) has four top-level sub-objects plus ``version``:

* ``llm`` — per-project default-model overrides (all ``null`` = inherit global).
* ``git_publish`` — the git-publish defaults PRD B reads (default branch, publish
  mode ``merge_push``/``create_pr`` [create_pr OFF by default], auto-on-finish
  OFF, protected-branch guard ON).
* ``notify`` — the GoCode Notify auto-push / stop-hook settings. Per PRD §3 / §4.2
  this is **delegated** to ``notify_settings_schema`` (single source of truth) —
  we do NOT fork the Notify schema; we call its validator/default/merge here.
* ``push`` — Firebase phone-notification toggles (Autopilot finished/halted/
  question, chat reply) + an optional quiet-hours window. NEW here.

Two jobs (mirrors the Notify module's contract):

* **Validate** an incoming blob (full or partial diff): reject unknown keys
  (top-level AND nested), bad enum values, malformed time windows, wrong types.
  Returns a *normalised copy of only the supplied keys* so a partial PUT diff
  stays partial.
* **Merge** an override over a base via recursive deep-merge
  (``effective = global ← project-override``, PRD §3 / G3). Dicts merge
  key-by-key; every other value type (incl. lists and ``None``) replaces.

Fail-closed: anything not explicitly allowed raises :class:`ProjectSettingsError`.
Callers map that to a 422.
"""

from __future__ import annotations

import copy
import re
from typing import Any, Optional

from openhands.server.push.notify_settings_schema import (
    NotifySettingsError,
    default_settings as notify_default_settings,
    validate_settings as validate_notify_settings,
)

__all__ = [
    "SETTINGS_VERSION",
    "ProjectSettingsError",
    "default_settings",
    "validate_settings",
    "deep_merge",
    "merge_settings",
    "effective_project_settings",
    "canonicalize_settings",
]

# Schema version stamped into a full canonical blob (PRD §3). Bumping this is a
# breaking change that the app mirror must track.
SETTINGS_VERSION = 1

# The five LLM-profile override slots (PRD §3 ``llm`` block). Each is the name of
# an LlmProfile or ``null`` (= inherit the existing global UserSettings value).
_LLM_KEYS = (
    "default_profile",
    "default_autopilot_profile",
    "autopilot_oracle_profile",
    "autopilot_oracle_prime_profile",
    # T20 — the autopilot per-task sub-agent ("worker") profile slot. Same shape
    # as the others (an LlmProfile name or ``null`` = inherit). Added so the
    # project-defaults Models picker can persist a real Worker override instead
    # of rendering a disabled "coming soon" tile. The autopilot loop resolves
    # this per-user (AGENTS.md §3 isolation) when splitting oracle/worker roles
    # (see docs/RALPH_ORACLE_WORKER_SPLIT.md).
    "autopilot_worker_profile",
    "sentinel_review_profile",
)

# git_publish.mode enum (PRD §3.1 — create_pr OFF by default => merge_push).
_PUBLISH_MODES = ("merge_push", "create_pr")

# The four phone-push toggles (PRD §3 ``push`` block).
_PUSH_TOGGLE_KEYS = (
    "autopilot_finished",
    "autopilot_halted",
    "autopilot_question",
    "chat_reply",
)

# "HH:MM" 24-hour wall-clock, used for push.quiet_hours.start / .end.
_HHMM_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


class ProjectSettingsError(ValueError):
    """Raised when a project-settings blob violates the §3 schema.

    Subclasses :class:`ValueError` so existing ``except ValueError`` handlers
    keep working; the route layer catches it explicitly and returns the message
    as a 422 detail. A delegated Notify validation error is re-raised as this
    type (with the original message) so callers see one error class.
    """


def default_settings() -> dict[str, Any]:
    """Return a fresh, deep-copied canonical default blob (PRD §3 / §3.1).

    A new copy every call so callers can mutate the result without poisoning the
    shared default. This is the global-defaults posture a brand-new user gets:
    all LLM overrides inherit (``null``), Create-PR OFF, auto-publish OFF,
    protected-branch guard ON, all phone-push toggles ON, no push quiet hours,
    and the canonical Notify defaults under ``notify``.
    """
    return {
        "version": SETTINGS_VERSION,
        "llm": {k: None for k in _LLM_KEYS},
        "git_publish": {
            "default_branch": None,
            "mode": "merge_push",
            "auto_on_finish": False,
            "allow_protected_branch": False,
        },
        "notify": notify_default_settings(),
        "push": {
            "autopilot_finished": True,
            "autopilot_halted": True,
            "autopilot_question": True,
            "chat_reply": True,
            "quiet_hours": None,
        },
    }


# --------------------------------------------------------------------------
# Validation
# --------------------------------------------------------------------------

def _reject_unknown(supplied: dict[str, Any], allowed: tuple[str, ...], where: str) -> None:
    unknown = sorted(set(supplied) - set(allowed))
    if unknown:
        raise ProjectSettingsError(
            f"unknown key(s) {unknown} in {where}; allowed: {sorted(allowed)}"
        )


def _check_bool(value: Any, where: str) -> bool:
    # Reject the int 0/1 that ``isinstance(True, int)`` would otherwise let slip
    # the other way — be strict so the wire contract stays clean.
    if not isinstance(value, bool):
        raise ProjectSettingsError(f"{where} must be a boolean, got {type(value).__name__}")
    return value


def _check_str_or_none(value: Any, where: str) -> Optional[str]:
    if value is not None and not isinstance(value, str):
        raise ProjectSettingsError(f"{where} must be a string or null, got {type(value).__name__}")
    return value


def _validate_llm(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ProjectSettingsError(f"llm must be an object, got {type(value).__name__}")
    _reject_unknown(value, _LLM_KEYS, "llm")
    return {k: _check_str_or_none(v, f"llm.{k}") for k, v in value.items()}


def _validate_git_publish(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ProjectSettingsError(f"git_publish must be an object, got {type(value).__name__}")
    allowed = ("default_branch", "mode", "auto_on_finish", "allow_protected_branch")
    _reject_unknown(value, allowed, "git_publish")
    out: dict[str, Any] = {}
    if "default_branch" in value:
        out["default_branch"] = _check_str_or_none(value["default_branch"], "git_publish.default_branch")
    if "mode" in value:
        mode = value["mode"]
        if mode not in _PUBLISH_MODES:
            raise ProjectSettingsError(
                f"git_publish.mode must be one of {list(_PUBLISH_MODES)}, got {mode!r}"
            )
        out["mode"] = mode
    if "auto_on_finish" in value:
        out["auto_on_finish"] = _check_bool(value["auto_on_finish"], "git_publish.auto_on_finish")
    if "allow_protected_branch" in value:
        out["allow_protected_branch"] = _check_bool(
            value["allow_protected_branch"], "git_publish.allow_protected_branch"
        )
    return out


def _validate_push_quiet_hours(value: Any) -> Optional[dict[str, Any]]:
    # PRD §3: ``push.quiet_hours`` is ``{start, end, tz}`` or ``null``. Distinct
    # from the Notify ``quiet_hours`` (which also carries ``enabled``) — here a
    # null value IS the "disabled" state, so there is no ``enabled`` field.
    if value is None:
        return None
    if not isinstance(value, dict):
        raise ProjectSettingsError(
            f"push.quiet_hours must be an object or null, got {type(value).__name__}"
        )
    allowed = ("start", "end", "tz")
    _reject_unknown(value, allowed, "push.quiet_hours")
    out: dict[str, Any] = {}
    for field in ("start", "end"):
        if field in value:
            v = value[field]
            if not isinstance(v, str) or not _HHMM_RE.match(v):
                raise ProjectSettingsError(
                    f"push.quiet_hours.{field} must be 'HH:MM' 24-hour wall-clock, got {v!r}"
                )
            out[field] = v
    if "tz" in value:
        tz = value["tz"]
        if not isinstance(tz, str) or not tz.strip():
            raise ProjectSettingsError("push.quiet_hours.tz must be a non-empty IANA tz string")
        out["tz"] = tz
    return out


def _validate_push(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ProjectSettingsError(f"push must be an object, got {type(value).__name__}")
    allowed = _PUSH_TOGGLE_KEYS + ("quiet_hours",)
    _reject_unknown(value, allowed, "push")
    out: dict[str, Any] = {}
    for key in _PUSH_TOGGLE_KEYS:
        if key in value:
            out[key] = _check_bool(value[key], f"push.{key}")
    if "quiet_hours" in value:
        out["quiet_hours"] = _validate_push_quiet_hours(value["quiet_hours"])
    return out


def _validate_notify(value: Any) -> dict[str, Any]:
    # Delegate to the Notify schema — single source of truth (PRD §3 / §4.2,
    # NG3). Re-raise its error as ProjectSettingsError so callers see one class.
    try:
        return validate_notify_settings(value)
    except NotifySettingsError as exc:
        raise ProjectSettingsError(f"notify: {exc}") from exc


# Top-level key → validator. ``version`` is validated inline (must equal the
# supported version when supplied) because it is a scalar, not a sub-object.
_TOP_VALIDATORS = {
    "llm": _validate_llm,
    "git_publish": _validate_git_publish,
    "notify": _validate_notify,
    "push": _validate_push,
}
_TOP_KEYS = ("version",) + tuple(_TOP_VALIDATORS)


def validate_settings(blob: Any) -> dict[str, Any]:
    """Validate a project-settings blob (full OR partial diff) against §3.

    Returns a *normalised copy of only the keys that were supplied* — a partial
    PUT diff stays partial so it can be deep-merged over the stored blob without
    clobbering untouched fields. Raises :class:`ProjectSettingsError` on any
    unknown key (top-level or nested), bad enum, malformed time window, or wrong
    type. The ``notify`` sub-object is delegated to the Notify validator.
    Fail-closed: unrecognised structure is an error, never a silent drop.
    """
    if not isinstance(blob, dict):
        raise ProjectSettingsError(f"settings must be an object, got {type(blob).__name__}")
    _reject_unknown(blob, _TOP_KEYS, "settings")

    out: dict[str, Any] = {}
    if "version" in blob:
        version = blob["version"]
        if isinstance(version, bool) or not isinstance(version, int):
            raise ProjectSettingsError(
                f"version must be an integer, got {type(version).__name__}"
            )
        if version != SETTINGS_VERSION:
            raise ProjectSettingsError(
                f"unsupported settings version {version}; this server speaks v{SETTINGS_VERSION}"
            )
        out["version"] = version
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
    fresh deep copy is returned. This is the §3 ``effective = global ← override``
    deep-merge with the standard ``agent_settings_diff`` semantics.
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


# The PRD (§3 / tracker T-A1) names the effective-merge entry point
# ``effective_project_settings(global, override)``. Provide it as the public
# alias; ``merge_settings`` stays as the Notify-parallel name.
def effective_project_settings(
    global_blob: dict[str, Any], override_blob: Optional[dict[str, Any]] = None
) -> dict[str, Any]:
    """``effective = global ← project-override`` (PRD §3 / G3, tracker T-A1).

    Identical semantics to :func:`merge_settings`; named to match the PRD so the
    store layer and PRD B can refer to it directly.
    """
    return merge_settings(global_blob, override_blob)


def canonicalize_settings(blob: Any) -> dict[str, Any]:
    """Validate ``blob`` then deep-merge it over the canonical defaults.

    Produces a *full* blob with every §3 top-level field present — useful when an
    editor wants canonical state back. Always carries the current ``version``
    regardless of what the input set.
    """
    validated = validate_settings(blob)
    merged = deep_merge(default_settings(), validated)
    merged["version"] = SETTINGS_VERSION
    return merged
