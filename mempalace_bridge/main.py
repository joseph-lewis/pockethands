"""Per-user MemPalace HTTP bridge — multiplexes one stdio MCP subprocess per
user, routed by ``X-User-Id`` header.

PRD references: ``.ralph/prd.md`` §4.2 lines 140-148.

Endpoints:

    GET  /health              liveness — no auth, no user header
    GET  /sessions            per-user session view, X-User-Id required
    POST /mcp                 raw JSON-RPC body forwarded to the user's subprocess
    POST /<tool_name>         mcpo-compatible per-tool route; body is the
                              tool's arguments object; response is the
                              unwrapped tool output (matches the live
                              ``oh-mcp-mempalace`` mcpo surface so OpenHands'
                              MCP client sees the same wire shape after the
                              CMD swap mcpo → uvicorn bridge). See
                              ``MEMPALACE_TOOL_NAMES`` for the route set.

Design summary (per PRD §4.2 + iter-020's stdio-orphan lesson):

    - One palace.db per user_safe_id at /data/mempalace/<safe-id>/palace.db.
    - First call lazily spawns ``python -m mempalace.mcp_server --palace=<path>``
      as a stdio subprocess; keeps it warm for 5 min idle, then terminates.
    - Per-user ``asyncio.Lock`` serialises same-user calls; different users
      run truly parallel.
    - PID registry persisted to ``<palace_root>/.sessions.json`` ONLY on
      spawn/reap/restore — never on every call (avoids O(N) disk write).
    - On restart, persisted PIDs are ORPHANS — their stdio pipes are gone the
      moment the parent process exited. ``restore_from_disk()`` SIGTERMs every
      adopted PID (with cmdline whitelist to defend against tampered JSON) and
      persists an empty registry; next call respawns fresh. This is the
      iter-020 lesson — see ``.ralph/guardrails.md`` block dated
      ``[2026-05-21 iter-020]``.

Deployment guard (security boundary): this bridge accepts ``X-User-Id`` as
identity WITHOUT authenticating the header itself. It MUST listen on
127.0.0.1 only, inside the OpenHands MCP container, behind the OpenHands MCP
client which strips any caller-supplied X-User-Id and injects the safe
session-derived value. Exposing this port outside the container == identity
spoofing. The README covers the deployment recipe.
"""
from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import os
import re
import signal
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Awaitable, Callable, Protocol

from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, Header, HTTPException, Request, status

logger = logging.getLogger("mempalace_bridge")


# user_safe_id rules — mirror windows_bridge/main.py (T-AP-E5 lesson). Reject
# `.`, `..`, empty string, anything with `/` or `\`; cap at 32 chars; leading
# char must be alphanumeric so the value cannot collide with a CLI option.
_USER_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}$")

# Subprocess invocation. Override-able via env vars for the Docker image.
_PALACE_ROOT = Path(os.environ.get("MEMPALACE_BRIDGE_PALACE_ROOT", "/data/mempalace"))
_SESSIONS_FILE_NAME = ".sessions.json"
_MCP_PYTHON = os.environ.get("MEMPALACE_BRIDGE_PYTHON", "python")
_MCP_MODULE = os.environ.get("MEMPALACE_BRIDGE_MODULE", "mempalace.mcp_server")
_MCP_CMDLINE_FINGERPRINT = _MCP_MODULE  # used by cmdline whitelist on adopt

# Tuning. Constructor-injectable on ``SessionManager`` so tests can pin values.
_DEFAULT_IDLE_TIMEOUT_SEC = 300        # 5 min — PRD §4.2 line 147
_DEFAULT_REAP_INTERVAL_SEC = 60        # PRD §4.2 line 147
_DEFAULT_CALL_RESPONSE_TIMEOUT_SEC = 30
_DEFAULT_SHUTDOWN_GRACE_SEC = 1.0


