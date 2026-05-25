"""GitHub-OAuth `ralph:*` permission allow-list for the server-side Ralph API.

T-RP-J10 / PRD §5.3. The eleven `/api/v1/ralph/...` endpoints (T-RP-J6) are
gated on five fine-grained permissions:

    ralph:start        POST /start
    ralph:read         GET  /status, /progress, /stream, /queue, /review
    ralph:stop         POST /stop
    ralph:answer       POST /answer
    ralph:queue:write  POST /queue/add, /queue/remove, /queue/clear

This module owns the allow-list and the per-permission check the router's
`_require_permission` seam calls.

Allow-list source (PRD §5.3 — "Reuse the existing GitHub OAuth allow-list
from the main provisioning plan"): the comma-separated
`RALPH_ALLOWED_GITHUB_LOGINS` env var if set, else the server-wide
`OPENHANDS_ALLOWED_GITHUB_LOGINS` (the GitHub-OAuth login allow-list named in
AGENTS.md rule #3), else `joseph-lewis` alone. The brother's handle (PRD
T-D2 / acceptance V-20) joins the list by widening that env var — no code
change — once the multi-user gate is empirically green.

Identity matching mirrors the established admin gate in
`openhands/server/mcp_opt_ins/router.py`: the raw identity returned by
`UserAuth.get_user_id()` is sanitised (`[^A-Za-z0-9-]` → `-`, truncated to
32 chars) before being matched against the allow-list, so the same value
shape works whether the deployment hands back a GitHub login or a path-safe
id.

`ralph:stop` carries one extra rule (PRD §5.3): a caller may always stop a
loop they own, regardless of allow-list membership — a safety valve so a user
is never unable to halt their own runaway loop. Callers express ownership by
passing `is_owner=True`; ownership itself is determined by the route layer.
"""
from __future__ import annotations

import os
import re

from fastapi import HTTPException

#: The five fine-grained Ralph permissions (PRD §5.3 / T-RP-J10).
RALPH_PERMISSIONS: frozenset[str] = frozenset(
    {
        'ralph:start',
        'ralph:read',
        'ralph:stop',
        'ralph:answer',
        'ralph:queue:write',
    }
)

#: Ralph-specific allow-list override. When unset, the server-wide GitHub
#: OAuth login allow-list (`OPENHANDS_ALLOWED_GITHUB_LOGINS`) is used instead.
RALPH_ALLOWED_LOGINS_ENV = 'RALPH_ALLOWED_GITHUB_LOGINS'

#: The server-wide GitHub OAuth login allow-list (AGENTS.md rule #3).
OPENHANDS_ALLOWED_LOGINS_ENV = 'OPENHANDS_ALLOWED_GITHUB_LOGINS'

#: v1 default — `joseph-lewis` alone until the T-D2 multi-user gate is green.
DEFAULT_ALLOWED_LOGINS = 'joseph-lewis'

#: A sanitised identity is a non-empty `[A-Za-z0-9-]` string starting with an
#: alphanumeric — same shape as `mcp_opt_ins`' `_USER_SAFE_ID_RE`.
_SANITISED_ID_RE = re.compile(r'[A-Za-z0-9][A-Za-z0-9-]*')


def _sanitise_identity(user_id: object) -> str | None:
    """Sanitise a raw identity (`github:12345`, a login, …) for matching.

    `[^A-Za-z0-9-]` → `-`, truncated to 32 chars. Returns None when the result
    is not a valid sanitised id (empty / leading non-alphanumeric) — the caller
    treats that as "not on the allow-list".
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _SANITISED_ID_RE.fullmatch(safe):
        return None
    return safe


def ralph_allowed_logins() -> set[str]:
    """Return the set of identities allowed to drive Ralph.

    Read fresh from the environment on every call so the deploy can widen the
    allow-list (add the brother's handle) without a process restart. Blank
    fields are dropped, so a stray trailing comma is harmless.
    """
    raw = os.environ.get(RALPH_ALLOWED_LOGINS_ENV)
    if raw is None:
        raw = os.environ.get(
            OPENHANDS_ALLOWED_LOGINS_ENV, DEFAULT_ALLOWED_LOGINS
        )
    return {part.strip() for part in raw.split(',') if part.strip()}


def has_ralph_permission(
    user_id: object, permission: str, *, is_owner: bool = False
) -> bool:
    """Return whether `user_id` holds `permission`.

    All five permissions gate on the same GitHub-OAuth allow-list (PRD §5.3).
    `ralph:stop` additionally passes for `is_owner=True` regardless of
    allow-list membership — the own-loop safety valve.

    Raises `ValueError` for an unknown permission string (a programming error,
    never user input).
    """
    if permission not in RALPH_PERMISSIONS:
        raise ValueError(
            f'unknown Ralph permission {permission!r}; '
            f'expected one of {sorted(RALPH_PERMISSIONS)}'
        )
    if is_owner and permission == 'ralph:stop':
        return True
    sanitised = _sanitise_identity(user_id)
    if sanitised is None:
        return False
    return sanitised in ralph_allowed_logins()


def require_ralph_permission(
    user_id: object, permission: str, *, is_owner: bool = False
) -> None:
    """Raise `HTTPException(403)` unless `user_id` holds `permission`.

    The 403 detail names the missing permission so the Flutter client can
    surface a clear "not on the Ralph allow-list" message rather than a bare
    status code.
    """
    if not has_ralph_permission(user_id, permission, is_owner=is_owner):
        raise HTTPException(
            status_code=403,
            detail=(
                f"GitHub identity is not on the Ralph allow-list for "
                f"'{permission}'"
            ),
        )
