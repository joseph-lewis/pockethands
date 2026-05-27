"""File-backed reconciler job queue (T-AP2-API1, PRD §6.3 step 4 + §8.4).

The opt-in HTTP handlers (T-AP2-API1 ON, and later API2 OFF / API5 restore)
mutate a user's settings file and then *enqueue a job* describing the
per-user resource work the catalog reconciler must do on its next pass.

PRD §7.4 forbids a server-wide SQLite/Postgres ("Everything lives in
per-user JSON files … NO server-wide SQLite/Postgres added by Part 2"), so
the queue is a single JSON file (`/data/openhands/reconciler-queue.json`).
Every read-modify-write runs under an exclusive `fcntl.flock` on a sibling
`.lock` file, and the file is rewritten temp-file + `fsync` + atomic
`os.replace` — the same crash-safe pattern as the port registry
(`mcp-ports.json`, T-AP2-RC5). Two HTTP handlers racing to enqueue (a user
double-tapping a toggle, two phones) never corrupt or lose a job.

On-disk shape::

    {"version": 1,
     "updated_at": "<ISO-8601 UTC>",
     "jobs": [
       {"id": "<uuid4>",
        "job": "provision_per_user_resource" | "archive_per_user_resource",
        "user_safe_id": "<str>",
        "mcp_name": "<str>",
        "enqueued_at": "<ISO-8601 UTC>"}
     ]}

`enqueue_job()` is idempotent on the `(job, user_safe_id, mcp_name)` triple:
a duplicate job for the same triple already in the queue is NOT appended a
second time — a user double-tapping the toggle must not pile up duplicate
reconciler work (PRD §8.4 "No partial state"). The existing job dict is
returned instead.

A *missing* queue file is a genuine empty queue (first enqueue). An
*unreadable* file (`OSError`) or a *corrupt* one (bad JSON / wrong shape) is
NOT empty — silently treating it as empty would erase queued jobs — so
`read_queue` / `enqueue_job` raise `OptInQueueCorruptError` rather than
wiping the queue, mirroring `port_registry`'s fail-loud contract.
"""
from __future__ import annotations

import fcntl
import json
import logging
import os
import random
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

logger = logging.getLogger(__name__)

# ─── Constants ────────────────────────────────────────────────────────────────

QUEUE_PATH_ENV = 'OH_RECONCILER_QUEUE_PATH'
DEFAULT_QUEUE_PATH = Path('/data/openhands/reconciler-queue.json')

JOB_PROVISION = 'provision_per_user_resource'
JOB_ARCHIVE = 'archive_per_user_resource'
_VALID_JOBS = frozenset({JOB_PROVISION, JOB_ARCHIVE})

QUEUE_VERSION = 1
_QUEUE_FILE_MODE = 0o600

__all__ = [
    'JOB_PROVISION',
    'JOB_ARCHIVE',
    'OptInQueueCorruptError',
    'queue_path',
    'read_queue',
    'enqueue_job',
    'drain_queue',
]


class OptInQueueCorruptError(RuntimeError):
    """The queue file exists but is unreadable / not valid JSON / wrong shape.

    Raised instead of silently treating the queue as empty — that would drop
    every job the reconciler has not yet drained.
    """


# ─── Path helpers ─────────────────────────────────────────────────────────────


def queue_path() -> Path:
    """Resolve the queue file path (env override `OH_RECONCILER_QUEUE_PATH`)."""
    return Path(os.environ.get(QUEUE_PATH_ENV, str(DEFAULT_QUEUE_PATH)))


def _lock_path_for(path: Path) -> Path:
    """Sibling lock file — NEVER the queue file itself, because the atomic
    writer `os.replace`s a new inode over the queue path."""
    return path.parent / f'.{path.name}.lock'


def _utc_now() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


# ─── flock + atomic write (same idiom as port_registry.py, T-AP2-RC5) ────────


@contextmanager
def _flock(lock_path: Path) -> Iterator[None]:
    """Hold an exclusive `fcntl.flock` on a dedicated sibling lock file."""
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _atomic_write(path: Path, data: dict[str, Any]) -> None:
    """Persist `data` as JSON via temp-file + `fsync` + atomic `os.replace`.

    A crash at any point leaves either the prior file or the fully-written new
    file in place — never a truncated/corrupt queue.
    """
    data['updated_at'] = _utc_now()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp'
    try:
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_EXCL, _QUEUE_FILE_MODE)
        os.fchmod(fd, _QUEUE_FILE_MODE)  # umask-proof
        with os.fdopen(fd, 'w') as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.write('\n')
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    finally:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


