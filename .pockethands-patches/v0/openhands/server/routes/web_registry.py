"""Pure slug allocation + per-user site registry for the GoCode "Install → Web"
pipeline (PRD §2.3, T-W4).

This is the FastAPI-free data layer that backs the "Vercel name" UX: it owns the
slug suggester (reused from `web_detect_flow`), the **reserved denylist** (the
static seed + any live Caddy hosts injected via env), **collision handling with an
auto-suffix**, and the **per-user JSON registry** under
``<registry_root>/<user_id>/<slug>.json`` recording
``{slug,user_id,repo,gitProvider,ref,moduleDir,kind,createdAt,expiresAt,
publishDir,containerId?,url}``.

Two invariants (PRD §2.3 / §5):

* **Global slug uniqueness** — a slug maps to AT MOST one user. ``slug_owner`` scans
  the registry across users so two different users (or two different repos) never
  collide on a slug; ``allocate_slug`` auto-suffixes (``-a4f``) until it finds a
  free name, treating a slug the SAME user already owns as reusable (a re-deploy
  keeps its slug — the 90-day-clock reset is T-W9).
* **Per-user isolation** — ``get`` / ``delete`` are owner-scoped: a record minted by
  user A is invisible (returns ``None`` / ``False``) to user B, so the router maps a
  foreign/unknown slug to a 404 (never leaks another user's existence).

The module holds ZERO web-framework imports (it reuses only the pure
`web_detect_flow` slug helpers + `apk_build_flow.BuildError`), so it unit-tests on
any host. The router (`routes/web_deploy.py`) is the only caller that does real
I/O against the default registry root.
"""
from __future__ import annotations

import json
import logging
import os
import re
import secrets
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Callable, Optional

from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes.web_detect_flow import (
    RESERVED_SLUGS,
    SLUG_MAX_LEN,
    slugify,
    suggest_slug,
)

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Reserved denylist (PRD §2.3): the static seed + the live Caddy hosts.
# --------------------------------------------------------------------------

#: Length of the random collision suffix (base36), e.g. ``-a4f`` (operator: the
#: slug must stay "not too long" — see SLUG_MAX_LEN).
_SUFFIX_LEN = 3
_SUFFIX_ALPHABET = 'abcdefghijklmnopqrstuvwxyz0123456789'
_USER_SEG_RE = re.compile(r'[^A-Za-z0-9._-]')


def reserved_slugs() -> frozenset[str]:
    """The full reserved denylist a slug may NEVER be allocated as (PRD §2.3).

    The static seed (`web_detect_flow.RESERVED_SLUGS`: oh/ai/ai2/www/api/admin/app
    + the known service hosts) UNION the live Caddy host labels, supplied at deploy
    time via ``POCKETHANDS_WEB_RESERVED_EXTRA`` (a comma/space-separated list) so
    the operator can fence off existing Caddyfile hosts without a code change. Each
    entry is slugified so a stray ``Oh.`` / `` api `` still matches.
    """
    extra = os.getenv('POCKETHANDS_WEB_RESERVED_EXTRA', '')
    out = set(RESERVED_SLUGS)
    for raw in re.split(r'[,\s]+', extra):
        s = slugify(raw)
        if s:
            out.add(s)
    return frozenset(out)


def _rand_suffix() -> str:
    """A short random base36 suffix (e.g. ``a4f``) for collision auto-suffixing."""
    return ''.join(secrets.choice(_SUFFIX_ALPHABET) for _ in range(_SUFFIX_LEN))


def _with_suffix(base: str, suffix: str) -> str:
    """Append ``-<suffix>`` to ``base``, trimming so the result stays ≤ SLUG_MAX_LEN."""
    keep = max(1, SLUG_MAX_LEN - len(suffix) - 1)
    trimmed = base[:keep].strip('-') or base[:keep] or 'site'
    return slugify(f'{trimmed}-{suffix}')


# --------------------------------------------------------------------------
# Registry root + record model
# --------------------------------------------------------------------------


def web_registry_root() -> Path:
    """Base dir for per-user slug records (``POCKETHANDS_WEB_REGISTRY_ROOT``).

    Default is ``/.openhands/web-sites`` (PRD §2.3, verbatim): in the openhands-app
    container the persistent state dir (host ``/home/claude/.openhands``) is
    bind-mounted at ``/.openhands``, so records survive image redeploys and are
    host-visible to the T-W9 reaper. This is the metadata registry, DISTINCT from
    `web_build_flow.web_sites_root` (the published bundles). Tests override the env.
    """
    return Path(
        os.getenv('POCKETHANDS_WEB_REGISTRY_ROOT', '/.openhands/web-sites')
    )


