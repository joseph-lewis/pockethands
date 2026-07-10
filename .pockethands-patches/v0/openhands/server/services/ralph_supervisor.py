"""Ralph supervisor — server-side process manager for autonomous Ralph loops.

This is the OpenHands-overlay equivalent of the Mac-side Ralph driver wiring
(PRD §5.4). One supervisor process (systemd-managed on WSL) owns 0..N
concurrent Ralph loops, one per project. The REST router
(`openhands/server/routes/ralph.py`, built separately in T-RP-J6) talks to the
supervisor over a Unix socket; the supervisor in turn shells out to the
vendored bash scripts (`ralph_init.sh`, `ralph_run.sh`, `report.sh`,
`ralph_stream.sh`).

Design invariants (PRD §5.4):

* The supervisor's knowledge of loop state is **purely file-derived**. It is
  reconstructed by scanning `projects/*/workspace/.ralph/state.json` and
  `queue.json`, so a supervisor crash/restart loses nothing — `refresh()`
  rebuilds the registry. (inotify is only an optional latency optimisation;
  this module does the portable poll-based scan so it is testable off-Linux.)
* The supervisor is NOT in the queue auto-advance code path — the bash scripts
  handle that autonomously (PRD §5.2.2). The supervisor only *observes* the
  new `.ralph/` appearing.
* `failed_to_start` (and the rest of the §5.4.1 list) are terminal: the
  supervisor MUST NOT respawn them. The list lives in
  `pockethands/ralph/halt_statuses.txt` so Python and bash cannot drift.
* Exactly one live `/stream` per project — a second concurrent stream raises
  `StreamBusyError` (the router maps it to HTTP 429).

All subprocess interaction is funnelled through two injectable hooks
(`command_runner`, `stream_factory`) so the dispatch logic is unit-testable
without WSL, tmux, or the bash scripts present.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import subprocess
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import AsyncIterator, Callable, Iterable, Optional, Sequence

# --------------------------------------------------------------------------
# Constants
# --------------------------------------------------------------------------

#: Embedded fallback for `pockethands/ralph/halt_statuses.txt`. A unit test
#: asserts this matches the file, so the two cannot silently drift. The
#: supervisor uses the file when present and this set otherwise (so it never
#: crashes just because the repo file is missing in a deploy).
_DEFAULT_HALT_STATUSES: frozenset[str] = frozenset(
    {
        'completed',
        'finished',
        'stopped',
        'killed',
        'paused_max_failures',
        'awaiting_human',
        'blocked',
        'paused_oracle_failures',
        'failed_to_start',
    }
)

#: Default location of the supervisor's Unix socket (PRD §5.4).
DEFAULT_SOCKET_PATH = '/run/ralph-supervisor.sock'

#: Default install dir of the vendored bash scripts on the WSL server.
DEFAULT_SCRIPTS_DIR = Path('/home/claude/openhands-ralph/bin')

#: Default root holding one subdir per project (PRD §4.2).
DEFAULT_PROJECTS_ROOT = Path('/home/claude/openhands-ralph/projects')

#: Smart-extension hang-watchdog defaults (PRD §7.5). Any subset of these may
#: be overridden per loop via `start_loop(hang_overrides=...)`.
HANG_DEFAULTS: dict[str, int] = {
    'hang_timeout_seconds': 1800,
    'hang_stall_seconds': 300,
    'hang_max_total_seconds': 5400,
    'hang_productive_window_seconds': 60,
    'hang_productive_grow_bytes': 1000,
    'hang_productive_extend_seconds': 1200,
    'hang_max_extensions': 3,
}

#: `/stream` query-param bounds (PRD §5.2 `GET /ralph/stream`).
STREAM_DURATION_BOUNDS = (30, 3600)
STREAM_INTERVAL_BOUNDS = (2, 10)
STREAM_LINES_BOUNDS = (20, 200)

#: Matches a `[hang-watchdog] ... extensions_used=K/M` line in runner.log.
_EXT_GRANTED_RE = re.compile(
    r'\[hang-watchdog\]\s+iter=(\d+)\s+extended\b.*extensions_used=(\d+)/(\d+)'
)

#: Iteration directory name, e.g. `iter-013`.
_ITER_DIR_RE = re.compile(r'^iter-(\d+)$')

_REPORT_TIMEOUT_SEC = 120
_INIT_TIMEOUT_SEC = 120
_RUN_SPAWN_TIMEOUT_SEC = 30


# --------------------------------------------------------------------------
# Exceptions
# --------------------------------------------------------------------------


class SupervisorError(Exception):
    """Base class for supervisor errors."""


class ProjectNotFoundError(SupervisorError):
    """No project workspace exists for the given id (router → HTTP 404)."""

    def __init__(self, project_id: str) -> None:
        super().__init__(f'no project workspace for project_id={project_id!r}')
        self.project_id = project_id


class StreamBusyError(SupervisorError):
    """A `/stream` is already open for this project (router → HTTP 429)."""

    def __init__(self, project_id: str) -> None:
        super().__init__(
            f'a stream is already active for project_id={project_id!r}'
        )
        self.project_id = project_id


class LoopConflictError(SupervisorError):
    """A loop is already running for this project (router → HTTP 409)."""

    def __init__(self, project_id: str, loop_id: str) -> None:
        super().__init__(
            f'a loop is already running for project_id={project_id!r}'
        )
        self.project_id = project_id
        self.loop_id = loop_id


# --------------------------------------------------------------------------
# Data types
# --------------------------------------------------------------------------


@dataclass
class CommandResult:
    """Minimal result shape returned by an injected `command_runner`."""

    returncode: int
    stdout: str = ''
    stderr: str = ''


@dataclass
class LoopState:
    """File-derived snapshot of a single project's Ralph loop (PRD §5.4)."""

    project_id: str
    workspace_dir: Path
    loop_id: Optional[str] = None
    pid: Optional[int] = None
    status: str = 'unknown'
    started_at: Optional[str] = None
    last_iter_at: Optional[str] = None
    iter_current: int = 0
    tracker_done: int = 0
    tracker_total: int = 0
    consecutive_failures: int = 0
    queue_pending_count: int = 0
    raw_state: dict = field(default_factory=dict)


