"""DEPRECATED 2026-05-27 — all MCPs promoted to category C (one container per
opt-in user) per the MCP_PRIVACY_AND_ISOLATION PRD. This module has NO active
consumers. Kept in tree for git-blame archaeology + in case a future MCP
genuinely needs the shared-container shape (unlikely). New MCPs MUST be cat-C.

Category-A per-user resource actions (T-AP2-RC3a, PRD §4.1–4.3 + §8).

RC1 (`per_user_desired_state.py`) builds the READ-ONLY desired-state list.
This module is the next layer: it consumes the category-A `PerUserResourceEntry`
items + a snapshot of what already exists on disk / in Sentinel, computes the
diff, and applies create/archive/delete actions in deterministic order.

Scope is strictly category A — Obsidian (vault dir), MemPalace (palace dir),
Sentinel (project-name prefix). Categories B/C/D get their own action modules
in RC3b/c/d.

Per-MCP semantics (PRD §4.1–4.3):

  Obsidian (vault_dir)
    create:  mkdir `${vault_root}/${user_safe_id}Default/`,
             seed from `vault_template` if provided (idempotent — skip files
             that already exist in the target).
    archive: rename → `${...}Default.archived-YYYY-MM-DD/` on opt-out.
    delete:  shutil.rmtree the archive once `archive_days` have elapsed.

  MemPalace (palace dir parent)
    create:  mkdir `${palace_root}/${user_safe_id}/`. The `palace.db` file
             itself is created lazily by the bridge on first MCP call —
             RC3a only owns the directory.
    archive: rename → `${user_safe_id}.archived-YYYY-MM-DD/`.
    delete:  shutil.rmtree the archive once `archive_days` have elapsed.

  Sentinel (project_prefix)
    create:  call `sentinel_caller.ensure_prefix(user_safe_id)` — idempotent
             on Sentinel's side (PRD §4.3).
    archive: call `sentinel_caller.soft_delete_prefix(user_safe_id)` — flips
             Sentinel's native soft-delete flag.
    delete:  call `sentinel_caller.hard_delete_prefix(user_safe_id)` once
             `archive_days` have elapsed.

The function NEVER raises out. Every failure becomes an `ActionRecord` with
`success=False`. This mirrors Part 1's reconciler contract (PRD §10 T-AP-G3):
the 60s timer must never see an unhandled exception, and the admin endpoint
needs the full failure manifest.

Hardening: `user_safe_id` is re-sanitised here (defence-in-depth) per the
T-AP-E5 lesson — the desired-state builder is lenient about what it accepts
from a settings file, but disk-touching code MUST reject `.`, `..`, empty,
and any char outside `[A-Za-z0-9-]`. An invalid id yields a single
`SKIP_INVALID_USER_SAFE_ID` action and no filesystem call.
"""
from __future__ import annotations

import logging
import re
import shutil
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import Enum
from pathlib import Path
from typing import Callable, Protocol

from .per_user_desired_state import PerUserResourceEntry
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


CATEGORY_A_MCPS: frozenset[str] = frozenset({'obsidian', 'mempalace', 'sentinel'})
"""The closed set of category-A MCPs RC3a knows how to provision."""

USER_SAFE_ID_MAX_LEN = 32
USER_SAFE_ID_DISALLOWED = re.compile(r'[^A-Za-z0-9-]')


def _sanitize_user_safe_id(uid: str) -> str | None:
    """Mirror Part 1's safe-id sanitiser. Returns None if irrecoverable.

    Rules (T-AP-E5 lesson + PRD §4.1 footnote):
      - non-string or empty → None
      - replace any char outside `[A-Za-z0-9-]` with `-`
      - clamp to 32 chars
      - reject `.`, `..`, empty after clamp
      - reject leading `-` (path-tool argv-injection guard)
    """
    if not isinstance(uid, str) or not uid:
        return None
    cleaned = USER_SAFE_ID_DISALLOWED.sub('-', uid)[:USER_SAFE_ID_MAX_LEN]
    if not cleaned or cleaned in ('.', '..'):
        return None
    if cleaned.startswith('-'):
        return None
    return cleaned


# ─── Action vocabulary ───────────────────────────────────────────────────────