# Canonical MemPalace tool surface — matches the live ``oh-mcp-mempalace``
# container's mcpo OpenAPI paths (captured iter-23 via
# ``curl http://127.0.0.1:8765/openapi.json``). Order kept stable so the
# generated OpenAPI doc is diff-friendly. When MemPalace adds/removes a tool,
# update this list (the README documents the procedure).
MEMPALACE_TOOL_NAMES: tuple[str, ...] = (
    "mempalace_status",
    "mempalace_search",
    "mempalace_sync",
    "mempalace_list_wings",
    "mempalace_list_rooms",
    "mempalace_list_drawers",
    "mempalace_get_drawer",
    "mempalace_add_drawer",
    "mempalace_update_drawer",
    "mempalace_delete_drawer",
    "mempalace_check_duplicate",
    "mempalace_create_tunnel",
    "mempalace_delete_tunnel",
    "mempalace_find_tunnels",
    "mempalace_follow_tunnels",
    "mempalace_list_tunnels",
    "mempalace_diary_read",
    "mempalace_diary_write",
    "mempalace_get_taxonomy",
    "mempalace_get_aaak_spec",
    "mempalace_graph_stats",
    "mempalace_hook_settings",
    "mempalace_kg_add",
    "mempalace_kg_invalidate",
    "mempalace_kg_query",
    "mempalace_kg_stats",
    "mempalace_kg_timeline",
    "mempalace_memories_filed_away",
    "mempalace_reconnect",
    "mempalace_traverse",
)


def _is_safe_user_id(value: object) -> bool:
    """Reject anything that could traverse, collide with a CLI option, or
    smuggle a non-string. Matches windows_bridge's policy exactly."""
    if not isinstance(value, str):
        return False
    if value in ("", ".", ".."):
        return False
    if "/" in value or "\\" in value:
        return False
    return bool(_USER_SAFE_ID_RE.fullmatch(value))


# ---------------------------------------------------------------------------
# Process abstraction — keeps the real ``asyncio.subprocess.Process`` behind a
# narrow Protocol so tests inject a deterministic fake.
# ---------------------------------------------------------------------------

class ManagedProcess(Protocol):
    pid: int
    returncode: int | None

    async def write_line(self, data: bytes) -> None: ...
    async def read_line(self) -> bytes: ...
    def terminate(self) -> None: ...
    def kill(self) -> None: ...
    async def wait(self) -> int: ...
    def is_alive(self) -> bool: ...


class _AsyncSubprocess:
    """Thin adapter that turns ``asyncio.subprocess.Process`` into a
    ``ManagedProcess``. Production-only — tests substitute a fake."""

    def __init__(self, proc: asyncio.subprocess.Process) -> None:
        self._proc = proc
        if proc.stdin is None or proc.stdout is None:
            raise RuntimeError("subprocess spawned without stdin/stdout pipes")
        self._stdin = proc.stdin
        self._stdout = proc.stdout

    @property
    def pid(self) -> int:
        return self._proc.pid

    @property
    def returncode(self) -> int | None:
        return self._proc.returncode

    async def write_line(self, data: bytes) -> None:
        self._stdin.write(data)
        if not data.endswith(b"\n"):
            self._stdin.write(b"\n")
        await self._stdin.drain()

    async def read_line(self) -> bytes:
        line = await self._stdout.readline()
        if not line:  # EOF — child closed stdout
            raise EOFError("subprocess stdout EOF")
        return line

    def terminate(self) -> None:
        with contextlib.suppress(ProcessLookupError):
            self._proc.terminate()

    def kill(self) -> None:
        with contextlib.suppress(ProcessLookupError):
            self._proc.kill()

    async def wait(self) -> int:
        return await self._proc.wait()

    def is_alive(self) -> bool:
        return self._proc.returncode is None


class Spawner(Protocol):
    async def spawn(self, user_safe_id: str, palace_path: Path) -> ManagedProcess: ...


