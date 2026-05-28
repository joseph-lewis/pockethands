"""Approve-flow plumbing: re-validate → flock → atomic YAML write →
trigger reconciler (PRD §2.6).

Lives in its own module so the route handler stays thin. The function
returns `(http_status, body)` tuples rather than raising HTTPException
so the route adapter retains full control over the response shape.

The reconciler is invoked fire-and-forget via
`asyncio.create_task(asyncio.to_thread(reconcile, ...))` (PRD §7.4) IF
the call chain is on an event loop; otherwise it is dispatched via a
background `threading.Thread` so unit tests that drive the function
synchronously still see `reconciler_started=True`.
"""
from __future__ import annotations

import asyncio
import fcntl
import logging
import os
import random
import threading
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Iterator

from sqlalchemy.orm import Session

from openhands.server.mcp_community import storage
from openhands.server.mcp_community.community_validator import (
    validate_community_yaml,
)
from openhands.server.mcp_community.config import (
    CATALOG_FILE_MODE,
    LOCK_FILE_MODE,
    catalog_dir as default_catalog_dir,
    locks_dir as default_locks_dir,
)
from openhands.server.mcp_community.models import (
    STATUS_APPROVED,
    STATUS_PENDING,
)

logger = logging.getLogger(__name__)

CATALOG_LOCK_NAME = 'mcp_community_catalog.lock'

# Reconciler injection seam — tests swap this for a no-op.
# Default loads the real reconciler lazily (its docker-shelling deps
# would otherwise pull into every import of mcp_community).
_ReconcilerFn = Callable[[], None]


def _default_reconciler() -> None:  # pragma: no cover — exercised via tests
    """Best-effort import + call of the upstream catalog reconciler.

    A reconciler crash (or a deploy where it isn't reachable) MUST NOT
    fail the approval — the YAML is already on disk and admin can poke
    the existing `/admin/mcp-catalog/reload` endpoint manually.
    """
    try:
        from openhands.server.mcp_catalog.reconciler import reconcile  # noqa: WPS433 — lazy import
    except Exception as exc:  # noqa: BLE001 — best-effort hook
        logger.warning('mcp_community: reconciler unavailable — %s', exc)
        return
    try:
        reconcile()
    except Exception as exc:  # noqa: BLE001 — best-effort hook
        logger.warning('mcp_community: reconciler raised — %s', exc)


_reconciler_hook: _ReconcilerFn = _default_reconciler


def set_reconciler_hook(fn: _ReconcilerFn) -> None:
    """Test seam: replace the function called after a successful write."""
    global _reconciler_hook
    _reconciler_hook = fn


# ─── flock ───────────────────────────────────────────────────────────────────


@contextmanager
def _catalog_lock(locks_root: Path) -> Iterator[None]:
    """Exclusive `fcntl.flock` on the shared community catalog lock file
    (PRD §7.2 — same pattern as `_user_lock` in mcp_opt_ins/router.py).
    """
    locks_root.mkdir(parents=True, exist_ok=True)
    lock_path = locks_root / CATALOG_LOCK_NAME
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, LOCK_FILE_MODE)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


# ─── atomic YAML write ───────────────────────────────────────────────────────


def _atomic_write_yaml(path: Path, body: str) -> None:
    """Persist `body` to `path` via temp-file + `fsync` + `os.replace` +
    parent-dir `fsync` (PRD §7.3 — mirrors `_atomic_write_settings`).

    File mode is forced to 0644 regardless of umask so concurrent reads
    by the reconciler always see a world-readable catalog entry.
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / (
        f'.{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp'
    )
    try:
        fd = os.open(
            str(tmp),
            os.O_CREAT | os.O_WRONLY | os.O_EXCL,
            CATALOG_FILE_MODE,
        )
        os.fchmod(fd, CATALOG_FILE_MODE)  # umask-proof
        with os.fdopen(fd, 'w') as fh:
            fh.write(body)
            if not body.endswith('\n'):
                fh.write('\n')
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except Exception:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass
        raise


# ─── reconciler trigger ──────────────────────────────────────────────────────


def _trigger_reconciler() -> bool:
    """Kick off the reconciler fire-and-forget. Returns True if it was
    scheduled (the only failure mode is "no event loop AND threading
    failed to start", which is essentially impossible)."""
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        loop = None

    if loop is not None:
        loop.create_task(asyncio.to_thread(_reconciler_hook))
        return True

    thread = threading.Thread(target=_reconciler_hook, daemon=True)
    thread.start()
    # Returning .is_alive() races with fast hooks (test stubs finish in
    # microseconds). A successful .start() means the work is dispatched —
    # that's what "started" means for our caller contract.
    return True


# ─── public entry-point ──────────────────────────────────────────────────────


def approve_submission(
    session: Session,
    submission_id: str,
    *,
    reviewer_safe_id: str,
    catalog_dir: Path | None = None,
    locks_dir: Path | None = None,
) -> tuple[int, dict[str, Any]]:
    """Approve a pending submission and write its YAML to the catalog.

    Returns `(http_status, body)`. The body shape on success matches
    `schemas.ApproveResponse`. Errors:

      - 404: id doesn't exist
      - 409: status is not pending (already-approved / rejected / etc.)
            OR (TOCTOU guard) the catalog already has a file by that name
      - 422: re-validation failed; body has `errors: [...]`
    """
    cat_dir = catalog_dir if catalog_dir is not None else default_catalog_dir()
    lck_dir = locks_dir if locks_dir is not None else default_locks_dir()

    row = storage.get_submission(session, submission_id)
    if row is None:
        return 404, {'detail': 'submission not found'}
    if row['status'] != STATUS_PENDING:
        return 409, {'detail': f"cannot approve — status is {row['status']}"}

    # PRD §2.6 step 2 — re-run both validators. The YAML body might be
    # invalid now (catalog grew a new entry by that name; allowed registries
    # tightened; etc.).
    names_in_flight = storage.pending_names(session) - {str(row['name'])}
    parsed, errors = validate_community_yaml(
        str(row['yaml_body']),
        catalog_dir=cat_dir,
        pending_names=names_in_flight,
    )
    if errors or parsed is None:
        return 422, {'errors': errors}

    name = str(parsed['name'])
    yaml_path = cat_dir / f'{name}.yml'

    with _catalog_lock(lck_dir):
        # PRD §2.6 step 4b — TOCTOU re-check inside the lock: another
        # admin might have approved a same-name row in the gap between
        # the validator pass and the lock acquisition.
        if yaml_path.exists():
            return 409, {
                'detail': f"a catalog entry named '{name}' already exists",
            }
        _atomic_write_yaml(yaml_path, str(row['yaml_body']))

        updated = storage.update_status(
            session,
            submission_id,
            new_status=STATUS_APPROVED,
            reviewer_safe_id=reviewer_safe_id,
            review_notes=None,
        )
        if updated is None:
            # Should never happen — we already loaded the row — but if
            # the row vanished mid-flight, surface that honestly.
            return 500, {'detail': 'submission disappeared during approval'}

    reconciler_started = _trigger_reconciler()

    return 200, {
        'id': updated['id'],
        'name': updated['name'],
        'status': STATUS_APPROVED,
        'catalog_yaml_path': str(yaml_path),
        'reconciler_started': reconciler_started,
    }