class ActionKind(str, Enum):
    CREATE_VAULT_DIR = 'create_vault_dir'
    CREATE_PALACE_DIR = 'create_palace_dir'
    ENSURE_SENTINEL_PREFIX = 'ensure_sentinel_prefix'
    ARCHIVE_VAULT_DIR = 'archive_vault_dir'
    ARCHIVE_PALACE_DIR = 'archive_palace_dir'
    SOFT_DELETE_SENTINEL_PREFIX = 'soft_delete_sentinel_prefix'
    HARD_DELETE_ARCHIVE = 'hard_delete_archive'
    SKIP_INVALID_USER_SAFE_ID = 'skip_invalid_user_safe_id'


@dataclass(frozen=True)
class ActionRecord:
    """One audited operation. Tests assert ordered lists of these."""

    kind: ActionKind
    mcp_name: str
    user_safe_id: str
    target_path: str | None = None
    success: bool = True
    error: str | None = None


# ─── Existing-state snapshot ─────────────────────────────────────────────────


@dataclass
class ArchiveRecord:
    """One already-archived (renamed/soft-deleted) per-user resource.

    Populated either by `inspect_existing_state` (filesystem scan) or by
    `apply_category_a_actions` itself when it archives a freshly-removed
    opt-in. The reaper pass uses `archived_at` to decide when to hard-delete.
    """

    mcp_name: str  # 'obsidian' | 'mempalace' | 'sentinel'
    user_safe_id: str
    archived_at: datetime
    # Filesystem path for obsidian/mempalace; None for sentinel (no on-disk path).
    path: Path | None = None


@dataclass
class CategoryAExistingState:
    """What the reconciler sees on the server BEFORE acting."""

    existing_vault_dirs: set[str] = field(default_factory=set)
    existing_palace_dirs: set[str] = field(default_factory=set)
    existing_sentinel_prefixes: set[str] = field(default_factory=set)
    archives: list[ArchiveRecord] = field(default_factory=list)


# ─── Sentinel-call seam ──────────────────────────────────────────────────────


class SentinelCaller(Protocol):
    """Thin protocol so tests inject a fake recorder; prod wires the real
    Sentinel MCP client. We deliberately keep the surface tiny — only the
    three ops the reconciler needs."""

    def ensure_prefix(self, user_safe_id: str) -> None: ...
    def soft_delete_prefix(self, user_safe_id: str) -> None: ...
    def hard_delete_prefix(self, user_safe_id: str) -> None: ...


class _NoopSentinelCaller:
    """Default for unit-test runtimes that don't wire Sentinel at all.
    Raises on every call so missing wiring shows up loudly, never silently."""

    def ensure_prefix(self, user_safe_id: str) -> None:
        raise RuntimeError(
            'SentinelCaller not configured — wire a real or fake caller into '
            'CategoryARuntime.sentinel_caller before calling category-A actions.'
        )

    def soft_delete_prefix(self, user_safe_id: str) -> None:
        raise RuntimeError('SentinelCaller not configured (soft_delete_prefix)')

    def hard_delete_prefix(self, user_safe_id: str) -> None:
        raise RuntimeError('SentinelCaller not configured (hard_delete_prefix)')


# ─── Runtime container (DI seam for tests) ───────────────────────────────────


@dataclass
class CategoryARuntime:
    """Everything `apply_category_a_actions` needs from the outside world.

    `docker_runner` is plumbed even though category A doesn't shell to docker
    today — it's part of the shared reconciler contract so RC3b/c/d can reuse
    the runtime, and so the headline integration test can assert that the
    category-A path makes ZERO docker calls (the fake-Docker shim records all
    invocations).
    """

    vault_root: Path
    palace_root: Path
    sentinel_caller: SentinelCaller = field(default_factory=_NoopSentinelCaller)
    vault_template: Path | None = None
    clock: Callable[[], datetime] = lambda: datetime.now(timezone.utc)
    archive_days: int = 7
    docker_runner: DockerRunner = real_docker_runner


# ─── Inspection: read disk reality into CategoryAExistingState ───────────────


def _archive_suffix_re() -> re.Pattern[str]:
    return re.compile(r'\.archived-(\d{4}-\d{2}-\d{2})$')