def default_command_runner(argv: Sequence[str], cwd: Path, timeout: int) -> CommandResult:
    """Real `command_runner` — runs a bash script and captures output."""
    proc = subprocess.run(  # noqa: S603 - argv is built from trusted script paths
        list(argv),
        cwd=str(cwd),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return CommandResult(proc.returncode, proc.stdout, proc.stderr)


async def default_stream_factory(
    argv: Sequence[str], cwd: Path
) -> AsyncIterator[bytes]:
    """Real `stream_factory` — proxies a long-running script's stdout, line by line.

    Used by `open_stream` to shell out to `ralph_stream.sh --json-events`. The
    subprocess is SIGTERM'd when the consumer stops iterating (e.g. the SSE
    client disconnects) — see `_StreamHandle`.
    """
    proc = await asyncio.create_subprocess_exec(
        *argv,
        cwd=str(cwd),
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        assert proc.stdout is not None
        async for line in proc.stdout:
            yield line
    finally:
        if proc.returncode is None:
            proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), timeout=5)
            except asyncio.TimeoutError:  # pragma: no cover - defensive
                proc.kill()
                await proc.wait()


# --------------------------------------------------------------------------
# Halt-status loading
# --------------------------------------------------------------------------


def load_halt_statuses(path: Optional[Path]) -> frozenset[str]:
    """Load HALT-equivalent statuses from `halt_statuses.txt`.

    Falls back to `_DEFAULT_HALT_STATUSES` if `path` is None or missing, so the
    supervisor never crashes just because the shared file was not deployed.
    """
    if path is None or not Path(path).is_file():
        return _DEFAULT_HALT_STATUSES
    statuses: set[str] = set()
    for line in Path(path).read_text(encoding='utf-8').splitlines():
        line = line.split('#', 1)[0].strip()
        if line:
            statuses.add(line)
    return frozenset(statuses) if statuses else _DEFAULT_HALT_STATUSES


# --------------------------------------------------------------------------
# Stream handle
# --------------------------------------------------------------------------


class _StreamHandle:
    """Async iterator wrapping one `/stream` subprocess.

    The supervisor's per-project stream slot is reserved *synchronously* when
    `open_stream` constructs this handle, and released exactly once when the
    underlying iterator is exhausted or `aclose()` is called. This guarantees
    the 1-stream-per-project limit holds even before iteration starts.
    """

    def __init__(
        self,
        supervisor: 'RalphSupervisor',
        project_id: str,
        source: AsyncIterator[bytes],
    ) -> None:
        self._supervisor = supervisor
        self._project_id = project_id
        self._source = source
        self._released = False

    def __aiter__(self) -> '_StreamHandle':
        return self

    async def __anext__(self) -> bytes:
        try:
            return await self._source.__anext__()
        except StopAsyncIteration:
            self._release()
            raise

    async def aclose(self) -> None:
        """Stop the stream early (client disconnect) and free the slot."""
        close = getattr(self._source, 'aclose', None)
        if close is not None:
            await close()
        self._release()

    def _release(self) -> None:
        if not self._released:
            self._released = True
            self._supervisor._release_stream(self._project_id)

    async def __aenter__(self) -> '_StreamHandle':
        return self

    async def __aexit__(self, *exc: object) -> None:
        await self.aclose()


# --------------------------------------------------------------------------
# Supervisor
# --------------------------------------------------------------------------


