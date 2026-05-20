"""Reconcile a validated MCP catalog with the running docker fleet.

Per PRD §10 T-AP-G3. Idempotent: rebuilds only when the build context's
sha256 changes; brings containers up via `docker compose up -d --remove-orphans`
so unchanged services are left alone and orphans of removed entries are dropped.

The subprocess shell-out is mediated by `DockerRunner`, a small protocol that
takes an argv list and returns a `CompletedRun`. Production calls
`real_docker_runner` (subprocess.run wrapper). Integration tests inject a fake
runner so the gate doesn't need a live docker daemon.

NEVER raises out of `reconcile()` — all errors land in `ReconcileReport`'s
`validation_errors` / `build_failed` / `runtime_errors` fields. This lets the
FastAPI router (T-AP-G4) call it without a try/except.
"""
from __future__ import annotations

import hashlib
import shutil
import subprocess
import time
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Protocol

from .compose_generator import (
    BUILD_CONTEXT_ROOT,
    GENERATED_DIR,
    write as write_compose,
)
from .validator import CatalogEntry, validate_catalog_dir

REPO_CATALOG_DEFAULT = Path('/workspace/pockethands/mcp-catalog')
BUILD_INJECTIONS_ROOT = Path('/home/claude/openhands-mcp/build-injections')
BUILD_LOGS_DIR = Path('/home/claude/openhands-mcp/build-logs')
HASH_STATE_DIR = Path('/home/claude/openhands-mcp/build-state')


@dataclass
class CompletedRun:
    returncode: int
    stdout: str = ''
    stderr: str = ''


class DockerRunner(Protocol):
    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: float | None = None,
    ) -> CompletedRun:
        ...


