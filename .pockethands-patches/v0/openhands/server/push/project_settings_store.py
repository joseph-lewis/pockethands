"""Per-project settings store: global blob + per-repo overrides (PRD §4.1).

The storage layer for the GoCode Project Settings PRD. It mirrors the Notify
store (``NotifySettings`` / ``NotifyProjectSettings`` + the
``notify_routes`` DB helpers) so the two are consistent:

* a per-user GLOBAL blob (one row per user, :class:`ProjectSettings`), and
* per-repo OVERRIDE blobs keyed by ``(user_id, repo_key)``
  (:class:`ProjectSettingsOverride`).

``effective = default ← global ← per-repo override`` (PRD §3 / G3), computed
via the canonical :mod:`project_settings_schema` deep-merge.

**repo_key normalisation (PRD §4.1 / §2.5 — ssh/https equivalence).** A
``repo_key`` is the SAME stable 16-hex identity the Notify store uses:
``sha256(normalize(remote-url))[:16]``. ``normalize`` strips the scheme,
userinfo, port, and trailing ``.git`` and canonicalises the SCP form
``git@github.com:owner/repo`` and the URL form
``https://github.com/owner/repo`` to the IDENTICAL ``github.com/owner/repo``
string — so the two clone styles of one repo derive an identical key and thus
address the SAME override row. This is a faithful Python port of the CLI's
``repo_key.ts`` (``normalizeRemoteUrl`` + ``repoKeyFromNormalized``); the store
itself stores whatever stable key it is handed (exactly like the Notify store),
and these helpers let callers derive that key from a raw remote URL.

This module deliberately depends only on the stdlib, SQLAlchemy, the sibling
``models`` (ORM) and ``project_settings_schema`` (pure logic) — no FastAPI — so
its tests run without the HTTP stack. The HTTP surface (the 6
``/api/v1/project-settings*`` endpoints) is a separate task.
"""

from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime, timezone
from typing import Any, Optional

from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from openhands.server.push.models import ProjectSettings, ProjectSettingsOverride
from openhands.server.push.project_settings_schema import (
    SETTINGS_VERSION,
    deep_merge,
    default_settings,
    effective_project_settings as _merge_effective,
)

__all__ = [
    "normalize_remote_url",
    "repo_key_from_normalized",
    "repo_key_for_remote",
    "read_global_blob",
    "write_global",
    "read_override",
    "upsert_override",
    "delete_override",
    "list_overrides",
    "effective_project_settings",
]


# --------------------------------------------------------------------------
# repo_key normalisation — Python port of tools/gocode-notify/src/repo_key.ts
# (PRD §2.5 / §4.1). Same algorithm => same keys as the CLI and the app.
# --------------------------------------------------------------------------

# Strip a leading `scheme://` (https, http, ssh, git, …) — case-insensitive.
_SCHEME_RE = re.compile(r"^[a-z][a-z0-9+.-]*://", re.IGNORECASE)
# Strip a leading `user@` / `user:pass@` userinfo chunk.
_USERINFO_RE = re.compile(r"^[^@/]+@")
# A `port[/path]` tail after the `host:` separator: `22/owner/repo` or bare `22`.
_PORT_RE = re.compile(r"^(\d+)(/.*)?$")


def normalize_remote_url(raw: str) -> str:
    """Canonicalise a git remote URL to a scheme-/auth-/``.git``-free
    ``host/owner/repo`` string so the SSH and HTTPS clone forms of one repo
    normalise IDENTICALLY (PRD §2.5). Returns ``""`` for empty input.

    Handled forms (mirrors ``repo_key.ts``):
      - ``https://github.com/owner/repo(.git)``
      - ``https://user@github.com/owner/repo``        (userinfo stripped)
      - ``git@github.com:owner/repo(.git)``           (SCP syntax)
      - ``ssh://git@github.com:22/owner/repo(.git)``  (scheme + port stripped)
      - ``git://github.com/owner/repo(.git)``
    """
    s = (raw or "").strip()
    if not s:
        return ""

    s = _SCHEME_RE.sub("", s)
    s = _USERINFO_RE.sub("", s)

    # If a ':' precedes any '/', it separates host from either an SCP path
    # (`host:owner/repo`) or a port (`host:22/owner/repo`). Canonicalise both
    # to `host/owner/repo`.
    colon = s.find(":")
    slash = s.find("/")
    if colon != -1 and (slash == -1 or colon < slash):
        host = s[:colon]
        rest = s[colon + 1 :]
        port = _PORT_RE.match(rest)
        if port:
            rest = port.group(2) or ""
        rest = re.sub(r"^/+", "", rest)
        s = f"{host}/{rest}" if rest else host

    # Collapse duplicate slashes, drop trailing slash + `.git`, lowercase.
    s = re.sub(r"/{2,}", "/", s)
    s = re.sub(r"/+$", "", s)
    s = re.sub(r"\.git$", "", s, flags=re.IGNORECASE)
    return s.lower()


def repo_key_from_normalized(normalized: str) -> str:
    """The 16-hex-char repo key for a normalised remote URL (PRD §2.5)."""
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()[:16]


def repo_key_for_remote(raw: str) -> str:
    """Derive the stable ``repo_key`` for a raw git remote URL, or ``""``.

    Convenience: ``repo_key_from_normalized(normalize_remote_url(raw))``. The
    ssh and https forms of one repo return the IDENTICAL key (PRD §2.5), which
    is why they address the same override row in this store.
    """
    normalized = normalize_remote_url(raw)
    return repo_key_from_normalized(normalized) if normalized else ""