class RalphSupervisor:
    """Manages 0..N concurrent server-side Ralph loops (PRD §5.4)."""

    def __init__(
        self,
        projects_root: Path = DEFAULT_PROJECTS_ROOT,
        *,
        scripts_dir: Path = DEFAULT_SCRIPTS_DIR,
        halt_statuses_path: Optional[Path] = None,
        socket_path: str = DEFAULT_SOCKET_PATH,
        command_runner: Optional[Callable[[Sequence[str], Path, int], CommandResult]] = None,
        stream_factory: Optional[Callable[[Sequence[str], Path], AsyncIterator[bytes]]] = None,
        clock: Callable[[], float] = time.time,
        users_root: 'str | Path | None' = None,
    ) -> None:
        self.projects_root = Path(projects_root)
        self.scripts_dir = Path(scripts_dir)
        self.socket_path = socket_path
        self.halt_statuses = load_halt_statuses(halt_statuses_path)
        self._command_runner = command_runner or default_command_runner
        self._stream_factory = stream_factory or default_stream_factory
        self._clock = clock
        #: Root of the per-user state tree (parent of every `<user_id>/`), used
        #: to read the caller's worker/oracle LlmProfile settings in `start_loop`.
        #: `None` lets `ralph_runner_profile` resolve it from `OPENHANDS_USERS_DIR`
        #: / `$HOME` (the deploy default); tests inject an isolated dir.
        self._users_root = users_root
        self.loops: dict[str, LoopState] = {}
        self._active_streams: set[str] = set()

    # -- paths -------------------------------------------------------------

    def _workspace(self, project_id: str) -> Path:
        return self.projects_root / project_id / 'workspace'

    def _ralph_dir(self, project_id: str) -> Path:
        return self._workspace(project_id) / '.ralph'

    def _require_workspace(self, project_id: str) -> Path:
        ws = self._workspace(project_id)
        if not ws.is_dir():
            raise ProjectNotFoundError(project_id)
        return ws

    def _ensure_workspace(self, project_id: str) -> Path:
        """Return the project workspace, auto-provisioning it if absent.

        The phone creates chats + docker sandboxes but never materializes a
        Ralph ``projects_root/<project_id>/workspace`` directory, so the first
        Autopilot launch (``/synthesize`` → ``start_loop``) used to 404 with
        "no project workspace" (Q-20260710T194500Z). This mirrors the
        ``_create_preflight_ralph_dir`` idiom: create the workspace on demand so
        a loop can always start. It is deliberately separate from
        ``_require_workspace`` (which stays strict) so read-only endpoints keep
        returning 404 for a genuinely-unknown project instead of silently
        materializing an empty tree.

        Provisioning is best-effort/defensive: any OS error is swallowed and the
        subsequent ``_require_workspace`` re-check raises the normal
        ``ProjectNotFoundError``, so this never introduces a new unhandled
        failure mode on the never-5xx ``/synthesize`` hot path.
        """
        ws = self._workspace(project_id)
        if not ws.is_dir():
            try:
                ws.mkdir(parents=True, exist_ok=True)
            except OSError:
                # Degrade gracefully — let _require_workspace surface the
                # standard ProjectNotFoundError rather than a raw OSError.
                pass
        return self._require_workspace(project_id)

    def _run_command(
        self,
        argv: Sequence[str],
        cwd: Path,
        timeout: int,
        env: Optional[dict[str, str]] = None,
    ) -> CommandResult:
        """Invoke the (possibly injected) `command_runner`, passing `env` only
        when there is one to pass.

        Test fixtures may inject simple 3-arg runners; calling them with a 4th
        arg would break them. So when `env` is falsy we call the legacy form;
        only the JWT-carrying openhands-conversation path passes `env=`.
        """
        if env:
            return self._command_runner(argv, cwd, timeout, env=env)
        return self._command_runner(argv, cwd, timeout)

    # -- halt-status logic -------------------------------------------------

    def is_terminal(self, status: Optional[str]) -> bool:
        """True if `status` is a HALT-equivalent (do-not-respawn) status."""
        return bool(status) and status in self.halt_statuses

    def is_respawnable(self, status: Optional[str]) -> bool:
        """True if a loop in `status` may be respawned when no live PID exists.

        Per PRD §5.4.1, this is the complement of the HALT list — `failed_to_start`
        is explicitly excluded from respawnable statuses.
        """
        return bool(status) and status not in self.halt_statuses

    # -- registry reconstruction (PRD §5.4 fixtures) -----------------------

    def refresh(self) -> dict[str, LoopState]:
        """Rebuild `self.loops` purely from on-disk `state.json` / `queue.json`.

        This is the crash-recovery path: the supervisor holds no durable
        in-memory state, so a restart simply re-scans the projects root.
        """
        loops: dict[str, LoopState] = {}
        if self.projects_root.is_dir():
            for project_dir in sorted(self.projects_root.iterdir()):
                if not project_dir.is_dir():
                    continue
                ws = project_dir / 'workspace'
                state_file = ws / '.ralph' / 'state.json'
                if not state_file.is_file():
                    continue
                loops[project_dir.name] = self._load_loop_state(
                    project_dir.name, ws
                )
        self.loops = loops
        return loops

    def _load_loop_state(self, project_id: str, workspace: Path) -> LoopState:
        state = _read_json(workspace / '.ralph' / 'state.json') or {}
        queue = _read_json(workspace / '.ralph' / 'queue.json') or {}
        entries = queue.get('entries', []) if isinstance(queue, dict) else []
        return LoopState(
            project_id=project_id,
            workspace_dir=workspace,
            loop_id=state.get('loop_id'),
            pid=state.get('last_pid'),
            status=state.get('status', 'unknown'),
            started_at=state.get('started_at'),
            last_iter_at=state.get('last_iter_at'),
            iter_current=int(state.get('current_iter', 0) or 0),
            tracker_done=int(state.get('completed_tasks', 0) or 0),
            tracker_total=int(state.get('total_tasks', 0) or 0),
            consecutive_failures=int(state.get('consecutive_failures', 0) or 0),
            queue_pending_count=sum(
                1 for e in entries if e.get('status', 'pending') == 'pending'
            ),
            raw_state=state,
        )

    # -- dispatch: status (with current_iter_* fields) ---------------------

    def get_status(self, project_id: str) -> dict:
        """`/status` payload, including the §5.2 `current_iter_*` fields.

        `current_iter_elapsed_sec` can legitimately exceed 1800s — the
        smart-extension watchdog (§7.5) lets productive iters run up to
        `hang_max_total_seconds`. Callers MUST NOT treat a large elapsed time
        as "stuck"; use `current_iter_extensions_used` as the productive
        signal instead.
        """
        workspace = self._require_workspace(project_id)
        ralph_dir = workspace / '.ralph'
        state = _read_json(ralph_dir / 'state.json') or {}
        config = _read_json(ralph_dir / 'config.json') or {}
        loop = self._load_loop_state(project_id, workspace)

        iter_fields = self._compute_current_iter_fields(ralph_dir, state, config)

        queue = _read_json(ralph_dir / 'queue.json') or {}
        entries = queue.get('entries', []) if isinstance(queue, dict) else []
        pending = sum(
            1 for e in entries if e.get('status', 'pending') == 'pending'
        )
        status = loop.status
        queue_halted = bool(pending) and self.is_terminal(status) and status not in (
            'completed',
            'finished',
        )

        payload = {
            'project_id': project_id,
            'loop_id': loop.loop_id,
            'status': status,
            'iter_current': loop.iter_current,
            'iter_total_done': int(state.get('total_iters_run', 0) or 0),
            'tracker_done': loop.tracker_done,
            'tracker_total': loop.tracker_total,
            'started_at': loop.started_at,
            'last_iter_at': loop.last_iter_at,
            'consecutive_failures': loop.consecutive_failures,
            'pid': loop.pid,
            'pid_alive': _pid_alive(loop.pid),
            'queue_pending_count': pending,
            'queue_halted': queue_halted,
            'queue_halt_reason': status if queue_halted else None,
            'last_error': state.get('last_error'),
            # Capability-probe PRD §4.3 / T2: the most recent ``RALPH_BLOCKED:``
            # marker the driver persists into state.json (T6), so the dashboard
            # shows the SPECIFIC pause reason ("context too long for cp/claude-…")
            # rather than a bare "paused". ``None`` until a block has occurred.
            'last_block_reason': state.get('last_block_reason'),
            # In-iter Oracle-Prime takeover counters (2026-06-10). The OH runner
            # (`ralph_runner_openhands.sh`) persists these into state.json each
            # time a semantic SPIRAL or PROGRESS-STALL detector escalates an
            # iteration to the Prime profile mid-run. They are the Autopilot
            # parity for Homer's GUI "Prime takeovers" panel: without surfacing
            # them here the app could never show "Prime stepped in N times".
            # Absent on loops that predate the runner change → default 0.
            'prime_takeovers_total': int(state.get('prime_takeovers_total', 0) or 0),
            'prime_takeovers_spiral': int(state.get('prime_takeovers_spiral', 0) or 0),
            'prime_takeovers_progress_stall': int(
                state.get('prime_takeovers_progress_stall', 0) or 0
            ),
        }
        payload.update(iter_fields)
        return payload

    def _compute_current_iter_fields(
        self, ralph_dir: Path, state: dict, config: dict
    ) -> dict:
        """Compute `current_iter_elapsed_sec` / `_extensions_used` / `_hang_budget_sec`."""
        hang = self._effective_hang_config(config)
        iter_n = int(state.get('current_iter', 0) or 0)

        elapsed: Optional[int] = None
        extensions = 0
        if iter_n > 0:
            iter_dir = ralph_dir / 'iterations' / f'iter-{iter_n:03d}'
            start_mtime = _iter_start_mtime(iter_dir)
            if start_mtime is not None:
                elapsed = max(0, int(self._clock() - start_mtime))
            extensions = _count_extensions(
                ralph_dir / 'iterations' / 'runner.log', iter_n
            )

        budget = min(
            hang['hang_timeout_seconds']
            + extensions * hang['hang_productive_extend_seconds'],
            hang['hang_max_total_seconds'],
        )
        return {
            'current_iter_elapsed_sec': elapsed,
            'current_iter_extensions_used': extensions,
            'current_iter_hang_budget_sec': budget,
        }

    @staticmethod
    def _effective_hang_config(config: dict) -> dict[str, int]:
        """Merge `loop.hang_*` overrides from config.json over the §7.5 defaults."""
        merged = dict(HANG_DEFAULTS)
        loop_cfg = config.get('loop', {}) if isinstance(config, dict) else {}
        for key in HANG_DEFAULTS:
            if key in loop_cfg:
                try:
                    merged[key] = int(loop_cfg[key])
                except (TypeError, ValueError):  # pragma: no cover - defensive
                    pass
        return merged

    # -- dispatch: report --------------------------------------------------

    def run_report(self, project_id: str, archive: Optional[str] = None) -> dict:
        """Run `report.sh --json` and return the parsed `/progress` payload.

        When `archive` is given, the report is generated against
        `.ralph-<archive>/` instead of `.ralph/` (the `/review` endpoint).
        """
        workspace = self._require_workspace(project_id)
        argv = self._build_report_argv(workspace, archive)
        result = self._command_runner(argv, workspace, _REPORT_TIMEOUT_SEC)
        if result.returncode != 0:
            raise SupervisorError(
                f'report.sh exited {result.returncode}: '
                f'{result.stderr.strip() or result.stdout.strip()}'
            )
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError as exc:
            raise SupervisorError(
                f'report.sh did not emit valid JSON: {exc}'
            ) from exc

    def _build_report_argv(
        self, workspace: Path, archive: Optional[str]
    ) -> list[str]:
        argv = [
            str(self.scripts_dir / 'report.sh'),
            '--json',
            '--project-root',
            str(workspace),
        ]
        if archive:
            argv += ['--ralph-dir', str(workspace / f'.ralph-{_slug(archive)}')]
        return argv

    # -- dispatch: stream --------------------------------------------------

    def open_stream(
        self,
        project_id: str,
        *,
        duration_sec: int = 1800,
        interval_sec: int = 3,
        lines: int = 80,
    ) -> _StreamHandle:
        """Open a `/stream` of `ralph_stream.sh --json-events` output.

        Enforces the 1-stream-per-project limit *synchronously*: a second call
        before the first handle is closed raises `StreamBusyError` (HTTP 429).
        """
        workspace = self._require_workspace(project_id)
        if project_id in self._active_streams:
            raise StreamBusyError(project_id)

        duration_sec = _clamp(duration_sec, *STREAM_DURATION_BOUNDS)
        interval_sec = _clamp(interval_sec, *STREAM_INTERVAL_BOUNDS)
        lines = _clamp(lines, *STREAM_LINES_BOUNDS)
        argv = [
            str(self.scripts_dir / 'ralph_stream.sh'),
            '--json-events',
            '--project-root',
            str(workspace),
            '--duration',
            str(duration_sec),
            '--interval',
            str(interval_sec),
            '--lines',
            str(lines),
        ]
        # Reserve the slot before constructing the iterator so concurrent
        # callers see the project as busy immediately.
        self._active_streams.add(project_id)
        try:
            source = self._stream_factory(argv, workspace)
        except Exception:
            self._active_streams.discard(project_id)
            raise
        return _StreamHandle(self, project_id, source)

    def _release_stream(self, project_id: str) -> None:
        self._active_streams.discard(project_id)

    # -- dispatch: start_loop ---------------------------------------------

    def start_loop(
        self,
        project_id: str,
        *,
        prd_markdown: str,
        prd_filename: str = 'ralph-prd.md',
        branch_suffix: Optional[str] = None,
        model_override: Optional[str] = None,
        oracle_model_override: Optional[str] = None,
        oracle_prime_model_override: Optional[str] = None,
        max_iter: Optional[int] = None,
        hang_overrides: Optional[dict[str, int]] = None,
        init_args: Optional[Sequence[str]] = None,
        runner_kind: Optional[str] = None,
        oh_jwt: Optional[str] = None,
        user_id: Optional[str] = None,
    ) -> dict:
        """Initialise and spawn a new Ralph loop for `project_id`.

        Steps: refuse if a loop is already live → write the PRD → run
        `ralph_init.sh` → fold any `hang_*` overrides into `.ralph/config.json`
        → spawn a detached `ralph_run.sh --unlimited`.

        `runner_kind` (POCKETHANDS_RALPH_MULTI_MODEL_RUNNER) selects the
        per-iter agent. Server/phone-launched loops DEFAULT to
        ``openhands-conversation`` — each iter is a user-turn into the user's
        own per-user OpenHands conversation, so the loop uses the user's model
        (their ``LlmProfile`` / "Default Ralph Wiggums Loop Model") and their
        per-user MCP set, fully JWT + docker-sandbox isolated. The caller passes
        ``runner_kind=None`` to accept that default, or an explicit kind to
        override (e.g. the operator's own ``claude-tmux`` dev loops).

        `oh_jwt` is the user's OpenHands JWT (v1 reuses the inbound 30-day
        token). It is injected into the spawned loop's environment as
        ``RALPH_OH_JWT`` so the openhands-conversation runner can authenticate.
        It is NEVER written to disk and NEVER logged. Required when the
        effective runner kind is ``openhands-conversation``.

        ``user_id`` (the JWT ``sub``) lets the supervisor read the caller's three
        per-user Ralph LlmProfile settings and plumb them into ``ralph_init.sh``
        (ORACLE_WORKER PRD §4.2 + ORACLE_PRIME PRD §4.5 / tracker T9): the WORKER
        profile via the existing ``--model-override`` (an explicit ``model_override``
        wins, else ``default_ralph_runner_profile``), the ORACLE profile via
        ``--oracle-model-override`` (explicit ``oracle_model_override`` wins, else
        ``default_ralph_oracle_profile``), and the ORACLE PRIME profile via the new
        ``--oracle-prime-model-override`` (explicit ``oracle_prime_model_override``
        wins, else ``default_ralph_oracle_prime_profile``). When the oracle or prime
        setting is ``null`` the corresponding flag is omitted — ``ralph_init.sh``
        then applies the fallback itself (oracle → worker → active for the oracle,
        prime → oracle → worker → active for prime per §4.5), so the wire stays
        honest. Reading settings is best-effort: any error (missing/corrupt file,
        malformed ``user_id``, unknown profile name) resolves to ``None`` and the
        loop still starts — an unknown profile falls back at loop start, it never
        crashes here (PRD §7.4).
        """
        workspace = self._ensure_workspace(project_id)

        effective_kind = runner_kind or 'openhands-conversation'
        if effective_kind == 'openhands-conversation' and not oh_jwt:
            raise SupervisorError(
                'runner_kind=openhands-conversation requires a user JWT '
                '(oh_jwt) to authenticate to OpenHands; none was supplied'
            )

        existing = _read_json(workspace / '.ralph' / 'state.json') or {}
        existing_status = existing.get('status')
        if existing_status and not self.is_terminal(existing_status):
            if _pid_alive(existing.get('last_pid')):
                raise LoopConflictError(
                    project_id, existing.get('loop_id') or 'unknown'
                )

        prd_path = workspace / _safe_basename(prd_filename)
        prd_path.write_text(prd_markdown, encoding='utf-8')

        (
            worker_profile,
            oracle_profile,
            prime_profile,
            worker_fallbacks,
        ) = self._resolve_ralph_profiles(
            user_id, model_override, oracle_model_override, oracle_prime_model_override
        )
        init_argv = self._build_init_argv(
            workspace,
            prd_path,
            branch_suffix,
            worker_profile,
            max_iter,
            init_args,
            effective_kind,
            oracle_profile,
            prime_profile,
            worker_fallbacks,
        )
        init_result = self._run_command(init_argv, workspace, _INIT_TIMEOUT_SEC)
        if init_result.returncode != 0:
            raise SupervisorError(
                f'ralph_init.sh exited {init_result.returncode}: '
                f'{init_result.stderr.strip() or init_result.stdout.strip()}'
            )

        if hang_overrides:
            self._apply_hang_overrides(
                workspace / '.ralph' / 'config.json', hang_overrides
            )

        # The JWT travels to the spawned loop via the environment only — never a
        # file, never a log line. ralph_run.sh reads runner.openhands.jwt_env
        # (default RALPH_OH_JWT) and folds it into the backgrounded loop's
        # env whitelist for the openhands-conversation runner.
        run_env: Optional[dict[str, str]] = None
        if effective_kind == 'openhands-conversation' and oh_jwt:
            run_env = {'RALPH_OH_JWT': oh_jwt}

        run_argv = self._build_run_argv(workspace)
        run_result = self._run_command(
            run_argv, workspace, _RUN_SPAWN_TIMEOUT_SEC, env=run_env
        )
        if run_result.returncode != 0:
            raise SupervisorError(
                f'ralph_run.sh exited {run_result.returncode}: '
                f'{run_result.stderr.strip() or run_result.stdout.strip()}'
            )

        self.refresh()
        return self.get_status(project_id)

    def _resolve_ralph_profiles(
        self,
        user_id: Optional[str],
        model_override: Optional[str],
        oracle_model_override: Optional[str],
        oracle_prime_model_override: Optional[str] = None,
    ) -> tuple[Optional[str], Optional[str], Optional[str], list[str]]:
        """Resolve the (worker, oracle, prime, worker_fallbacks) for ``ralph_init.sh``.

        The first three are the per-role PRIMARY LlmProfile names; the fourth is
        the WORKER fallback cascade (PER_ROLE_CASCADE Phase 2) — the ordered
        profile names the worker falls through to when its primary errors / can't
        tool-call. Resolved from the user's ``default_ralph_runner_fallback_profiles``
        (``[]`` when unset). Oracle/Prime fallback lists are persisted + projected
        on GET ``/settings`` but their runtime consumption is a fast-follow, so
        only the worker list is plumbed into the loop here.

        WORKER  = explicit ``model_override`` → the user's
                  ``default_ralph_runner_profile`` → ``None`` (init falls back to
                  the active profile).
        ORACLE  = explicit ``oracle_model_override`` → the user's
                  ``default_ralph_oracle_profile`` → ``None`` (``--oracle-model-
                  override`` is then omitted and ``ralph_init.sh`` applies the
                  §4.2 oracle→worker→active fallback itself; ``None`` means "same
                  as worker", never pre-resolved on the wire).
        PRIME   = explicit ``oracle_prime_model_override`` → the user's
                  ``default_ralph_oracle_prime_profile`` → ``None`` (``--oracle-
                  prime-model-override`` is then omitted and ``ralph_init.sh``
                  applies the §4.5 prime→oracle→worker→active fallback itself;
                  ``None`` means "same as oracle", never pre-resolved on the wire).

        Reading the per-user settings is best-effort: any error (missing/corrupt
        ``settings.json``, malformed ``user_id``, an unknown profile name) resolves
        to ``None`` so a settings problem can never block loop start — mirroring
        ``routes.ralph._default_ralph_runner_profile`` (PRD §7.4).
        """
        worker = model_override
        oracle = oracle_model_override
        prime = oracle_prime_model_override
        worker_fallbacks: list[str] = []
        if user_id:
            try:
                from openhands.app_server.ralph_runner_profile import (
                    read_user_default_profile,
                    read_user_oracle_prime_profile,
                    read_user_oracle_profile,
                    read_user_runner_fallback_profiles,
                )

                if worker is None:
                    worker = read_user_default_profile(
                        user_id, users_root=self._users_root
                    )
                if oracle is None:
                    oracle = read_user_oracle_profile(
                        user_id, users_root=self._users_root
                    )
                if prime is None:
                    prime = read_user_oracle_prime_profile(
                        user_id, users_root=self._users_root
                    )
                # PER_ROLE_CASCADE Phase 2 — read the worker fallback cascade.
                # Best-effort like the scalar reads: a settings problem yields []
                # ("no extra fallbacks") and never blocks loop start.
                worker_fallbacks = read_user_runner_fallback_profiles(
                    user_id, users_root=self._users_root
                )
            except Exception:  # pragma: no cover - defensive; never block start
                pass
        return worker, oracle, prime, worker_fallbacks

    def _build_init_argv(
        self,
        workspace: Path,
        prd_path: Path,
        branch_suffix: Optional[str],
        model_override: Optional[str],
        max_iter: Optional[int],
        init_args: Optional[Sequence[str]],
        runner_kind: Optional[str] = None,
        oracle_model_override: Optional[str] = None,
        oracle_prime_model_override: Optional[str] = None,
        worker_fallback_profiles: Optional[Sequence[str]] = None,
    ) -> list[str]:
        argv = [
            str(self.scripts_dir / 'ralph_init.sh'),
            '--project-root',
            str(workspace),
            '--prd',
            str(prd_path),
        ]
        if branch_suffix:
            argv += ['--branch-suffix', branch_suffix]
        if model_override:
            argv += ['--model-override', model_override]
        if oracle_model_override:
            argv += ['--oracle-model-override', oracle_model_override]
        if oracle_prime_model_override:
            argv += ['--oracle-prime-model-override', oracle_prime_model_override]
        # PER_ROLE_CASCADE Phase 2 — pass the worker fallback cascade as a single
        # comma-joined flag. Names are validated profile names (no commas); empty
        # list → flag omitted (today's behaviour). ralph_init.sh splits + stamps
        # them into runner.openhands.fallback_profiles.
        if worker_fallback_profiles:
            argv += [
                '--worker-fallback-profiles',
                ','.join(worker_fallback_profiles),
            ]
        if max_iter is not None:
            argv += ['--max-iter', str(int(max_iter))]
        if runner_kind:
            argv += ['--runner-kind', runner_kind]
        if init_args:
            argv += list(init_args)
        return argv

    def _build_run_argv(self, workspace: Path) -> list[str]:
        return [
            str(self.scripts_dir / 'ralph_run.sh'),
            '--project-root',
            str(workspace),
            '--unlimited',
        ]

    @staticmethod
    def _apply_hang_overrides(config_path: Path, overrides: dict[str, int]) -> dict:
        """Fold `hang_*` overrides into `config.json`'s `loop` section.

        Unknown keys are rejected so a typo can't silently no-op. The bash
        watchdog still owns the `effective_runner_total` math (§7.5) — the
        supervisor never computes timeouts itself.
        """
        unknown = set(overrides) - set(HANG_DEFAULTS)
        if unknown:
            raise ValueError(
                f'unknown hang override keys: {sorted(unknown)}; '
                f'valid keys: {sorted(HANG_DEFAULTS)}'
            )
        config = _read_json(config_path) or {}
        loop_cfg = config.setdefault('loop', {})
        for key, value in overrides.items():
            loop_cfg[key] = int(value)
        config_path.write_text(
            json.dumps(config, indent=2) + '\n', encoding='utf-8'
        )
        return config

    # -- dispatch: stop ----------------------------------------------------

    def stop_loop(self, project_id: str, *, graceful: bool = True) -> dict:
        """Stop a running loop.

        Graceful: drop the `.ralph/STOP` sentinel so the driver exits after the
        current iter. Forceful: SIGTERM the driver PID immediately.
        """
        workspace = self._require_workspace(project_id)
        ralph_dir = workspace / '.ralph'
        state = _read_json(ralph_dir / 'state.json') or {}
        pid = state.get('last_pid')

        if graceful:
            (ralph_dir / 'STOP').write_text(
                f'stop requested at {self._clock()}\n', encoding='utf-8'
            )
            method = 'stop_sentinel'
        else:
            method = 'sigterm'
            if _pid_alive(pid):
                try:
                    os.kill(int(pid), signal.SIGTERM)
                except (OSError, ValueError) as exc:  # pragma: no cover
                    raise SupervisorError(
                        f'could not signal pid {pid}: {exc}'
                    ) from exc
        return {'project_id': project_id, 'stopped_via': method, 'pid': pid}

    # -- Unix socket request dispatch -------------------------------------

    def handle_request(self, request: dict) -> dict:
        """Dispatch one non-streaming Unix-socket request → response dict.

        The router serialises a `{"op": ..., ...}` JSON object per line; this
        maps it onto a supervisor method and wraps the result/error. `/stream`
        is NOT handled here — it returns an async iterator and is proxied
        directly by the router.
        """
        op = request.get('op')
        try:
            if op == 'status':
                return _ok(self.get_status(request['project_id']))
            if op == 'report':
                return _ok(
                    self.run_report(
                        request['project_id'], request.get('archive')
                    )
                )
            if op == 'start':
                return _ok(
                    self.start_loop(
                        request['project_id'],
                        prd_markdown=request['prd_markdown'],
                        prd_filename=request.get('prd_filename', 'ralph-prd.md'),
                        branch_suffix=request.get('branch_suffix'),
                        model_override=request.get('model_override'),
                        oracle_model_override=request.get('oracle_model_override'),
                        oracle_prime_model_override=request.get(
                            'oracle_prime_model_override'
                        ),
                        max_iter=request.get('max_iter'),
                        hang_overrides=request.get('hang_overrides'),
                        init_args=request.get('init_args'),
                        runner_kind=request.get('runner_kind'),
                        oh_jwt=request.get('oh_jwt'),
                        user_id=request.get('user_id'),
                    )
                )
            if op == 'stop':
                return _ok(
                    self.stop_loop(
                        request['project_id'],
                        graceful=request.get('graceful', True),
                    )
                )
            if op == 'refresh':
                self.refresh()
                return _ok({'loops': sorted(self.loops)})
            return _err('bad_request', f'unknown op {op!r}')
        except ProjectNotFoundError as exc:
            return _err('not_found', str(exc))
        except LoopConflictError as exc:
            return _err('conflict', str(exc), loop_id=exc.loop_id)
        except StreamBusyError as exc:
            return _err('stream_busy', str(exc))
        except KeyError as exc:
            return _err('bad_request', f'missing field {exc}')
        except SupervisorError as exc:
            return _err('supervisor_error', str(exc))

    async def serve(self) -> asyncio.AbstractServer:
        """Bind the Unix socket and serve `handle_request` forever.

        The wire protocol is one JSON object per line in, one JSON object per
        line out. Streaming ops are not served here (see `handle_request`).
        """
        try:
            os.unlink(self.socket_path)
        except FileNotFoundError:
            pass

        async def _on_client(
            reader: asyncio.StreamReader, writer: asyncio.StreamWriter
        ) -> None:
            try:
                raw = await reader.readline()
                if not raw:
                    return
                try:
                    request = json.loads(raw)
                except json.JSONDecodeError as exc:
                    response = _err('bad_request', f'invalid json: {exc}')
                else:
                    response = self.handle_request(request)
                writer.write((json.dumps(response) + '\n').encode('utf-8'))
                await writer.drain()
            finally:
                writer.close()

        return await asyncio.start_unix_server(_on_client, path=self.socket_path)


