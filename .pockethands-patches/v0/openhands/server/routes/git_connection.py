"""Pure per-user `GitConnection` store for the Git-Push Auto-Deploy pipeline
(PRD §3.1, T-G2).

This is the FastAPI-free data layer that backs the optional "Connect Git for
auto-deploy" feature: it owns the ``GitConnection`` record (a GoCode user + a
provider installation/hook + a repo + a branch → an owned site) and a **per-user
JSON registry** under ``<root>/<user_id>/<connection_id>.json`` — a deliberate
mirror of :mod:`openhands.server.routes.web_registry` (`WebRegistry` /
`WebSiteRecord`), because the site registry a connection joins against is the same
FS-JSON store and the isolation model is identical (see T-G1 infra audit §5).

Two invariants (PRD §3.1 / §5):

* **Per-user isolation** — ``get`` / ``delete`` / ``list_for_user`` are
  owner-scoped: a connection minted by user A is invisible (returns ``None`` /
  ``False`` / absent) to user B, so a router maps a foreign/unknown connection to a
  404 (never leaks another user's existence). The on-disk ``user_id`` is
  authoritative, never the directory name — a moved/tampered file can't reassign
  ownership.
* **Webhook resolution by row, not body** — the inbound webhook has NO JWT, so it
  resolves ``(provider, repo_id, branch) → connection`` via the admin-scoped
  :meth:`GitConnectionRegistry.connection_for_event` scan (analogous to
  ``WebRegistry.slug_owner`` / ``live_record``). The deploy ``user_id`` then comes
  from the resolved ROW — never from the event body. The §3.1/§5.2 site-ownership
  cross-check (the resolved ``site_slug`` must belong to ``connection.user_id``) is
  enforced at deploy time by the inbound endpoint (T-G4); this layer keeps it
  testable by storing the owner authoritatively on the row.

**Secret hygiene (PRD §5.3):** the per-connection ``webhook_secret`` is stored
**hashed only** (lowercase hex SHA-256 — the exact digest
``openhands.server.push.models.hash_api_key`` uses, replicated locally so this
module stays framework-free and importable on a bare Mac dev box with no
SQLAlchemy). The plaintext is generated server-side, returned to the owner exactly
ONCE at creation, and never persisted nor echoed on read. :meth:`secret_matches`
does a constant-time compare for the inbound verify path (T-G4).

The module holds ZERO web-framework imports (it reuses only
`apk_build_flow.BuildError` for the invalid-identity guard, exactly like
`web_registry`), so it unit-tests on any host.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import secrets
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Optional

from openhands.server.routes.apk_build_flow import BuildError

logger = logging.getLogger(__name__)

_USER_SEG_RE = re.compile(r'[^A-Za-z0-9._-]')

#: Providers a connection may name (PRD §3.1 — GitHub App / GitLab project hook).
SUPPORTED_PROVIDERS = frozenset({'github', 'gitlab'})


# --------------------------------------------------------------------------
# Secret hashing + id generation
# --------------------------------------------------------------------------


def hash_secret(plaintext: str) -> str:
    """Return the lowercase hex SHA-256 of a per-connection webhook secret.

    This is the ONLY representation persisted server-side
    (``GitConnection.webhook_secret_hash``). It is byte-for-byte the digest
    :func:`openhands.server.push.models.hash_api_key` uses; replicated here so the
    pure data layer needs no SQLAlchemy import (T-G1 infra audit §5 reuse decision).
    """
    return hashlib.sha256(plaintext.encode('utf-8')).hexdigest()


def new_connection_id() -> str:
    """A fresh, URL/FS-safe connection id (opaque, unguessable)."""
    return 'gc_' + secrets.token_hex(16)


def new_webhook_secret() -> str:
    """A fresh per-connection webhook secret (plaintext — shown to the owner once).

    Used as the GitHub App webhook HMAC key / GitLab ``X-Gitlab-Token`` shared
    secret. Generate, hand the plaintext back to the caller ONCE, store only its
    :func:`hash_secret` digest.
    """
    return secrets.token_urlsafe(32)


# --------------------------------------------------------------------------
# Registry root + record model
# --------------------------------------------------------------------------


def git_connection_root() -> Path:
    """Base dir for per-user connection records (``POCKETHANDS_GIT_CONNECTION_ROOT``).

    Default ``/.openhands/git-connections`` — the same persistent, host-bind-mounted
    state dir the web-site registry lives under (`web_registry.web_registry_root`),
    so connections survive image redeploys and are host-visible. Tests override the
    env / pass an explicit ``root``.
    """
    return Path(
        os.getenv('POCKETHANDS_GIT_CONNECTION_ROOT', '/.openhands/git-connections')
    )


def _safe_user_seg(user_id: str) -> str:
    """A filesystem-safe directory name for a user id (separators → ``_``).

    Mirrors ``web_registry._safe_user_seg`` so a connection and its site live under
    parallel layouts and reject the same empty/``.``/``..`` identities.
    """
    seg = _USER_SEG_RE.sub('_', (user_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', 'empty/invalid user identity', status=422,
            stage='request',
        )
    return seg


def _safe_id_seg(connection_id: str) -> str:
    """A filesystem-safe file stem for a connection id (defence against traversal)."""
    seg = _USER_SEG_RE.sub('_', (connection_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', 'empty/invalid connection id', status=422,
            stage='request',
        )
    return seg


@dataclass
class GitConnection:
    """One auto-deploy connection, owned by exactly one user (PRD §3.1).

    Links a GoCode ``user_id`` + a provider installation/hook + a repo + a branch to
    an owned ``site_slug`` (FK to ``WebSiteRecord``). The ``webhook_secret`` is NEVER
    held here in plaintext — only its :func:`hash_secret` digest
    (``webhook_secret_hash``). ``installation_id`` is set for GitHub App connections;
    ``gitlab_project_hook_id`` for GitLab project-hook connections.
    """

    connection_id: str
    user_id: str
    provider: str
    repo_full_name: str
    repo_id: str
    branch: str
    site_slug: str
    webhook_secret_hash: str
    installation_id: Optional[str] = None
    gitlab_project_hook_id: Optional[str] = None
    auto_deploy_enabled: bool = True
    created_at: Optional[float] = None
    last_event_at: Optional[float] = None
    last_deployed_commit: Optional[str] = None
    last_deploy_status: Optional[str] = None

    def to_public(self) -> dict[str, Any]:
        """The JSON shape the app sees (no ``user_id`` leak — the caller already
        knows it's theirs — and NEVER the secret hash)."""
        return {
            'connectionId': self.connection_id,
            'provider': self.provider,
            'repoFullName': self.repo_full_name,
            'repoId': self.repo_id,
            'branch': self.branch,
            'siteSlug': self.site_slug,
            'installationId': self.installation_id,
            'gitlabProjectHookId': self.gitlab_project_hook_id,
            'autoDeployEnabled': self.auto_deploy_enabled,
            'createdAt': self.created_at,
            'lastEventAt': self.last_event_at,
            'lastDeployedCommit': self.last_deployed_commit,
            'lastDeployStatus': self.last_deploy_status,
        }


# --------------------------------------------------------------------------
# The registry
# --------------------------------------------------------------------------


class GitConnectionRegistry:
    """FS-backed per-user connection store (PRD §3.1) — mirror of `WebRegistry`.

    Layout: ``<root>/<user_id>/<connection_id>.json``. Owner-scoped reads/writes
    (``get``/``delete``/``list_for_user`` only ever touch the caller's own segment);
    a global, identity-free resolver (``connection_for_event``) backs the inbound
    webhook, which has no JWT.
    """

    def __init__(self, root: Optional[Path] = None) -> None:
        self._root = root if root is not None else git_connection_root()

    # -- paths ------------------------------------------------------------
    def _user_dir(self, user_id: str) -> Path:
        return self._root / _safe_user_seg(user_id)

    def record_path(self, user_id: str, connection_id: str) -> Path:
        return self._user_dir(user_id) / f'{_safe_id_seg(connection_id)}.json'

    # -- records ----------------------------------------------------------
    def put(self, record: GitConnection) -> None:
        """Persist ``record`` at ``<root>/<user_id>/<connection_id>.json`` (atomic-ish).

        Writes a ``.tmp`` then ``os.replace`` — the same crash-safe pattern as
        ``WebRegistry.put``.
        """
        path = self.record_path(record.user_id, record.connection_id)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix('.json.tmp')
        tmp.write_text(json.dumps(asdict(record), indent=2), encoding='utf-8')
        os.replace(tmp, path)

    def get(self, user_id: str, connection_id: str) -> Optional[GitConnection]:
        """The caller's OWN connection, or ``None`` (owner-scoped read).

        Reads only ``user_id``'s segment, so a connection owned by another user (or
        absent) reads as ``None`` → the router returns 404 (PRD §5 isolation).
        Defence-in-depth: never return a record whose stored owner isn't the caller.
        """
        path = self.record_path(user_id, connection_id)
        if not path.is_file():
            return None
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return None
        if str(data.get('user_id')) != str(user_id):
            return None
        return _connection_from_dict(data)

    def list_for_user(self, user_id: str) -> list[GitConnection]:
        """Every connection the caller owns (sorted by connection_id), owner-scoped."""
        user_dir = self._user_dir(user_id)
        if not user_dir.exists():
            return []
        out: list[GitConnection] = []
        for rec_file in sorted(user_dir.glob('*.json')):
            try:
                data = json.loads(rec_file.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            if str(data.get('user_id')) != str(user_id):
                continue
            out.append(_connection_from_dict(data))
        return out

    def delete(self, user_id: str, connection_id: str) -> bool:
        """Delete the caller's OWN connection; ``False`` if not theirs/absent.

        Owner-scoped: a connection owned by another user returns ``False`` so the
        router maps it to 404 — user A can never delete user B's connection (PRD §5).
        The provider-side hook teardown (delete the GitLab hook) is the router's job
        (T-G6/T-G8); this drops the local record.
        """
        if self.get(user_id, connection_id) is None:
            return False
        path = self.record_path(user_id, connection_id)
        try:
            path.unlink()
            return True
        except OSError:
            return False

    def all_records(self) -> list[GitConnection]:
        """Every connection across ALL users (admin-scoped enumeration).

        Scans ``<root>/<user>/<connection_id>.json`` for every user dir. The stored
        ``user_id`` is authoritative (a record lacking one, or unreadable, is
        skipped) so a moved/tampered file can never be attributed to the wrong
        owner. NEVER reachable from a per-user route — it backs
        :meth:`connection_for_event` and any background sweep.
        """
        if not self._root.exists():
            return []
        out: list[GitConnection] = []
        for user_dir in sorted(self._root.iterdir()):
            if not user_dir.is_dir():
                continue
            for rec_file in sorted(user_dir.glob('*.json')):
                try:
                    data = json.loads(rec_file.read_text(encoding='utf-8'))
                except (OSError, ValueError):
                    continue
                if not data.get('user_id'):
                    continue
                out.append(_connection_from_dict(data))
        return out

    def connection_for_event(
        self,
        provider: str,
        repo_id: str,
        branch: str,
        *,
        enabled_only: bool = True,
    ) -> Optional[GitConnection]:
        """Resolve an inbound push to its owning connection (PRD §3.3 step 4).

        The webhook has NO caller identity, so this is the admin-scoped global
        lookup (analogous to ``WebRegistry.slug_owner`` / ``live_record``): match a
        single connection by ``(provider, repo_id, branch)``. ``repo_id`` is the
        stable provider numeric id (survives renames — PRD §3.1). With
        ``enabled_only`` (the default), a connection whose ``auto_deploy_enabled`` is
        False is skipped → the endpoint returns a 200 no-op (user paused without
        disconnecting). Returns ``None`` when nothing matches (unknown repo/branch →
        200 no-op). The deploy ``user_id`` is then read from the returned ROW, never
        from the event body.
        """
        if not provider or not repo_id or not branch:
            return None
        for rec in self.all_records():
            if (
                rec.provider == provider
                and str(rec.repo_id) == str(repo_id)
                and rec.branch == branch
            ):
                if enabled_only and not rec.auto_deploy_enabled:
                    continue
                return rec
        return None

    # -- secret verification (inbound, T-G4 reuse) ------------------------
    @staticmethod
    def secret_matches(record: GitConnection, presented_secret: str) -> bool:
        """Constant-time check that ``presented_secret`` matches the stored hash.

        Hashes the presented plaintext and ``hmac.compare_digest`` against
        ``record.webhook_secret_hash`` (mirror of the notify ``/hook`` secret-hash
        compare, T-G1 infra audit §1.2). The inbound verify path (T-G4) calls this
        AFTER resolving the connection by ``(provider, repo_id, branch)``.
        """
        if not presented_secret or not record.webhook_secret_hash:
            return False
        return hmac.compare_digest(hash_secret(presented_secret),
                                   record.webhook_secret_hash)


def _connection_from_dict(data: dict[str, Any]) -> GitConnection:
    """Build a :class:`GitConnection` from stored JSON, ignoring unknown keys.

    Migration-safe (mirror ``web_registry._record_from_dict``): tolerates extra keys
    (forward-compat) and missing optional keys (a record written by an older schema
    still loads — only the required positional fields must be present).
    """
    fields = {
        'connection_id', 'user_id', 'provider', 'repo_full_name', 'repo_id',
        'branch', 'site_slug', 'webhook_secret_hash', 'installation_id',
        'gitlab_project_hook_id', 'auto_deploy_enabled', 'created_at',
        'last_event_at', 'last_deployed_commit', 'last_deploy_status',
    }
    return GitConnection(**{k: v for k, v in data.items() if k in fields})


__all__ = [
    'GitConnection',
    'GitConnectionRegistry',
    'git_connection_root',
    'hash_secret',
    'new_connection_id',
    'new_webhook_secret',
    'SUPPORTED_PROVIDERS',
    '_connection_from_dict',
]