def _read_jobs(path: Path) -> list[dict[str, Any]]:
    """Return the queue's job list. Missing file → []; corrupt → raise."""
    if not path.exists():
        return []
    try:
        raw = path.read_text()
    except OSError as exc:
        logger.warning('opt_in_queue: cannot read %s — %s', path, exc)
        raise OptInQueueCorruptError(f'{path} is unreadable: {exc}') from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        logger.warning('opt_in_queue: %s is not valid JSON — %s', path, exc)
        raise OptInQueueCorruptError(f'{path} is not valid JSON: {exc}') from exc
    if not isinstance(data, dict) or not isinstance(data.get('jobs'), list):
        logger.warning('opt_in_queue: %s has an unexpected shape', path)
        raise OptInQueueCorruptError(f'{path} has an unexpected shape')
    return [j for j in data['jobs'] if isinstance(j, dict)]


# ─── Public API ───────────────────────────────────────────────────────────────


def read_queue(path: Path | None = None) -> list[dict[str, Any]]:
    """Return the list of pending reconciler jobs (oldest first).

    Raises `OptInQueueCorruptError` if the file exists but cannot be parsed —
    callers must not mistake a corrupt queue for an empty one.
    """
    path = path or queue_path()
    with _flock(_lock_path_for(path)):
        return _read_jobs(path)


def enqueue_job(
    job: str,
    user_safe_id: str,
    mcp_name: str,
    *,
    path: Path | None = None,
) -> dict[str, Any]:
    """Append a reconciler job; return the job dict (new, or the existing dup).

    Idempotent on `(job, user_safe_id, mcp_name)`: a job for the same triple
    already queued is returned unchanged rather than appended again.
    """
    if job not in _VALID_JOBS:
        raise ValueError(
            f'unknown job type {job!r}; expected one of {sorted(_VALID_JOBS)}'
        )
    if not isinstance(user_safe_id, str) or not user_safe_id:
        raise ValueError('user_safe_id must be a non-empty string')
    if not isinstance(mcp_name, str) or not mcp_name:
        raise ValueError('mcp_name must be a non-empty string')

    path = path or queue_path()
    with _flock(_lock_path_for(path)):
        jobs = _read_jobs(path)
        for existing in jobs:
            if (
                existing.get('job') == job
                and existing.get('user_safe_id') == user_safe_id
                and existing.get('mcp_name') == mcp_name
            ):
                logger.info(
                    'opt_in_queue: job already queued job=%s user=%s mcp=%s id=%s',
                    job, user_safe_id, mcp_name, existing.get('id'),
                )
                return existing

        new_job = {
            'id': str(uuid.uuid4()),
            'job': job,
            'user_safe_id': user_safe_id,
            'mcp_name': mcp_name,
            'enqueued_at': _utc_now(),
        }
        jobs.append(new_job)
        _atomic_write(path, {'version': QUEUE_VERSION, 'jobs': jobs})
        logger.info(
            'opt_in_queue: enqueued job=%s user=%s mcp=%s id=%s (queue depth=%d)',
            job, user_safe_id, mcp_name, new_job['id'], len(jobs),
        )
        return new_job


def drain_queue(path: Path | None = None) -> list[dict[str, Any]]:
    """Atomically read-and-clear every pending job; return them (oldest first).

    The background reconciler drains the queue at the start of each tick. The
    read and the clear happen under ONE exclusive flock so a job enqueued
    concurrently with the drain is never silently dropped: it either lands
    before the flock (and is returned + cleared) or after it is released (and
    stays in the file for the next tick). Re-uses the same crash-safe
    temp-file + `fsync` + `os.replace` writer as `enqueue_job`.

    The reconcile that follows a drain is level-triggered off the per-user
    settings files (`build_desired_state`), so the drained jobs are advisory
    wake hints only — clearing them just prevents the queue file from growing
    without bound; it never loses reconcile work.

    Raises `OptInQueueCorruptError` (and leaves the file untouched) if the
    queue exists but cannot be parsed — a corrupt queue must not be wiped.
    A missing file is a genuine empty queue: returns `[]` and writes nothing.
    """
    path = path or queue_path()
    with _flock(_lock_path_for(path)):
        jobs = _read_jobs(path)
        if jobs:
            _atomic_write(path, {'version': QUEUE_VERSION, 'jobs': []})
            logger.info('opt_in_queue: drained %d job(s) from %s', len(jobs), path)
        return jobs