def inspect_existing_state(
    vault_root: Path,
    palace_root: Path,
    sentinel_prefixes_seed: set[str] | None = None,
) -> CategoryAExistingState:
    """Scan the disk; return a CategoryAExistingState.

    Sentinel prefixes are NOT discoverable from the filesystem — the caller
    must seed them by listing Sentinel projects (in production, by calling
    `sentinel_list_projects()` and extracting unique `<prefix>/` heads). The
    seed defaults to empty so tests can drive the diff explicitly.

    Archive directories use the `.archived-YYYY-MM-DD/` suffix. Anything else
    is treated as a live resource.
    """
    state = CategoryAExistingState()
    arch_re = _archive_suffix_re()

    if vault_root.exists():
        for entry in sorted(vault_root.iterdir()):
            if not entry.is_dir():
                continue
            m = arch_re.search(entry.name)
            if m is not None:
                stem = arch_re.sub('', entry.name)
                uid = stem[: -len('Default')] if stem.endswith('Default') else stem
                try:
                    archived_at = datetime.strptime(m.group(1), '%Y-%m-%d').replace(tzinfo=timezone.utc)
                except ValueError:
                    continue
                state.archives.append(ArchiveRecord(
                    mcp_name='obsidian',
                    user_safe_id=uid,
                    archived_at=archived_at,
                    path=entry,
                ))
            else:
                state.existing_vault_dirs.add(entry.name)

    if palace_root.exists():
        for entry in sorted(palace_root.iterdir()):
            if not entry.is_dir():
                continue
            m = arch_re.search(entry.name)
            if m is not None:
                stem = arch_re.sub('', entry.name)
                try:
                    archived_at = datetime.strptime(m.group(1), '%Y-%m-%d').replace(tzinfo=timezone.utc)
                except ValueError:
                    continue
                state.archives.append(ArchiveRecord(
                    mcp_name='mempalace',
                    user_safe_id=stem,
                    archived_at=archived_at,
                    path=entry,
                ))
            else:
                state.existing_palace_dirs.add(entry.name)

    if sentinel_prefixes_seed:
        state.existing_sentinel_prefixes.update(sentinel_prefixes_seed)

    return state


# ─── Internal create/archive/delete helpers ──────────────────────────────────


def _create_vault_dir(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
) -> ActionRecord:
    vault_dir_name = f'{safe}Default'
    target = runtime.vault_root / vault_dir_name
    try:
        target.mkdir(parents=True, exist_ok=True)
        if runtime.vault_template is not None and runtime.vault_template.exists():
            for f in runtime.vault_template.iterdir():
                dst = target / f.name
                if dst.exists():
                    continue
                if f.is_file():
                    shutil.copy2(f, dst)
                elif f.is_dir():
                    shutil.copytree(f, dst)
        state.existing_vault_dirs.add(vault_dir_name)
        return ActionRecord(
            kind=ActionKind.CREATE_VAULT_DIR,
            mcp_name='obsidian',
            user_safe_id=safe,
            target_path=str(target),
        )
    except OSError as exc:
        return ActionRecord(
            kind=ActionKind.CREATE_VAULT_DIR,
            mcp_name='obsidian',
            user_safe_id=safe,
            target_path=str(target),
            success=False,
            error=str(exc)[-200:],
        )


def _create_palace_dir(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
) -> ActionRecord:
    target = runtime.palace_root / safe
    try:
        target.mkdir(parents=True, exist_ok=True)
        state.existing_palace_dirs.add(safe)
        return ActionRecord(
            kind=ActionKind.CREATE_PALACE_DIR,
            mcp_name='mempalace',
            user_safe_id=safe,
            target_path=str(target),
        )
    except OSError as exc:
        return ActionRecord(
            kind=ActionKind.CREATE_PALACE_DIR,
            mcp_name='mempalace',
            user_safe_id=safe,
            target_path=str(target),
            success=False,
            error=str(exc)[-200:],
        )


def _ensure_sentinel_prefix(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
) -> ActionRecord:
    try:
        runtime.sentinel_caller.ensure_prefix(safe)
        state.existing_sentinel_prefixes.add(safe)
        return ActionRecord(
            kind=ActionKind.ENSURE_SENTINEL_PREFIX,
            mcp_name='sentinel',
            user_safe_id=safe,
            target_path=safe,
        )
    except Exception as exc:  # noqa: BLE001 — Sentinel client may raise anything
        return ActionRecord(
            kind=ActionKind.ENSURE_SENTINEL_PREFIX,
            mcp_name='sentinel',
            user_safe_id=safe,
            target_path=safe,
            success=False,
            error=f'{type(exc).__name__}: {exc}'[-200:],
        )