def _safe_user_seg(user_id: str) -> str:
    """A filesystem-safe directory name for a user id (separators → ``_``)."""
    seg = _USER_SEG_RE.sub('_', (user_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', 'empty/invalid user identity', status=422,
            stage='request',
        )
    return seg


@dataclass
class WebSiteRecord:
    """One published site's registry entry, owned by exactly one user (PRD §2.3)."""

    slug: str
    user_id: str
    repo: str
    git_provider: str
    ref: Optional[str] = None
    module_dir: str = ''
    kind: Optional[str] = None
    created_at: Optional[float] = None
    expires_at: Optional[float] = None
    publish_dir: Optional[str] = None
    container_id: Optional[str] = None
    url: Optional[str] = None

    def to_public(self) -> dict[str, Any]:
        """The JSON shape `GET /web/sites` exposes to the phone (no user_id leak —
        the caller already knows it's theirs)."""
        return {
            'slug': self.slug,
            'repo': self.repo,
            'gitProvider': self.git_provider,
            'ref': self.ref,
            'moduleDir': self.module_dir,
            'kind': self.kind,
            'createdAt': self.created_at,
            'expiresAt': self.expires_at,
            'url': self.url,
        }


# --------------------------------------------------------------------------
# The registry
# --------------------------------------------------------------------------


class WebRegistry:
    """FS-backed slug allocator + per-user site registry (PRD §2.3).

    Layout: ``<root>/<user_id>/<slug>.json``. The slug→user map is global for
    uniqueness (``slug_owner`` scans every user dir); each record is owner-scoped
    (``get``/``delete`` only ever touch the caller's own segment).
    """

    def __init__(self, root: Optional[Path] = None,
                 rand: Callable[[], str] = _rand_suffix) -> None:
        self._root = root if root is not None else web_registry_root()
        self._rand = rand

    # -- paths ------------------------------------------------------------
    def _user_dir(self, user_id: str) -> Path:
        return self._root / _safe_user_seg(user_id)

    def record_path(self, user_id: str, slug: str) -> Path:
        return self._user_dir(user_id) / f'{slugify(slug) or slug}.json'

    # -- uniqueness / availability ---------------------------------------
    def slug_owner(self, slug: str) -> Optional[str]:
        """The user_id that owns ``slug`` globally, or ``None`` if free.

        Scans every ``<user>/<slug>.json`` (small N). The on-disk record's
        ``user_id`` is authoritative — never the directory name — so a tampered
        directory can't reassign ownership.
        """
        target = slugify(slug)
        if not target:
            return None
        if not self._root.exists():
            return None
        for user_dir in self._root.iterdir():
            if not user_dir.is_dir():
                continue
            rec_file = user_dir / f'{target}.json'
            if rec_file.is_file():
                try:
                    data = json.loads(rec_file.read_text(encoding='utf-8'))
                    owner = data.get('user_id')
                    if owner:
                        return str(owner)
                except (OSError, ValueError):
                    continue
        return None

    def live_record(self, slug: str, now: float) -> Optional[WebSiteRecord]:
        """The GLOBAL, expiry-aware record for ``slug``, or ``None`` (PRD §3.4, T-W6).

        Unlike :meth:`get` (owner-scoped), this resolves a slug WITHOUT a caller
        identity — it is the authoritative "is this slug a live, non-expired site"
        check that backs the PUBLIC ``/web/tls-ask`` Caddy on-demand-TLS gate and
        the reaper. Returns ``None`` for an unknown, reserved, or expired slug. The
        stored ``user_id`` (not the dir name) stays authoritative via
        :meth:`slug_owner` + :meth:`get`. Leaks nothing beyond "is this slug live"
        (already public via DNS), so it is safe to expose unauthenticated.
        """
        s = slugify(slug)
        if not s or s in reserved_slugs():
            return None
        owner = self.slug_owner(s)
        if not owner:
            return None
        record = self.get(owner, s)
        if record is None:
            return None
        if record.expires_at is not None and now >= record.expires_at:
            return None
        return record

    def is_available(self, slug: str, *, for_user: Optional[str] = None) -> bool:
        """True iff ``slug`` is a valid, non-reserved, unowned name.

        A slug already owned by ``for_user`` counts as available TO THEM (a
        re-deploy keeps its slug); owned by anyone else → unavailable.
        """
        s = slugify(slug)
        if not s or s in reserved_slugs():
            return False
        owner = self.slug_owner(s)
        return owner is None or owner == for_user

    # -- allocation -------------------------------------------------------
    def allocate_slug(
        self,
        requested: Optional[str],
        user_id: str,
        *,
        repo: str = '',
        module_dir: str = '',
    ) -> str:
        """Resolve a FREE, non-reserved slug for ``user_id`` (PRD §2.3 collision).

        * An explicit ``requested`` slug is slugified; a blank one is derived from
          the repo/module name (the suggester).
        * An EXPLICITLY-requested reserved name is rejected (409) — the user asked
          for ``api``/``oh``; a DERIVED reserved name is softened with ``-app``.
        * On a global collision (another user holds the name) the slug is
          auto-suffixed (``-a4f``) until free. A name the SAME user already owns is
          returned unchanged (re-deploy keeps its slug).
        """
        explicit = bool(requested and slugify(requested))
        candidate = slugify(requested) if explicit else ''
        if not candidate:
            candidate = suggest_slug(repo, module_dir) or ''
        if not candidate:
            raise BuildError(
                'invalid_slug', 'could not derive a valid slug from the request',
                status=422, stage='request',
            )

        reserved = reserved_slugs()
        if candidate in reserved:
            if explicit:
                raise BuildError(
                    'invalid_slug',
                    f'"{candidate}" is a reserved name; choose another',
                    status=409, stage='request',
                )
            candidate = slugify(f'{candidate}-app') or candidate
            # An -app-suffixed reserved name is itself reserved only if the
            # operator fenced it; if so, fall through to the suffix loop below.

        base = candidate
        attempt = candidate
        # Bounded loop: a handful of base36 suffixes is astronomically unlikely to
        # all collide; the cap is a safety net against a pathological registry.
        for _ in range(64):
            if attempt not in reserved and (
                (owner := self.slug_owner(attempt)) is None or owner == user_id
            ):
                return attempt
            attempt = _with_suffix(base, self._rand())
        # Pathological fallback — extremely unlikely; keep the slug well-formed.
        raise BuildError(
            'slug_unavailable',
            'could not allocate a free slug after many attempts',
            status=409, stage='request',
        )

    # -- records ----------------------------------------------------------
    def put(self, record: WebSiteRecord) -> None:
        """Persist ``record`` at ``<root>/<user_id>/<slug>.json`` (atomic-ish)."""
        path = self.record_path(record.user_id, record.slug)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix('.json.tmp')
        tmp.write_text(json.dumps(asdict(record), indent=2), encoding='utf-8')
        os.replace(tmp, path)

    def get(self, user_id: str, slug: str) -> Optional[WebSiteRecord]:
        """The caller's OWN record for ``slug``, or ``None`` (owner-scoped read).

        Reads only ``user_id``'s segment, so a slug owned by another user (or
        absent) reads as ``None`` → the router returns 404 (PRD §5 isolation).
        """
        path = self.record_path(user_id, slug)
        if not path.is_file():
            return None
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return None
        # Defence-in-depth: never return a record whose stored owner isn't the
        # caller (guards a moved/tampered file).
        if str(data.get('user_id')) != str(user_id):
            return None
        return _record_from_dict(data)

    def all_records(self) -> list[WebSiteRecord]:
        """Every site record across ALL users (for the T-W9 reaper sweep).

        Scans ``<root>/<user>/<slug>.json`` for every user dir (small N — one
        record per published site). The stored ``user_id`` is authoritative (a
        record whose payload lacks a user_id, or is unreadable, is skipped) so a
        moved/tampered file can never be reaped under the wrong owner. Owner-scoped
        reads (:meth:`get`/:meth:`delete`) stay the per-user API; this is the
        admin-scoped enumeration the background reaper needs and is NEVER reachable
        from a per-user route.
        """
        if not self._root.exists():
            return []
        out: list[WebSiteRecord] = []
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
                out.append(_record_from_dict(data))
        return out

    def list_for_user(self, user_id: str) -> list[WebSiteRecord]:
        """Every record the caller owns (sorted by slug), for `GET /web/sites`."""
        user_dir = self._user_dir(user_id)
        if not user_dir.exists():
            return []
        out: list[WebSiteRecord] = []
        for rec_file in sorted(user_dir.glob('*.json')):
            try:
                data = json.loads(rec_file.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            if str(data.get('user_id')) != str(user_id):
                continue
            out.append(_record_from_dict(data))
        return out

    def delete(self, user_id: str, slug: str) -> bool:
        """Delete the caller's OWN record for ``slug``; ``False`` if not theirs.

        Owner-scoped: a slug owned by another user (or absent) returns ``False`` so
        the router maps it to 404 — user A can never delete user B's slug (PRD §5).
        The published-bundle/container teardown is T-W9; this drops the metadata.
        """
        if self.get(user_id, slug) is None:
            return False
        path = self.record_path(user_id, slug)
        try:
            path.unlink()
            return True
        except OSError:
            return False


def _record_from_dict(data: dict[str, Any]) -> WebSiteRecord:
    """Build a :class:`WebSiteRecord` from stored JSON, ignoring unknown keys."""
    fields = {
        'slug', 'user_id', 'repo', 'git_provider', 'ref', 'module_dir', 'kind',
        'created_at', 'expires_at', 'publish_dir', 'container_id', 'url',
    }
    return WebSiteRecord(**{k: v for k, v in data.items() if k in fields})


__all__ = [
    'WebRegistry',
    'WebSiteRecord',
    'web_registry_root',
    'reserved_slugs',
    '_record_from_dict',
]