class _DefaultSpawner:
    """Spawns ``python -m mempalace.mcp_server --palace=<path>``."""

    async def spawn(self, user_safe_id: str, palace_path: Path) -> ManagedProcess:
        palace_path.parent.mkdir(parents=True, exist_ok=True)
        proc = await asyncio.create_subprocess_exec(
            _MCP_PYTHON, "-m", _MCP_MODULE, f"--palace={palace_path}",
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        return _AsyncSubprocess(proc)


class Prober(Protocol):
    """Inspects OS state for orphan-PID handling on restore. Linux-only in
    production (reads /proc); tests substitute an in-memory fake."""

    def is_alive(self, pid: int) -> bool: ...
    def cmdline(self, pid: int) -> list[str]: ...
    def terminate(self, pid: int) -> None: ...
    def kill(self, pid: int) -> None: ...


class _DefaultProber:
    """Reads ``/proc/<pid>/{cmdline,status}`` and uses ``os.kill``. Targets
    the Linux container; degrades to "not alive" on platforms without /proc."""

    _PROC = Path("/proc")

    def is_alive(self, pid: int) -> bool:
        try:
            os.kill(pid, 0)
        except (ProcessLookupError, PermissionError):
            return False
        except OSError:
            return False
        return True

    def cmdline(self, pid: int) -> list[str]:
        path = self._PROC / str(pid) / "cmdline"
        try:
            raw = path.read_bytes()
        except (FileNotFoundError, PermissionError, OSError):
            return []
        parts = [p for p in raw.split(b"\x00") if p]
        return [p.decode("utf-8", errors="replace") for p in parts]

    def terminate(self, pid: int) -> None:
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.kill(pid, signal.SIGTERM)

    def kill(self, pid: int) -> None:
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.kill(pid, signal.SIGKILL)


# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

@dataclass
class Session:
    user_safe_id: str
    palace_path: Path
    proc: ManagedProcess
    last_used: float


class SessionManager:
    """Owns per-user MCP subprocesses + the persisted PID registry.

    Threading model:
      - ``_registry_lock`` protects ``_sessions`` mutation. Held only for
        sub-second registry inspections/installs — NOT held during a
        subprocess spawn (slow op) or during call I/O.
      - ``_user_locks[user_safe_id]`` serialises same-user calls. Each
        lock outlives any one session, so an eviction+respawn cycle stays
        inside one critical region. Different users use different locks
        → true parallel.
    """

    def __init__(
        self,
        palace_root: Path,
        *,
        spawner: Spawner | None = None,
        prober: Prober | None = None,
        clock: Callable[[], float] | None = None,
        sleep: Callable[[float], Awaitable[None]] | None = None,
        idle_timeout_sec: float = _DEFAULT_IDLE_TIMEOUT_SEC,
        reap_interval_sec: float = _DEFAULT_REAP_INTERVAL_SEC,
        call_response_timeout_sec: float = _DEFAULT_CALL_RESPONSE_TIMEOUT_SEC,
        shutdown_grace_sec: float = _DEFAULT_SHUTDOWN_GRACE_SEC,
    ) -> None:
        self.palace_root = palace_root
        self._spawner = spawner or _DefaultSpawner()
        self._prober = prober or _DefaultProber()
        self._clock = clock or time.monotonic
        self._sleep = sleep or asyncio.sleep
        self.idle_timeout_sec = idle_timeout_sec
        self.reap_interval_sec = reap_interval_sec
        self.call_response_timeout_sec = call_response_timeout_sec
        self.shutdown_grace_sec = shutdown_grace_sec

        self._sessions: dict[str, Session] = {}
        # Per-user lock OUTLIVES sessions — same user's calls always serialise
        # even across an eviction/respawn cycle. Different users have different
        # locks → true parallel.
        self._user_locks: dict[str, asyncio.Lock] = {}
        self._registry_lock = asyncio.Lock()
        # Counts persistence-file writes — tests assert this only ticks on
        # spawn/reap/restore (NOT every call). Sentinel iter-020 medium #2.
        self._persist_writes = 0

    # ------------------------------------------------------------------
    # Persistence
    # ------------------------------------------------------------------

    @property
    def sessions_file(self) -> Path:
        return self.palace_root / _SESSIONS_FILE_NAME

    def _persist_locked(self) -> None:
        """Writes the registry snapshot. MUST be called under
        ``_registry_lock``. Caller drives WHEN — never on every call."""
        snapshot = [
            {
                "user_safe_id": s.user_safe_id,
                "pid": s.proc.pid,
                "palace_path": str(s.palace_path),
                "last_used": s.last_used,
            }
            for s in self._sessions.values()
        ]
        path = self.sessions_file
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(".json.tmp")
            tmp.write_text(json.dumps(snapshot, indent=2))
            os.replace(tmp, path)
            self._persist_writes += 1
        except OSError as exc:
            # Sentinel iter-020 medium #8: a persist failure must not crash a
            # successful call. Log and continue.
            logger.warning(
                "sessions_persist_failed path=%s error=%s",
                path, exc,
            )

    def _palace_path_for(self, user_safe_id: str) -> Path:
        return self.palace_root / user_safe_id / "palace.db"

    # ------------------------------------------------------------------
    # Spawn / get
    # ------------------------------------------------------------------

    async def get_or_spawn(self, user_safe_id: str) -> Session:
        """Returns a live session for ``user_safe_id``, spawning if missing
        or if the existing subprocess has died. Caller MUST hold the per-user
        lock from ``_get_user_lock`` — that serialises same-user spawn races.
        Different users race only on the brief ``_registry_lock`` critical
        regions below; the (potentially slow) subprocess spawn happens
        OUTSIDE any lock so an unrelated user's spawn does not block them."""
        # Fast path: live session under registry lock.
        async with self._registry_lock:
            session = self._sessions.get(user_safe_id)
            if session is not None and session.proc.is_alive():
                return session
            # Evict a dead session before respawning (iter-020 finding #5:
            # closed-stdout / crashed subprocess must not stay cached).
            if session is not None:
                logger.info(
                    "session_evicted_dead user=%s pid=%s rc=%s",
                    user_safe_id, session.proc.pid, session.proc.returncode,
                )
                self._sessions.pop(user_safe_id, None)

        # Slow path: spawn OUTSIDE the registry lock so other users' calls
        # aren't blocked by one user's subprocess startup latency.
        palace_path = self._palace_path_for(user_safe_id)
        try:
            proc = await self._spawner.spawn(user_safe_id, palace_path)
        except Exception as exc:
            logger.error(
                "session_spawn_failed user=%s palace=%s error=%s",
                user_safe_id, palace_path, exc,
            )
            raise
        now = self._clock()
        session = Session(
            user_safe_id=user_safe_id,
            palace_path=palace_path,
            proc=proc,
            last_used=now,
        )

        # Install under registry lock. Per-user lock held by caller means
        # there is no same-user racer; defensive re-check left in for
        # belt-and-braces (e.g. a future direct caller).
        async with self._registry_lock:
            existing = self._sessions.get(user_safe_id)
            if existing is not None and existing.proc.is_alive():
                logger.warning(
                    "session_spawn_race_lost user=%s discarding_pid=%s",
                    user_safe_id, proc.pid,
                )
                proc.terminate()
                return existing
            self._sessions[user_safe_id] = session
            logger.info(
                "session_spawned user=%s pid=%s palace=%s",
                user_safe_id, proc.pid, palace_path,
            )
            self._persist_locked()
        return session

    # ------------------------------------------------------------------
    # Call
    # ------------------------------------------------------------------

    async def _get_user_lock(self, user_safe_id: str) -> asyncio.Lock:
        async with self._registry_lock:
            lock = self._user_locks.get(user_safe_id)
            if lock is None:
                lock = asyncio.Lock()
                self._user_locks[user_safe_id] = lock
            return lock

    async def call(self, user_safe_id: str, payload: dict[str, Any]) -> dict[str, Any]:
        """Round-trip one JSON-RPC payload to the user's subprocess.

        Same-user calls are serialised via a per-user ``asyncio.Lock`` that
        outlives sessions, so eviction-and-respawn happens cleanly inside one
        critical region. On any I/O failure the session is evicted and an
        HTTPException is raised (iter-020 finding #5)."""
        user_lock = await self._get_user_lock(user_safe_id)
        async with user_lock:
            session = await self.get_or_spawn(user_safe_id)
            return await self._do_call(session, payload)

    async def _do_call(self, session: Session, payload: dict[str, Any]) -> dict[str, Any]:
        line = (json.dumps(payload) + "\n").encode("utf-8")
        try:
            await session.proc.write_line(line)
            raw = await asyncio.wait_for(
                session.proc.read_line(),
                timeout=self.call_response_timeout_sec,
            )
        except asyncio.TimeoutError:
            logger.error(
                "session_call_timeout user=%s pid=%s timeout=%.1fs",
                session.user_safe_id, session.proc.pid,
                self.call_response_timeout_sec,
            )
            await self._evict(session)
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail=f"mempalace subprocess timeout after "
                       f"{self.call_response_timeout_sec:.0f}s",
            )
        except (EOFError, BrokenPipeError, ConnectionResetError) as exc:
            logger.error(
                "session_call_io_error user=%s pid=%s error=%s",
                session.user_safe_id, session.proc.pid, exc,
            )
            await self._evict(session)
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"mempalace subprocess pipe closed: {exc}",
            )

        try:
            decoded = json.loads(raw.decode("utf-8"))
        except (json.JSONDecodeError, UnicodeDecodeError) as exc:
            logger.error(
                "session_call_bad_response user=%s pid=%s error=%s",
                session.user_safe_id, session.proc.pid, exc,
            )
            await self._evict(session)
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="mempalace subprocess returned non-JSON",
            )

        # Touch last_used in-memory ONLY — do NOT persist on every call
        # (Sentinel iter-020 finding #2). Reaper observes last_used; restart
        # always discards the registry anyway (orphan-PID rule).
        session.last_used = self._clock()
        return decoded

    async def _evict(self, session: Session) -> None:
        """Terminate + remove a session whose pipes are broken or unresponsive.
        Idempotent. Persists the resulting registry."""
        session.proc.terminate()
        try:
            await asyncio.wait_for(session.proc.wait(), timeout=self.shutdown_grace_sec)
        except asyncio.TimeoutError:
            session.proc.kill()
            with contextlib.suppress(asyncio.TimeoutError):
                await asyncio.wait_for(
                    session.proc.wait(),
                    timeout=self.shutdown_grace_sec,
                )
        async with self._registry_lock:
            current = self._sessions.get(session.user_safe_id)
            if current is session:
                self._sessions.pop(session.user_safe_id, None)
                self._persist_locked()

    # ------------------------------------------------------------------
    # Reaper
    # ------------------------------------------------------------------

    async def reap_idle_now(self) -> int:
        """Synchronous reap pass — terminates sessions idle past
        ``idle_timeout_sec``. Returns count reaped. Persists once at the
        end if anything changed."""
        now = self._clock()
        reaped: list[Session] = []
        async with self._registry_lock:
            for safe_id, session in list(self._sessions.items()):
                if now - session.last_used >= self.idle_timeout_sec:
                    reaped.append(session)
                    self._sessions.pop(safe_id, None)
            if reaped:
                self._persist_locked()

        for session in reaped:
            session.proc.terminate()
            try:
                await asyncio.wait_for(
                    session.proc.wait(),
                    timeout=self.shutdown_grace_sec,
                )
            except asyncio.TimeoutError:
                session.proc.kill()
                with contextlib.suppress(asyncio.TimeoutError):
                    await asyncio.wait_for(
                        session.proc.wait(),
                        timeout=self.shutdown_grace_sec,
                    )
            logger.info(
                "session_reaped_idle user=%s pid=%s idle_sec=%.1f",
                session.user_safe_id, session.proc.pid,
                now - session.last_used,
            )
        return len(reaped)

    async def run_reaper_forever(self) -> None:
        """Production wiring — loop sleeping ``reap_interval_sec`` between
        passes. Cancelled by FastAPI lifespan on shutdown. Exceptions inside
        a single pass are logged (not silently swallowed) and the loop
        continues — losing the reaper because of a transient error would
        leak subprocesses."""
        try:
            while True:
                await self._sleep(self.reap_interval_sec)
                try:
                    await self.reap_idle_now()
                except Exception as exc:
                    logger.warning(
                        "reaper_pass_failed error=%s — continuing", exc,
                    )
        except asyncio.CancelledError:
            pass

    # ------------------------------------------------------------------
    # Restore on startup — orphan-PID handling (iter-020 lesson)
    # ------------------------------------------------------------------

    def restore_from_disk(self) -> dict[str, int]:
        """Read the persisted PID registry, SIGTERM every adopted PID, then
        persist an empty registry. Returns counters for journal/audit.

        Why: a restarted bridge process cannot reattach to a child's
        stdin/stdout pipes from PID alone (Unix pipes are not recoverable
        across exec boundaries). Persisted PIDs are stdio-orphans; talking
        to them is structurally impossible. Adopting them would 503 the
        first call after restart (the iter-020 failure mode).

        Cmdline whitelist: defends against a tampered ``.sessions.json``
        being used to SIGTERM arbitrary PIDs (Sentinel iter-020 finding #7).
        Only PIDs whose ``/proc/<pid>/cmdline`` contains the MCP module
        token are terminated. Others are skipped + logged.
        """
        counters = {"adopted_terminated": 0, "dead": 0, "cmdline_mismatch": 0}
        path = self.sessions_file
        if not path.exists():
            return counters

        try:
            entries = json.loads(path.read_text())
        except (json.JSONDecodeError, OSError, UnicodeDecodeError) as exc:
            logger.warning(
                "sessions_restore_unreadable path=%s error=%s — discarding",
                path, exc,
            )
            entries = []

        if not isinstance(entries, list):
            entries = []

        for entry in entries:
            if not isinstance(entry, dict):
                continue
            pid = entry.get("pid")
            user = entry.get("user_safe_id")
            if not isinstance(pid, int) or pid <= 0:
                continue

            if not self._prober.is_alive(pid):
                counters["dead"] += 1
                logger.info(
                    "session_restore_skip_dead user=%s pid=%s", user, pid,
                )
                continue

            argv = self._prober.cmdline(pid)
            if not any(_MCP_CMDLINE_FINGERPRINT in arg for arg in argv):
                counters["cmdline_mismatch"] += 1
                logger.warning(
                    "session_restore_skip_cmdline_mismatch user=%s pid=%s "
                    "cmdline=%r — NOT terminating (tampered registry?)",
                    user, pid, argv,
                )
                continue

            self._prober.terminate(pid)
            counters["adopted_terminated"] += 1
            logger.info(
                "session_restore_orphan_terminated user=%s pid=%s",
                user, pid,
            )

        # Empty registry — next call will respawn fresh.
        self._sessions.clear()
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(".json.tmp")
            tmp.write_text(json.dumps([], indent=2))
            os.replace(tmp, path)
            self._persist_writes += 1
        except OSError as exc:
            logger.warning(
                "sessions_persist_failed path=%s error=%s", path, exc,
            )

        logger.info(
            "session_restore_complete adopted_terminated=%s dead=%s "
            "cmdline_mismatch=%s",
            counters["adopted_terminated"], counters["dead"],
            counters["cmdline_mismatch"],
        )
        return counters

    # ------------------------------------------------------------------
    # Shutdown
    # ------------------------------------------------------------------

    async def shutdown(self) -> None:
        """Best-effort terminate every live session on graceful shutdown.
        Final registry is wiped — restart will respawn."""
        async with self._registry_lock:
            sessions = list(self._sessions.values())
            self._sessions.clear()
            self._persist_locked()
        for session in sessions:
            session.proc.terminate()
            try:
                await asyncio.wait_for(
                    session.proc.wait(),
                    timeout=self.shutdown_grace_sec,
                )
            except asyncio.TimeoutError:
                session.proc.kill()

    # ------------------------------------------------------------------
    # Introspection (debug endpoint)
    # ------------------------------------------------------------------

    def snapshot(self) -> list[dict[str, Any]]:
        return [
            {
                "user_safe_id": s.user_safe_id,
                "pid": s.proc.pid,
                "palace_path": str(s.palace_path),
                "last_used": s.last_used,
                "alive": s.proc.is_alive(),
            }
            for s in self._sessions.values()
        ]

    def snapshot_user_ids(self) -> list[str]:
        return list(self._sessions.keys())

    @property
    def persist_writes(self) -> int:
        return self._persist_writes