def _archive_vault_dir(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
    now: datetime,
) -> ActionRecord | None:
    vault_dir_name = f'{safe}Default'
    source = runtime.vault_root / vault_dir_name
    if not source.exists():
        return None
    archived_name = f'{vault_dir_name}.archived-{now.strftime("%Y-%m-%d")}'
    target = runtime.vault_root / archived_name
    if target.exists():
        # Idempotency: an archive from today's pass already exists.
        return None
    try:
        source.rename(target)
        state.existing_vault_dirs.discard(vault_dir_name)
        state.archives.append(ArchiveRecord(
            mcp_name='obsidian',
            user_safe_id=safe,
            archived_at=now,
            path=target,
        ))
        return ActionRecord(
            kind=ActionKind.ARCHIVE_VAULT_DIR,
            mcp_name='obsidian',
            user_safe_id=safe,
            target_path=str(target),
        )
    except OSError as exc:
        return ActionRecord(
            kind=ActionKind.ARCHIVE_VAULT_DIR,
            mcp_name='obsidian',
            user_safe_id=safe,
            target_path=str(target),
            success=False,
            error=str(exc)[-200:],
        )


def _archive_palace_dir(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
    now: datetime,
) -> ActionRecord | None:
    source = runtime.palace_root / safe
    if not source.exists():
        return None
    archived_name = f'{safe}.archived-{now.strftime("%Y-%m-%d")}'
    target = runtime.palace_root / archived_name
    if target.exists():
        return None
    try:
        source.rename(target)
        state.existing_palace_dirs.discard(safe)
        state.archives.append(ArchiveRecord(
            mcp_name='mempalace',
            user_safe_id=safe,
            archived_at=now,
            path=target,
        ))
        return ActionRecord(
            kind=ActionKind.ARCHIVE_PALACE_DIR,
            mcp_name='mempalace',
            user_safe_id=safe,
            target_path=str(target),
        )
    except OSError as exc:
        return ActionRecord(
            kind=ActionKind.ARCHIVE_PALACE_DIR,
            mcp_name='mempalace',
            user_safe_id=safe,
            target_path=str(target),
            success=False,
            error=str(exc)[-200:],
        )


def _soft_delete_sentinel_prefix(
    safe: str,
    runtime: CategoryARuntime,
    state: CategoryAExistingState,
    now: datetime,
) -> ActionRecord:
    try:
        runtime.sentinel_caller.soft_delete_prefix(safe)
        state.existing_sentinel_prefixes.discard(safe)
        state.archives.append(ArchiveRecord(
            mcp_name='sentinel',
            user_safe_id=safe,
            archived_at=now,
            path=None,
        ))
        return ActionRecord(
            kind=ActionKind.SOFT_DELETE_SENTINEL_PREFIX,
            mcp_name='sentinel',
            user_safe_id=safe,
            target_path=safe,
        )
    except Exception as exc:  # noqa: BLE001
        return ActionRecord(
            kind=ActionKind.SOFT_DELETE_SENTINEL_PREFIX,
            mcp_name='sentinel',
            user_safe_id=safe,
            target_path=safe,
            success=False,
            error=f'{type(exc).__name__}: {exc}'[-200:],
        )


def _hard_delete_archive(
    archive: ArchiveRecord,
    runtime: CategoryARuntime,
) -> ActionRecord:
    if archive.mcp_name == 'sentinel':
        try:
            runtime.sentinel_caller.hard_delete_prefix(archive.user_safe_id)
            return ActionRecord(
                kind=ActionKind.HARD_DELETE_ARCHIVE,
                mcp_name='sentinel',
                user_safe_id=archive.user_safe_id,
                target_path=archive.user_safe_id,
            )
        except Exception as exc:  # noqa: BLE001
            return ActionRecord(
                kind=ActionKind.HARD_DELETE_ARCHIVE,
                mcp_name='sentinel',
                user_safe_id=archive.user_safe_id,
                target_path=archive.user_safe_id,
                success=False,
                error=f'{type(exc).__name__}: {exc}'[-200:],
            )

    if archive.path is None or not archive.path.exists():
        return ActionRecord(
            kind=ActionKind.HARD_DELETE_ARCHIVE,
            mcp_name=archive.mcp_name,
            user_safe_id=archive.user_safe_id,
            target_path=str(archive.path) if archive.path else None,
            success=False,
            error='archive path missing on disk; nothing to delete',
        )
    try:
        shutil.rmtree(archive.path)
        return ActionRecord(
            kind=ActionKind.HARD_DELETE_ARCHIVE,
            mcp_name=archive.mcp_name,
            user_safe_id=archive.user_safe_id,
            target_path=str(archive.path),
        )
    except OSError as exc:
        return ActionRecord(
            kind=ActionKind.HARD_DELETE_ARCHIVE,
            mcp_name=archive.mcp_name,
            user_safe_id=archive.user_safe_id,
            target_path=str(archive.path),
            success=False,
            error=str(exc)[-200:],
        )