# --------------------------------------------------------------------------
# Module-private helpers
# --------------------------------------------------------------------------


def _ok(data: dict) -> dict:
    return {'ok': True, 'data': data}


def _err(code: str, message: str, **extra: object) -> dict:
    return {'ok': False, 'error': {'code': code, 'message': message, **extra}}


def _read_json(path: Path) -> Optional[dict]:
    try:
        return json.loads(Path(path).read_text(encoding='utf-8'))
    except (FileNotFoundError, json.JSONDecodeError):
        return None


def _clamp(value: int, lo: int, hi: int) -> int:
    try:
        value = int(value)
    except (TypeError, ValueError):
        value = lo
    return max(lo, min(hi, value))


def _pid_alive(pid: object) -> bool:
    if pid in (None, 0, ''):
        return False
    try:
        os.kill(int(pid), 0)
    except (OSError, ValueError, TypeError):
        return False
    return True


def _iter_start_mtime(iter_dir: Path) -> Optional[float]:
    """Best-effort wall-clock start time of an iteration directory.

    `prompt.md` is written first when an iter starts, so its mtime is the
    closest proxy. Falls back to the iter dir's own mtime.
    """
    prompt = iter_dir / 'prompt.md'
    if prompt.is_file():
        return prompt.stat().st_mtime
    if iter_dir.is_dir():
        return iter_dir.stat().st_mtime
    return None