# ---------------------------------------------------------------------------
# FastAPI app
# ---------------------------------------------------------------------------

def require_user_safe_id(
    x_user_id: str | None = Header(default=None, alias="X-User-Id"),
) -> str:
    """Pull + validate the ``X-User-Id`` header. Missing → 401 explicit
    refusal (per tracker exit criterion (e)). Malformed → 400."""
    if x_user_id is None or x_user_id == "":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="X-User-Id header required",
        )
    if not _is_safe_user_id(x_user_id):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="X-User-Id failed safety validation",
        )
    return x_user_id


def get_session_manager(request: Request) -> SessionManager:
    """FastAPI dependency — returns the app's ``SessionManager``. Tests can
    swap via ``app.dependency_overrides`` like windows_bridge does."""
    return request.app.state.session_manager


def _unwrap_mcpo_response(rpc_response: dict[str, Any]) -> Any:
    """Match mcpo's HTTP response shape.

    The MCP server returns ``{"jsonrpc":"2.0","id":N,"result":
    {"content":[{"type":"text","text":"<JSON>"}],...}}`` for a ``tools/call``.
    mcpo extracts ``result.content[0].text`` and JSON-parses it before
    returning — that becomes the HTTP response body. If parsing fails (the
    tool returned a non-JSON string), the raw text is returned instead so
    the caller still sees the tool output. Anything unexpected falls back
    to the full RPC envelope so caller-side debugging stays possible.
    """
    if not isinstance(rpc_response, dict):
        return rpc_response
    result = rpc_response.get("result")
    if not isinstance(result, dict):
        return rpc_response
    content = result.get("content")
    if isinstance(content, list) and content:
        first = content[0]
        if isinstance(first, dict) and first.get("type") == "text":
            text = first.get("text")
            if isinstance(text, str):
                try:
                    return json.loads(text)
                except json.JSONDecodeError:
                    return text
    return result