# ─── Public entrypoint ───────────────────────────────────────────────────────


def apply_category_a_actions(
    desired_entries: list[PerUserResourceEntry],
    state: CategoryAExistingState,
    runtime: CategoryARuntime,
) -> list[ActionRecord]:
    """Drive create → archive → delete for category-A per-user resources.

    Order within a single pass (asserted by the headline integration test):
      1. CREATE  — sorted by (mcp_name, user_safe_id) for determinism.
                   Per user: vault dir, then palace dir, then sentinel prefix
                   (alphabetical by mcp_name lands them in that order).
      2. ARCHIVE — existing resources whose user is no longer in desired.
                   Same sort order.
      3. DELETE  — archives older than `runtime.archive_days` get hard-deleted.

    `state` is mutated in place — tests can run the function twice on the
    same state to assert idempotency.
    """
    actions: list[ActionRecord] = []
    now = runtime.clock()

    # Filter to category A; dedupe (mcp, user) pairs.
    category_a_entries = sorted(
        {
            (e.mcp_name, e.user_safe_id)
            for e in desired_entries
            if e.mcp_name in CATEGORY_A_MCPS
        },
    )

    desired_users_by_mcp: dict[str, set[str]] = {mcp: set() for mcp in CATEGORY_A_MCPS}

    # ── CREATE phase ────────────────────────────────────────────────────────
    for mcp_name, user_safe_id_raw in category_a_entries:
        safe = _sanitize_user_safe_id(user_safe_id_raw)
        if safe is None:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_INVALID_USER_SAFE_ID,
                mcp_name=mcp_name,
                user_safe_id=user_safe_id_raw,
                success=False,
                error=f'rejected user_safe_id {user_safe_id_raw!r}',
            ))
            continue

        desired_users_by_mcp[mcp_name].add(safe)

        if mcp_name == 'obsidian':
            vault_dir_name = f'{safe}Default'
            if vault_dir_name not in state.existing_vault_dirs:
                actions.append(_create_vault_dir(safe, runtime, state))
        elif mcp_name == 'mempalace':
            if safe not in state.existing_palace_dirs:
                actions.append(_create_palace_dir(safe, runtime, state))
        elif mcp_name == 'sentinel':
            if safe not in state.existing_sentinel_prefixes:
                actions.append(_ensure_sentinel_prefix(safe, runtime, state))

    # ── ARCHIVE phase ───────────────────────────────────────────────────────
    # Obsidian: any existing `${safe}Default` whose safe is no longer desired.
    for vault_dir in sorted(state.existing_vault_dirs):
        if not vault_dir.endswith('Default'):
            continue
        uid = vault_dir[: -len('Default')]
        if uid not in desired_users_by_mcp['obsidian']:
            res = _archive_vault_dir(uid, runtime, state, now)
            if res is not None:
                actions.append(res)

    # MemPalace
    for palace_dir in sorted(state.existing_palace_dirs):
        if palace_dir not in desired_users_by_mcp['mempalace']:
            res = _archive_palace_dir(palace_dir, runtime, state, now)
            if res is not None:
                actions.append(res)

    # Sentinel
    for prefix in sorted(state.existing_sentinel_prefixes):
        if prefix not in desired_users_by_mcp['sentinel']:
            actions.append(_soft_delete_sentinel_prefix(prefix, runtime, state, now))

    # ── DELETE phase (reaper) ───────────────────────────────────────────────
    # Snapshot — we'll mutate `state.archives` as we delete.
    for archive in sorted(
        list(state.archives),
        key=lambda a: (a.archived_at, a.mcp_name, a.user_safe_id),
    ):
        age_days = (now - archive.archived_at).days
        if age_days < runtime.archive_days:
            continue
        rec = _hard_delete_archive(archive, runtime)
        actions.append(rec)
        if rec.success and archive in state.archives:
            state.archives.remove(archive)

    # ── Structured summary log (single line — easy to grep) ────────────────
    by_kind: dict[str, int] = {}
    for a in actions:
        by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
    logger.info(
        'category_a_actions_summary total=%d %s',
        len(actions),
        ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
    )
    return actions