def _count_extensions(runner_log: Path, iter_n: int) -> int:
    """Highest `extensions_used` granted to iteration `iter_n` per runner.log."""
    try:
        text = runner_log.read_text(encoding='utf-8', errors='replace')
    except FileNotFoundError:
        return 0
    best = 0
    for line in text.splitlines():
        match = _EXT_GRANTED_RE.search(line)
        if match and int(match.group(1)) == iter_n:
            best = max(best, int(match.group(2)))
    return best


def _slug(value: str) -> str:
    """Lowercase, non-alnum → hyphen, trimmed, max 60 chars (PRD §5.2 add)."""
    slug = re.sub(r'[^a-z0-9]+', '-', value.lower()).strip('-')
    return slug[:60] or 'archive'


def _safe_basename(filename: str) -> str:
    """Reduce an arbitrary filename to a safe leaf basename (path-traversal guard)."""
    leaf = os.path.basename(filename.strip()) or 'ralph-prd.md'
    if leaf in ('.', '..'):
        return 'ralph-prd.md'
    return leaf


__all__ = [
    'RalphSupervisor',
    'LoopState',
    'CommandResult',
    'SupervisorError',
    'ProjectNotFoundError',
    'StreamBusyError',
    'LoopConflictError',
    'load_halt_statuses',
    'HANG_DEFAULTS',
    'DEFAULT_SOCKET_PATH',
    'DEFAULT_SCRIPTS_DIR',
    'DEFAULT_PROJECTS_ROOT',
]