def real_docker_runner(
    argv: list[str],
    *,
    cwd: Path | None = None,
    timeout: float | None = None,
) -> CompletedRun:
    """Production runner — `subprocess.run` wrapper. No shell."""
    try:
        proc = subprocess.run(
            argv,
            cwd=str(cwd) if cwd else None,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return CompletedRun(returncode=proc.returncode, stdout=proc.stdout, stderr=proc.stderr)
    except subprocess.TimeoutExpired as e:
        return CompletedRun(returncode=124, stdout='', stderr=f'timeout after {e.timeout}s')
    except FileNotFoundError as e:
        return CompletedRun(returncode=127, stdout='', stderr=str(e))


@dataclass
class ReconcileReport:
    valid_entries: int = 0
    built: list[str] = field(default_factory=list)
    pulled: list[str] = field(default_factory=list)
    started: list[str] = field(default_factory=list)
    unchanged: list[str] = field(default_factory=list)
    build_failed: dict[str, str] = field(default_factory=dict)
    validation_errors: list[str] = field(default_factory=list)
    runtime_errors: list[str] = field(default_factory=list)
    duration_seconds: float = 0.0

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _sha256_dir(dir_path: Path) -> str:
    """Stable sha256 over every file under dir_path (relative paths + bytes)."""
    h = hashlib.sha256()
    for f in sorted(dir_path.rglob('*')):
        if f.is_file():
            h.update(f.relative_to(dir_path).as_posix().encode())
            h.update(b'\0')
            h.update(f.read_bytes())
            h.update(b'\0')
    return h.hexdigest()


def _prepare_build_context(
    entry: CatalogEntry,
    repo_root: Path,
    *,
    build_context_root: Path,
    build_injections_root: Path,
) -> Path:
    """Materialize the per-entry build context. Returns its absolute path.

    Wipes any prior context dir first so removed files don't linger. Copies
    Dockerfile + siblings from `repo_root/<entry.build_from>`, then layers in
    optional injection blobs from `build_injections_root/<entry.name>/`.
    """
    if entry.build_from is None:
        raise ValueError(f'{entry.name}: built-locally requires build_from')

    src = (repo_root / entry.build_from).resolve()
    repo_resolved = repo_root.resolve()
    if not str(src).startswith(str(repo_resolved) + '/') and src != repo_resolved:
        raise ValueError(
            f'{entry.name}: build_from {entry.build_from} escapes repo root'
        )
    if not src.exists():
        raise FileNotFoundError(f'{entry.name}: build_from path {src} not found')

    ctx = build_context_root / entry.name
    if ctx.exists():
        shutil.rmtree(ctx)
    ctx.mkdir(parents=True)

    for f in src.iterdir():
        if f.is_file():
            shutil.copy2(f, ctx / f.name)
        elif f.is_dir():
            shutil.copytree(f, ctx / f.name)

    inj = build_injections_root / entry.name
    if inj.exists():
        for f in inj.iterdir():
            dst = ctx / f.name
            if f.is_file():
                shutil.copy2(f, dst)
            elif f.is_dir():
                if dst.exists():
                    shutil.rmtree(dst)
                shutil.copytree(f, dst)

    return ctx


def _build_image(
    entry: CatalogEntry,
    ctx: Path,
    *,
    docker_runner: DockerRunner,
    build_logs_dir: Path,
) -> tuple[bool, str]:
    """Run `docker build`. Returns (success, log_tail). log_tail is last 200 chars on failure."""
    build_logs_dir.mkdir(parents=True, exist_ok=True)
    tag = f'pockethands-mcp-{entry.name}:from-catalog'
    timestamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    log_path = build_logs_dir / f'{entry.name}-{timestamp}.log'

    result = docker_runner(
        ['docker', 'build', '-t', tag, '-f', str(ctx / 'Dockerfile'), str(ctx)],
        cwd=ctx,
        timeout=1800,
    )
    log_body = (result.stdout or '') + (result.stderr or '')
    log_path.write_text(log_body)

    if result.returncode == 0:
        return True, ''
    return False, log_body[-200:]


def reconcile(
    repo_catalog_dir: Path = REPO_CATALOG_DEFAULT,
    *,
    repo_root: Path | None = None,
    docker_runner: DockerRunner = real_docker_runner,
    generated_dir: Path = GENERATED_DIR,
    build_context_root: Path = BUILD_CONTEXT_ROOT,
    build_injections_root: Path = BUILD_INJECTIONS_ROOT,
    build_logs_dir: Path = BUILD_LOGS_DIR,
    hash_state_dir: Path = HASH_STATE_DIR,
) -> ReconcileReport:
    """One reconciliation pass. Returns a `ReconcileReport`.

    Steps:
      1. validate_catalog_dir(repo_catalog_dir)
      2. For each built-locally entry: prepare context, hash, rebuild if changed
      3. compose_generator.write(successful_entries) -> generated_dir/docker-compose.yml
      4. `docker compose up -d --remove-orphans`
      5. Record durations + return
    """
    started_at = time.monotonic()
    report = ReconcileReport()

    if repo_root is None:
        repo_root = repo_catalog_dir.parents[1] if len(repo_catalog_dir.parents) >= 2 else repo_catalog_dir.parent

    entries, errs = validate_catalog_dir(repo_catalog_dir)
    report.validation_errors = list(errs)
    enabled = [e for e in entries if not e.disabled]
    report.valid_entries = len(enabled)

    hash_state_dir.mkdir(parents=True, exist_ok=True)

    successful_entries: list[CatalogEntry] = []
    for entry in enabled:
        if entry.image != 'built-locally':
            successful_entries.append(entry)
            continue

        try:
            ctx = _prepare_build_context(
                entry,
                repo_root,
                build_context_root=build_context_root,
                build_injections_root=build_injections_root,
            )
        except (FileNotFoundError, ValueError) as e:
            report.build_failed[entry.name] = str(e)[-200:]
            continue

        hash_now = _sha256_dir(ctx)
        prior_hash_file = hash_state_dir / f'{entry.name}.sha256'
        prior_hash = prior_hash_file.read_text().strip() if prior_hash_file.exists() else None

        if prior_hash == hash_now:
            report.unchanged.append(entry.name)
            successful_entries.append(entry)
            continue

        ok, tail = _build_image(
            entry,
            ctx,
            docker_runner=docker_runner,
            build_logs_dir=build_logs_dir,
        )
        if ok:
            report.built.append(entry.name)
            prior_hash_file.write_text(hash_now)
            successful_entries.append(entry)
        else:
            report.build_failed[entry.name] = tail

    generated_dir.mkdir(parents=True, exist_ok=True)
    compose_path = generated_dir / 'docker-compose.yml'
    write_compose(successful_entries, target=compose_path)

    if successful_entries:
        up = docker_runner(
            [
                'docker', 'compose',
                '-f', str(compose_path),
                'up', '-d', '--remove-orphans',
            ],
            timeout=600,
        )
        if up.returncode == 0:
            report.started = [e.name for e in successful_entries]
        else:
            report.runtime_errors.append(
                f'docker compose up failed: {(up.stderr or up.stdout)[-200:]}'
            )

    report.duration_seconds = round(time.monotonic() - started_at, 3)
    return report


def current_status(
    *,
    docker_runner: DockerRunner = real_docker_runner,
    repo_catalog_dir: Path = REPO_CATALOG_DEFAULT,
) -> list[dict[str, Any]]:
    """Snapshot status — catalog ∪ `docker ps`. Used by T-AP-G4's GET endpoint."""
    entries, errs = validate_catalog_dir(repo_catalog_dir)
    by_service: dict[str, dict[str, Any]] = {}
    for e in entries:
        by_service[f'oh-mcp-{e.name}'] = {
            'name': e.name,
            'image': e.image,
            'port': e.port,
            'description': e.description,
            'status': 'stopped',
            'last_health': None,
            'errors': [],
            'disabled': e.disabled,
        }

    ps = docker_runner(
        ['docker', 'ps', '--format', '{{.Names}}|{{.Status}}'],
        timeout=15,
    )
    if ps.returncode == 0:
        for line in (ps.stdout or '').splitlines():
            parts = line.strip().split('|', 1)
            if len(parts) != 2:
                continue
            name, status = parts
            if name in by_service:
                by_service[name]['status'] = status

    out = list(by_service.values())
    if errs:
        out.append({'_catalog_errors': errs})
    return out