# --------------------------------------------------------------------------
# DB helpers — every query filters by the auth-resolved ``user_id``; a client
# can never address another user's row (PRD §A7, mirrors the Notify store).
# --------------------------------------------------------------------------


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _loads_blob(raw: Optional[str]) -> dict[str, Any]:
    """Parse a stored JSON blob into a dict; tolerate empty/corrupt rows as {}.

    Stored blobs are always written by this module (already-validated dicts), so
    a defensive empty-dict simply keeps a read from 500-ing on a hand-edited DB.
    """
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def read_global_blob(
    session_factory: sessionmaker[Session], user_id: str
) -> dict[str, Any]:
    """Return the RAW stored global blob for ``user_id`` (``{}`` if none).

    This is the persisted diff (only user-set keys), NOT merged over the
    defaults — callers that want the full canonical blob deep-merge it over
    :func:`default_settings` themselves (see :func:`effective_project_settings`).
    """
    with session_factory() as session:
        row = session.get(ProjectSettings, user_id)
        return _loads_blob(row.settings_json) if row else {}


def write_global(
    session_factory: sessionmaker[Session],
    user_id: str,
    validated_diff: dict[str, Any],
    updated_by: str = "",
) -> dict[str, Any]:
    """Deep-merge ``validated_diff`` into the stored global blob; upsert the row.

    Returns the full canonical blob (the merged store deep-merged over the §3
    defaults, with ``version`` stamped). Only the user-set keys are persisted
    (the diff merged over what was stored, NOT over the defaults) so the §3
    defaults can evolve without rewriting every stored row.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(ProjectSettings, user_id)
            stored = _loads_blob(row.settings_json) if row else {}
            new_stored = deep_merge(stored, validated_diff)
            blob_json = json.dumps(new_stored)
            if row is None:
                session.add(
                    ProjectSettings(
                        user_id=user_id,
                        settings_json=blob_json,
                        updated_at=now,
                        updated_by=updated_by,
                    )
                )
            else:
                row.settings_json = blob_json
                row.updated_at = now
                row.updated_by = updated_by
    merged = deep_merge(default_settings(), new_stored)
    merged["version"] = SETTINGS_VERSION
    return merged


def read_override(
    session_factory: sessionmaker[Session], user_id: str, repo_key: str
) -> Optional[dict[str, Any]]:
    """Return the RAW stored per-repo override blob, or ``None`` if no row.

    ``None`` (no row) is distinct from ``{}`` (a row that overrides nothing) so
    callers can tell "this repo inherits globally" from "this repo was touched
    but cleared".
    """
    with session_factory() as session:
        row = session.get(ProjectSettingsOverride, (user_id, repo_key))
        return _loads_blob(row.overrides_json) if row else None


def upsert_override(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: str,
    validated_diff: dict[str, Any],
    repo_label: Optional[str] = None,
    updated_by: str = "",
) -> dict[str, Any]:
    """Deep-merge ``validated_diff`` into the ``(user_id, repo_key)`` override.

    Creates the row if absent (label defaults to ``repo_key``); otherwise merges
    the diff over the existing override and refreshes the label when supplied.
    Returns the merged raw override blob.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(ProjectSettingsOverride, (user_id, repo_key))
            if row is None:
                merged = deep_merge({}, validated_diff)
                session.add(
                    ProjectSettingsOverride(
                        user_id=user_id,
                        repo_key=repo_key,
                        repo_label=repo_label or repo_key,
                        overrides_json=json.dumps(merged),
                        updated_at=now,
                        updated_by=updated_by,
                    )
                )
            else:
                merged = deep_merge(_loads_blob(row.overrides_json), validated_diff)
                row.overrides_json = json.dumps(merged)
                if repo_label:
                    row.repo_label = repo_label
                row.updated_at = now
                row.updated_by = updated_by
    return merged


def delete_override(
    session_factory: sessionmaker[Session], user_id: str, repo_key: str
) -> bool:
    """Delete the ``(user_id, repo_key)`` override; True on hit, False on miss.

    Another user's override is invisible to the ``user_id`` filter, so a
    cross-user delete is a clean miss — it never touches their row.
    """
    with session_factory() as session:
        with session.begin():
            row = session.get(ProjectSettingsOverride, (user_id, repo_key))
            if row is None:
                return False
            session.delete(row)
            return True


def list_overrides(
    session_factory: sessionmaker[Session], user_id: str
) -> list[dict[str, Any]]:
    """Return this user's per-repo override rows (never another user's).

    Each item is ``{repo_key, repo_label, overrides, updated_by}``. Scoped by
    ``user_id`` so the per-user isolation invariant holds (PRD §A7).
    """
    with session_factory() as session:
        rows = session.scalars(
            select(ProjectSettingsOverride).where(
                ProjectSettingsOverride.user_id == user_id
            )
        ).all()
        return [
            {
                "repo_key": r.repo_key,
                "repo_label": r.repo_label,
                "overrides": _loads_blob(r.overrides_json),
                "updated_by": r.updated_by,
            }
            for r in rows
        ]


def effective_project_settings(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: Optional[str] = None,
) -> dict[str, Any]:
    """``effective = default ← global ← per-repo override`` (PRD §4.1 / G3).

    A pure READ — it never creates rows. When ``repo_key`` is ``None`` (or the
    repo has no override) the result is the user's effective global settings.
    The returned blob is always a full canonical §3 blob with ``version``
    stamped.
    """
    stored_global = read_global_blob(session_factory, user_id)
    effective_global = deep_merge(default_settings(), stored_global)
    override = read_override(session_factory, user_id, repo_key) if repo_key else None
    merged = _merge_effective(effective_global, override)
    merged["version"] = SETTINGS_VERSION
    return merged