def create_app(manager: SessionManager | None = None) -> FastAPI:
    """Build the FastAPI app. ``manager`` lets callers (and tests) pin a
    pre-configured SessionManager; production passes ``None`` and uses the
    env-var-driven default."""
    if manager is None:
        manager = SessionManager(palace_root=_PALACE_ROOT)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        # Orphan-PID handling per iter-020 lesson — see SessionManager docstring.
        manager.restore_from_disk()
        # Start the periodic reaper. Without this, idle sessions never get
        # swept (PRD §4.2 line 147 — "reaper sweeps every 60s, kills idle
        # >5 min"). Cancelled below on shutdown.
        reaper_task = asyncio.create_task(manager.run_reaper_forever())
        try:
            yield
        finally:
            reaper_task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await reaper_task
            await manager.shutdown()

    app = FastAPI(
        title="mempalace-bridge",
        version="0.1.0",
        description="Per-user MemPalace MCP HTTP shim (PRD §4.2).",
        lifespan=lifespan,
    )
    app.state.session_manager = manager

    @app.get("/health")
    def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/sessions")
    def sessions(
        user_safe_id: str = Depends(require_user_safe_id),
        mgr: SessionManager = Depends(get_session_manager),
    ) -> dict[str, Any]:
        """Per-user session status. Requires ``X-User-Id`` and returns ONLY
        the calling user's own session (if any) — never cross-user
        metadata. The deployment guard is still the real trust boundary,
        but this endpoint follows the same identity-required contract as
        ``/mcp`` so it can't be used to enumerate other users' PIDs or
        palace paths."""
        own = [s for s in mgr.snapshot() if s["user_safe_id"] == user_safe_id]
        return {"sessions": own}

    @app.post("/mcp")
    async def mcp_call(
        payload: dict[str, Any],
        user_safe_id: str = Depends(require_user_safe_id),
        mgr: SessionManager = Depends(get_session_manager),
    ) -> dict[str, Any]:
        return await mgr.call(user_safe_id, payload)

    # mcpo-compatible per-tool routes (PRD §4.2 wire-shape gap; iter-23 oracle
    # authorization Q-20260521T154500Z). Each route forwards through the SAME
    # SessionManager.call() path as /mcp — identical per-user lock domain,
    # identical orphan-PID handling, identical X-User-Id contract. Only the
    # outward shape differs: clients POST the tool arguments object directly
    # and receive the unwrapped tool output (matches the mcpo surface OpenHands'
    # MCP client expects post-CMD-swap).
    def make_tool_handler(tool_name: str):
        async def handler(
            payload: dict[str, Any] | None = None,
            user_safe_id: str = Depends(require_user_safe_id),
            mgr: SessionManager = Depends(get_session_manager),
        ) -> Any:
            # Contract: the request body MUST be a JSON object (the tool's
            # arguments mapping) or absent. A scalar/array body is a client
            # bug — fail fast with 422 rather than silently invoke the tool
            # with empty arguments and hide the bug (Sentinel iter-23
            # medium finding mxrp5mheqtqivrh505wm0tn3).
            if payload is None:
                arguments: dict[str, Any] = {}
            elif isinstance(payload, dict):
                arguments = payload
            else:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=(
                        "Request body must be a JSON object "
                        "(the tool's arguments mapping) or absent."
                    ),
                )
            rpc_envelope = {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": tool_name, "arguments": arguments},
            }
            rpc_response = await mgr.call(user_safe_id, rpc_envelope)
            return _unwrap_mcpo_response(rpc_response)

        handler.__name__ = f"tool_{tool_name}"
        return handler

    for tool_name in MEMPALACE_TOOL_NAMES:
        app.add_api_route(
            f"/{tool_name}",
            make_tool_handler(tool_name),
            methods=["POST"],
            name=f"tool_{tool_name}",
            summary=tool_name.replace("_", " ").title(),
        )

    return app


# Module-level app for ``uvicorn mempalace_bridge.main:app``.
app = create_app()


__all__ = [
    "create_app",
    "app",
    "SessionManager",
    "Session",
    "ManagedProcess",
    "Spawner",
    "Prober",
    "require_user_safe_id",
    "get_session_manager",
    "MEMPALACE_TOOL_NAMES",
]
