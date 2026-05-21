"""Unit tests for ``mempalace_bridge.main``.

Covers tracker exit criteria (a)-(f) for T-AP2-RC3a-bridge and the iter-020
Sentinel findings (the HIGH stdio-orphan rule + the 9 medium follow-ons).
Subprocess and OS-level prober are both mocked — no real ``mempalace.mcp_server``
launch.
"""
from __future__ import annotations

import asyncio
import collections
import contextlib
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from mempalace_bridge import main as mb
from mempalace_bridge.main import (
    MEMPALACE_TOOL_NAMES,
    SessionManager,
    create_app,
    get_session_manager,
)


# ---------------------------------------------------------------------------
# Fakes
# ---------------------------------------------------------------------------

@dataclass
class FakeProcess:
    """In-memory ``ManagedProcess`` — fully controllable for tests."""
    pid: int
    user_safe_id: str
    palace_path: Path
    returncode: int | None = None
    writes: list[bytes] = field(default_factory=list)
    _responses: collections.deque[bytes | Exception] = field(
        default_factory=collections.deque,
    )
    _read_event: asyncio.Event = field(default_factory=asyncio.Event)
    terminate_called: bool = False
    kill_called: bool = False
    # If set, read_line() blocks forever (simulates a hung subprocess).
    hang_on_read: bool = False

    def queue_response(self, payload: dict[str, Any] | bytes | Exception) -> None:
        if isinstance(payload, Exception):
            self._responses.append(payload)
        elif isinstance(payload, bytes):
            self._responses.append(payload)
        else:
            self._responses.append((json.dumps(payload) + "\n").encode())
        self._read_event.set()

    async def write_line(self, data: bytes) -> None:
        self.writes.append(data)

    async def read_line(self) -> bytes:
        if self.hang_on_read:
            await asyncio.sleep(3600)  # forever — wait_for cancels
        # Wait until something is queued, even if it arrives after the await.
        while not self._responses:
            self._read_event.clear()
            await self._read_event.wait()
        item = self._responses.popleft()
        if isinstance(item, Exception):
            raise item
        return item

    def terminate(self) -> None:
        self.terminate_called = True
        if self.returncode is None:
            self.returncode = -15  # SIGTERM convention

    def kill(self) -> None:
        self.kill_called = True
        if self.returncode is None:
            self.returncode = -9

    async def wait(self) -> int:
        if self.returncode is None:
            self.returncode = 0
        return self.returncode

    def is_alive(self) -> bool:
        return self.returncode is None


class FakeSpawner:
    def __init__(self) -> None:
        self.spawn_calls: list[tuple[str, Path]] = []
        self._next_pid = 10000
        self.last_process: FakeProcess | None = None
        # Optional override hook for individual tests.
        self.on_spawn = None

    async def spawn(self, user_safe_id: str, palace_path: Path) -> FakeProcess:
        self.spawn_calls.append((user_safe_id, palace_path))
        self._next_pid += 1
        proc = FakeProcess(
            pid=self._next_pid,
            user_safe_id=user_safe_id,
            palace_path=palace_path,
        )
        if self.on_spawn is not None:
            self.on_spawn(proc)
        self.last_process = proc
        return proc


class FakeProber:
    """In-memory OS-state stand-in — tests pre-populate alive/cmdline state."""

    def __init__(self) -> None:
        self.alive_pids: set[int] = set()
        self.cmdlines: dict[int, list[str]] = {}
        self.terminated: list[int] = []
        self.killed: list[int] = []

    def is_alive(self, pid: int) -> bool:
        return pid in self.alive_pids

    def cmdline(self, pid: int) -> list[str]:
        return list(self.cmdlines.get(pid, []))

    def terminate(self, pid: int) -> None:
        self.terminated.append(pid)
        self.alive_pids.discard(pid)

    def kill(self, pid: int) -> None:
        self.killed.append(pid)
        self.alive_pids.discard(pid)


@dataclass
class FakeClock:
    now: float = 1000.0

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


# ---------------------------------------------------------------------------
# Manager fixture factory
# ---------------------------------------------------------------------------

def make_manager(
    tmp_path: Path,
    *,
    clock: FakeClock | None = None,
    idle_timeout_sec: float = 300.0,
    call_response_timeout_sec: float = 5.0,
) -> tuple[SessionManager, FakeSpawner, FakeProber, FakeClock]:
    spawner = FakeSpawner()
    prober = FakeProber()
    if clock is None:
        clock = FakeClock()
    mgr = SessionManager(
        palace_root=tmp_path,
        spawner=spawner,
        prober=prober,
        clock=clock,
        idle_timeout_sec=idle_timeout_sec,
        call_response_timeout_sec=call_response_timeout_sec,
        shutdown_grace_sec=0.05,
    )
    return mgr, spawner, prober, clock


def _ok(value: Any = "ok") -> dict[str, Any]:
    return {"jsonrpc": "2.0", "result": value, "id": 1}


# ---------------------------------------------------------------------------
# Exit criterion (a) — first-call spawn
# ---------------------------------------------------------------------------

def test_first_call_spawns_subprocess(tmp_path):
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        # Pre-queue the response BEFORE the call so the fake can answer.
        async def driver():
            # Spawn first by triggering the call, but fake spawner can't queue
            # the response until after spawn — so do it via on_spawn hook.
            spawner.on_spawn = lambda proc: proc.queue_response(_ok("first"))
            return await mgr.call("joseph-lewis", {"jsonrpc": "2.0", "method": "ping", "id": 1})

        return await driver()

    result = asyncio.run(go())
    assert result == _ok("first")
    assert len(spawner.spawn_calls) == 1
    assert spawner.spawn_calls[0][0] == "joseph-lewis"
    assert spawner.spawn_calls[0][1] == tmp_path / "joseph-lewis" / "palace.db"


# ---------------------------------------------------------------------------
# Exit criterion (b) — warm-call routing
# ---------------------------------------------------------------------------

def test_warm_call_reuses_subprocess(tmp_path):
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        spawner.on_spawn = lambda p: None
        # First call spawns.
        proc_holder = {}

        async def first():
            def hook(proc):
                proc.queue_response(_ok("one"))
                proc_holder["proc"] = proc
            spawner.on_spawn = hook
            return await mgr.call("joseph-lewis", {"id": 1})

        r1 = await first()
        assert r1 == _ok("one")

        # Second call: no new spawn — queue on the existing proc.
        proc_holder["proc"].queue_response(_ok("two"))
        r2 = await mgr.call("joseph-lewis", {"id": 2})
        assert r2 == _ok("two")
        return r1, r2

    asyncio.run(go())
    assert len(spawner.spawn_calls) == 1


# ---------------------------------------------------------------------------
# Exit criterion (c) — 5-min idle reap
# ---------------------------------------------------------------------------

def test_idle_reap_kills_subprocess_after_timeout(tmp_path):
    clock = FakeClock(now=0.0)
    mgr, spawner, _, _ = make_manager(
        tmp_path, clock=clock, idle_timeout_sec=300.0,
    )

    async def go():
        spawner.on_spawn = lambda p: p.queue_response(_ok())
        await mgr.call("joseph-lewis", {"id": 1})
        proc = spawner.last_process

        # Just before timeout — should not reap.
        clock.advance(299.0)
        reaped = await mgr.reap_idle_now()
        assert reaped == 0
        assert proc.is_alive()
        assert not proc.terminate_called

        # At/past timeout — reap.
        clock.advance(2.0)
        reaped = await mgr.reap_idle_now()
        assert reaped == 1
        assert proc.terminate_called
        assert not proc.is_alive()
        assert "joseph-lewis" not in mgr.snapshot_user_ids()

    asyncio.run(go())


# Expose a tiny helper on SessionManager for tests — added below to module.


# ---------------------------------------------------------------------------
# Exit criterion (d) — PID-file recovery on restart
#   PER iter-020 LESSON: live orphan PIDs MUST be killed; registry MUST be
#   emptied. Adoption is structurally impossible (stdio pipes are gone).
# ---------------------------------------------------------------------------

def test_restore_from_disk_kills_live_orphans_and_empties_registry(tmp_path):
    sessions_file = tmp_path / ".sessions.json"
    sessions_file.write_text(json.dumps([
        {"user_safe_id": "joseph-lewis", "pid": 4001, "palace_path": str(tmp_path / "joseph-lewis/palace.db"), "last_used": 0.0},
        {"user_safe_id": "brother", "pid": 4002, "palace_path": str(tmp_path / "brother/palace.db"), "last_used": 0.0},
    ]))

    mgr, _, prober, _ = make_manager(tmp_path)
    prober.alive_pids = {4001, 4002}
    prober.cmdlines = {
        4001: ["python", "-m", "mempalace.mcp_server", "--palace=/data/mempalace/joseph-lewis/palace.db"],
        4002: ["python", "-m", "mempalace.mcp_server", "--palace=/data/mempalace/brother/palace.db"],
    }

    counters = mgr.restore_from_disk()
    assert counters == {"adopted_terminated": 2, "dead": 0, "cmdline_mismatch": 0}
    assert sorted(prober.terminated) == [4001, 4002]
    # Registry now empty on disk.
    persisted = json.loads(sessions_file.read_text())
    assert persisted == []
    # In-memory sessions empty too — next call will respawn.
    assert mgr.snapshot() == []


def test_restore_from_disk_skips_dead_pids(tmp_path):
    sessions_file = tmp_path / ".sessions.json"
    sessions_file.write_text(json.dumps([
        {"user_safe_id": "joseph-lewis", "pid": 9999, "palace_path": str(tmp_path / "joseph-lewis/palace.db"), "last_used": 0.0},
    ]))

    mgr, _, prober, _ = make_manager(tmp_path)
    prober.alive_pids = set()  # PID 9999 is dead.

    counters = mgr.restore_from_disk()
    assert counters == {"adopted_terminated": 0, "dead": 1, "cmdline_mismatch": 0}
    assert prober.terminated == []
    assert json.loads(sessions_file.read_text()) == []


def test_restore_from_disk_skips_pids_with_wrong_cmdline(tmp_path):
    """Sentinel iter-020 finding #7: a tampered .sessions.json must not be a
    weapon for SIGTERM'ing arbitrary PIDs. Cmdline whitelist enforces."""
    sessions_file = tmp_path / ".sessions.json"
    sessions_file.write_text(json.dumps([
        {"user_safe_id": "joseph-lewis", "pid": 1, "palace_path": str(tmp_path / "joseph-lewis/palace.db"), "last_used": 0.0},
    ]))

    mgr, _, prober, _ = make_manager(tmp_path)
    prober.alive_pids = {1}
    prober.cmdlines = {1: ["/sbin/init"]}  # NOT mempalace.mcp_server

    counters = mgr.restore_from_disk()
    assert counters == {"adopted_terminated": 0, "dead": 0, "cmdline_mismatch": 1}
    assert prober.terminated == []
    assert json.loads(sessions_file.read_text()) == []


def test_restore_from_disk_handles_missing_file(tmp_path):
    mgr, _, _, _ = make_manager(tmp_path)
    counters = mgr.restore_from_disk()
    assert counters == {"adopted_terminated": 0, "dead": 0, "cmdline_mismatch": 0}


def test_restore_from_disk_handles_corrupt_file(tmp_path):
    sessions_file = tmp_path / ".sessions.json"
    sessions_file.write_text("not json {{{")
    mgr, _, _, _ = make_manager(tmp_path)
    counters = mgr.restore_from_disk()
    assert counters == {"adopted_terminated": 0, "dead": 0, "cmdline_mismatch": 0}
    # Empty registry persisted.
    assert json.loads(sessions_file.read_text()) == []


# ---------------------------------------------------------------------------
# Exit criterion (e) — header-missing → 401 explicit refusal
# ---------------------------------------------------------------------------

def test_missing_x_user_id_header_returns_401(tmp_path):
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.post("/mcp", json={"id": 1})
        assert r.status_code == 401
        assert "X-User-Id" in r.json()["detail"]
        # No spawn happened.
        assert spawner.spawn_calls == []


# ---------------------------------------------------------------------------
# Exit criterion (f) — adversarial user_safe_id → 400
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("bad", [
    ".",
    "..",
    "../escape",
    "/abs-path",
    "back\\slash",
    "x" * 33,
    "-leading-dash",
    "has space",
    "weird?char",
    "with+plus",
    "with.dot",
    "with@sign",
])
def test_adversarial_user_safe_id_returns_400(tmp_path, bad):
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.post("/mcp", headers={"X-User-Id": bad}, json={"id": 1})
        assert r.status_code == 400, f"value {bad!r} should have been rejected"
        assert spawner.spawn_calls == []


def test_empty_x_user_id_returns_401(tmp_path):
    """Empty header is treated the same as missing — 401 per criterion (e)."""
    mgr, _, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.post("/mcp", headers={"X-User-Id": ""}, json={"id": 1})
        assert r.status_code == 401


# ---------------------------------------------------------------------------
# Sentinel iter-020 medium findings — concurrency
# ---------------------------------------------------------------------------

def test_different_users_run_in_parallel(tmp_path):
    """Different users have different per-user locks → no cross-user blocking."""
    mgr, spawner, _, _ = make_manager(tmp_path)

    barrier = asyncio.Event()
    results = []

    async def go():
        # Both processes will read only after barrier is set — proves both
        # calls are in-flight concurrently, not serialised on a global lock.
        def on_spawn(proc: FakeProcess) -> None:
            async def deferred_queue(p=proc):
                await barrier.wait()
                p.queue_response(_ok(p.user_safe_id))
            asyncio.create_task(deferred_queue())

        spawner.on_spawn = on_spawn

        async def call_for(user: str) -> None:
            results.append((user, await mgr.call(user, {"id": 1})))

        t1 = asyncio.create_task(call_for("joseph-lewis"))
        t2 = asyncio.create_task(call_for("brother"))
        # Give both tasks time to spawn + write + park on read.
        await asyncio.sleep(0.05)
        # Now release both — if joseph blocked brother, only one would have
        # spawned by now.
        assert len(spawner.spawn_calls) == 2
        barrier.set()
        await asyncio.gather(t1, t2)

    asyncio.run(go())
    users_seen = sorted(u for u, _ in results)
    assert users_seen == ["brother", "joseph-lewis"]


def test_same_user_calls_are_serialised(tmp_path):
    """Same user calls go through the same per-user lock — observable as
    strict ordering of writes."""
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        # First call drives the spawn.
        def first_hook(p):
            p.queue_response(_ok("a"))
        spawner.on_spawn = first_hook

        # Start two calls concurrently for the same user.
        async def call(payload):
            return await mgr.call("joseph-lewis", payload)

        t1 = asyncio.create_task(call({"id": 1, "tag": "a"}))
        # Make sure t1 starts and queues its response before t2 races in.
        await asyncio.sleep(0.01)
        # Queue t2's response on the same (existing) proc.
        spawner.last_process.queue_response(_ok("b"))
        t2 = asyncio.create_task(call({"id": 2, "tag": "b"}))

        r1, r2 = await asyncio.gather(t1, t2)
        assert r1 == _ok("a")
        assert r2 == _ok("b")

        # Writes observed on the subprocess in submission order — proof of
        # serialisation. (If they raced, write order could flip.)
        proc = spawner.last_process
        write_tags = []
        for raw in proc.writes:
            decoded = json.loads(raw.decode())
            write_tags.append(decoded["tag"])
        assert write_tags == ["a", "b"]

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-020 medium #5: closed-stdout must evict and respawn
# ---------------------------------------------------------------------------

def test_closed_stdout_evicts_and_respawns(tmp_path):
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        # First spawn: stdout closes immediately on first read.
        def first_hook(p: FakeProcess) -> None:
            p.queue_response(EOFError("stdout EOF"))
        spawner.on_spawn = first_hook

        with pytest.raises(Exception) as exc_info:
            await mgr.call("joseph-lewis", {"id": 1})
        assert exc_info.value.status_code == 502  # type: ignore[attr-defined]

        # Old process was terminated.
        first_proc = spawner.spawn_calls[0]
        assert first_proc[0] == "joseph-lewis"
        assert len(spawner.spawn_calls) == 1
        old = spawner.last_process
        assert old.terminate_called

        # Next call respawns fresh.
        def second_hook(p):
            p.queue_response(_ok("recovered"))
        spawner.on_spawn = second_hook

        r = await mgr.call("joseph-lewis", {"id": 2})
        assert r == _ok("recovered")
        assert len(spawner.spawn_calls) == 2

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-020 medium #2: persist only on spawn / reap / restore, NOT on
# every call (avoids O(N) disk writes).
# ---------------------------------------------------------------------------

def test_persist_only_on_lifecycle_events_not_every_call(tmp_path):
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        # Spawn once.
        def hook(p):
            p.queue_response(_ok())
        spawner.on_spawn = hook
        await mgr.call("joseph-lewis", {"id": 1})
        spawn_writes = mgr.persist_writes
        assert spawn_writes >= 1

        # Many subsequent calls — no extra persist writes.
        for i in range(10):
            spawner.last_process.queue_response(_ok(i))
            await mgr.call("joseph-lewis", {"id": i})
        assert mgr.persist_writes == spawn_writes, (
            "persist_writes ticked during a call — call() must not write disk"
        )

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-020 medium #8: persist failure must NOT crash a successful
# call.
# ---------------------------------------------------------------------------

def test_persist_failure_doesnt_break_call(tmp_path, caplog):
    """Iter-020 finding #8: a successful subprocess call must not 500 because
    the .sessions.json write failed. The persist error is logged + swallowed."""
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def go():
        # Stage 1 — first call spawns + persists cleanly.
        spawner.on_spawn = lambda p: p.queue_response(_ok("first"))
        r1 = await mgr.call("joseph-lewis", {"id": 1})
        assert r1 == _ok("first")
        baseline_writes = mgr.persist_writes
        assert baseline_writes >= 1

        # Stage 2 — make the sessions dir un-writable so any future persist
        # raises OSError. We trigger one via reap (advancing the clock).
        sessions_dir = mgr.sessions_file.parent
        sessions_dir.chmod(0o500)
        try:
            # Reap: idle_timeout default = 300s; we set the FakeClock's now
            # forward enough to trigger one. We don't have a clock here, so
            # instead test the swallow path directly by forcing OSError into
            # _persist_locked via a corrupt tmp path.
            #
            # Simpler: assert calling _persist_locked under the locked dir
            # logs + returns without raising.
            with caplog.at_level("WARNING", logger="mempalace_bridge"):
                # Already holds no registry lock at this point — call the
                # synchronous helper directly.
                mgr._persist_locked()
            # Persist counter did NOT advance (the write failed).
            assert mgr.persist_writes == baseline_writes
            # And the warning was logged.
            assert any(
                "sessions_persist_failed" in rec.message
                for rec in caplog.records
            )
        finally:
            sessions_dir.chmod(0o700)

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-020 medium #9: call_response_timeout_sec is constructor-
# injectable.
# ---------------------------------------------------------------------------

def test_call_response_timeout_is_constructor_injectable(tmp_path):
    mgr, spawner, _, _ = make_manager(
        tmp_path, call_response_timeout_sec=0.05,
    )

    async def go():
        # Spawn a process that hangs on read.
        def hook(p: FakeProcess):
            p.hang_on_read = True
        spawner.on_spawn = hook

        with pytest.raises(Exception) as exc_info:
            await mgr.call("joseph-lewis", {"id": 1})
        assert exc_info.value.status_code == 504  # type: ignore[attr-defined]
        # Hung session was evicted.
        assert spawner.last_process.terminate_called
        assert mgr.snapshot() == []

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Smoke: /health requires no header.
# ---------------------------------------------------------------------------

def test_health_endpoint_no_auth(tmp_path):
    mgr, _, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.get("/health")
        assert r.status_code == 200
        assert r.json() == {"status": "ok"}


# ---------------------------------------------------------------------------
# Smoke: /sessions debug surface returns a list.
# ---------------------------------------------------------------------------

def test_sessions_endpoint_requires_user_id(tmp_path):
    """/sessions must require the same X-User-Id contract as /mcp so it
    can't leak cross-user PIDs and palace paths (Sentinel iter-021 fix)."""
    mgr, _, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.get("/sessions")
        assert r.status_code == 401


def test_sessions_endpoint_filters_to_caller_only(tmp_path):
    """Caller must see ONLY their own session, never other users'."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)

    with TestClient(app) as client:
        spawner.on_spawn = lambda p: p.queue_response(_ok())
        # Spawn two users.
        asyncio.run(mgr.call("joseph-lewis", {"id": 1}))
        spawner.on_spawn = lambda p: p.queue_response(_ok())
        asyncio.run(mgr.call("brother", {"id": 2}))

        # Joseph sees ONLY joseph.
        r = client.get("/sessions", headers={"X-User-Id": "joseph-lewis"})
        assert r.status_code == 200
        body = r.json()
        assert len(body["sessions"]) == 1
        assert body["sessions"][0]["user_safe_id"] == "joseph-lewis"

        # Brother sees ONLY brother.
        r = client.get("/sessions", headers={"X-User-Id": "brother"})
        assert r.status_code == 200
        body = r.json()
        assert len(body["sessions"]) == 1
        assert body["sessions"][0]["user_safe_id"] == "brother"


def test_sessions_endpoint_empty_on_fresh_start(tmp_path):
    mgr, _, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.get("/sessions", headers={"X-User-Id": "joseph-lewis"})
        assert r.status_code == 200
        assert r.json() == {"sessions": []}


# ---------------------------------------------------------------------------
# Sentinel iter-021 HIGH fix: reaper actually starts in the FastAPI lifespan.
# ---------------------------------------------------------------------------

def test_reaper_task_started_by_lifespan(tmp_path, monkeypatch):
    """Without this, idle subprocesses leak forever in production. The HIGH
    finding from iter-021 Sentinel run p0exf047m2coqn5vki2gmeom."""
    mgr, _, _, _ = make_manager(tmp_path)

    started = asyncio.Event()
    original = mgr.run_reaper_forever

    async def tracking_reaper(self_arg=None):
        started.set()
        # Don't actually loop — just signal we were called.
        return

    # Replace the bound method to set an event when invoked.
    async def replacement():
        started.set()
        try:
            # Park forever — lifespan will cancel us.
            await asyncio.sleep(3600)
        except asyncio.CancelledError:
            return

    monkeypatch.setattr(mgr, "run_reaper_forever", replacement)
    app = create_app(manager=mgr)

    with TestClient(app):
        # TestClient runs the lifespan in its event loop; by the time the
        # context manager has entered, startup has run and create_task
        # should have scheduled the reaper.
        assert started.is_set(), (
            "lifespan must schedule manager.run_reaper_forever() as a task"
        )


# ---------------------------------------------------------------------------
# Sentinel iter-021 medium fix: spawn happens OUTSIDE the registry lock.
# ---------------------------------------------------------------------------

def test_spawn_does_not_block_other_users_on_registry_lock(tmp_path):
    """A slow spawn for user A must not block user B's get_or_spawn from
    making progress. We prove this by holding A's spawn until B has finished
    its own spawn-and-call cycle."""
    mgr, spawner, _, _ = make_manager(tmp_path)

    release_a = asyncio.Event()
    b_finished = asyncio.Event()

    async def go():
        async def slow_spawn_for_a(orig_spawn, user, palace):
            if user == "alpha":
                await release_a.wait()
            return await orig_spawn(user, palace)

        original_spawn = spawner.spawn

        async def wrapped(user, palace):
            return await slow_spawn_for_a(original_spawn, user, palace)

        spawner.spawn = wrapped
        spawner.on_spawn = lambda p: p.queue_response(_ok(p.user_safe_id))

        async def call_alpha():
            return await mgr.call("alpha", {"id": 1})

        async def call_bravo():
            try:
                r = await mgr.call("bravo", {"id": 2})
                return r
            finally:
                b_finished.set()

        t_alpha = asyncio.create_task(call_alpha())
        # Give alpha a tick to enter spawn.
        await asyncio.sleep(0.02)
        t_bravo = asyncio.create_task(call_bravo())

        # Bravo MUST finish without releasing alpha.
        await asyncio.wait_for(b_finished.wait(), timeout=1.0)
        # Now release alpha and confirm it completes too.
        release_a.set()
        await asyncio.gather(t_alpha, t_bravo)

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-021 medium fix: spawn failure produces a structured error log.
# ---------------------------------------------------------------------------

def test_spawn_failure_logs_session_spawn_failed(tmp_path, caplog):
    mgr, spawner, _, _ = make_manager(tmp_path)

    async def boom(*a, **kw):
        raise RuntimeError("simulated spawn fail")
    spawner.spawn = boom

    async def go():
        with caplog.at_level("ERROR", logger="mempalace_bridge"):
            with pytest.raises(RuntimeError):
                await mgr.call("joseph-lewis", {"id": 1})
        assert any(
            "session_spawn_failed" in rec.message for rec in caplog.records
        )

    asyncio.run(go())


# ---------------------------------------------------------------------------
# Sentinel iter-021 low fix: reaper-pass failures logged not silently swallowed.
# ---------------------------------------------------------------------------

def test_reaper_pass_failure_logged_loop_continues(tmp_path, caplog):
    mgr, _, _, _ = make_manager(tmp_path)

    call_count = {"n": 0}

    async def flaky_reap():
        call_count["n"] += 1
        if call_count["n"] == 1:
            raise RuntimeError("simulated reap fail")
        # 2nd pass succeeds — used as the "loop continued" signal.
        return 0

    mgr.reap_idle_now = flaky_reap  # type: ignore[assignment]

    # Make sleeps instant.
    async def instant_sleep(_sec):
        # Yield control so the cancellation can take effect after we've
        # observed two passes.
        await asyncio.sleep(0)
    mgr._sleep = instant_sleep  # type: ignore[assignment]

    async def go():
        with caplog.at_level("WARNING", logger="mempalace_bridge"):
            task = asyncio.create_task(mgr.run_reaper_forever())
            # Let the loop run a few passes.
            for _ in range(5):
                await asyncio.sleep(0)
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task

        assert call_count["n"] >= 2, "loop should have continued past the failure"
        assert any(
            "reaper_pass_failed" in rec.message for rec in caplog.records
        ), "reaper-pass failure must be logged"

    asyncio.run(go())


# ---------------------------------------------------------------------------
# T-AP2-RC3a-bridge-openapi — mcpo-compatible per-tool routes
# (oracle Q-20260521T154500Z, iter-23). Each route accepts ``POST /<tool>``
# with the tool's arguments object as the JSON body and ``X-User-Id`` header,
# wraps it in a JSON-RPC ``tools/call`` envelope, forwards through the
# existing SessionManager.call() path, and unwraps the MCP response's
# ``result.content[0].text`` into a JSON object (the mcpo wire shape).
# ---------------------------------------------------------------------------


def _mcp_text_reply(payload: dict[str, Any]) -> dict[str, Any]:
    """Build a real MCP-formatted tools/call response wrapping ``payload``
    as the text content (matches what ``mempalace.mcp_server`` writes —
    confirmed by direct stdio probe iter-23)."""
    return {
        "jsonrpc": "2.0",
        "id": 1,
        "result": {
            "content": [
                {"type": "text", "text": json.dumps(payload)},
            ],
        },
    }


def test_canonical_tool_count_is_thirty():
    """Hardcoded route table mirrors the live mcpo container surface
    (captured iter-23). 30 tools — if MemPalace adds/removes one, this
    test fails and a deliberate update is required."""
    assert len(MEMPALACE_TOOL_NAMES) == 30
    assert "mempalace_status" in MEMPALACE_TOOL_NAMES
    assert "mempalace_search" in MEMPALACE_TOOL_NAMES
    assert "mempalace_sync" in MEMPALACE_TOOL_NAMES
    # No duplicates.
    assert len(set(MEMPALACE_TOOL_NAMES)) == len(MEMPALACE_TOOL_NAMES)


@pytest.mark.parametrize("tool_name", MEMPALACE_TOOL_NAMES)
def test_per_tool_route_exists_and_forwards_tools_call(tmp_path, tool_name):
    """(a) Every tool route exists and returns 200 with valid body. Forwards
    a ``tools/call`` envelope through SessionManager.call() and unwraps the
    MCP response into mcpo's shape."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    expected = {"tool": tool_name, "echo": "ok"}
    spawner.on_spawn = lambda p: p.queue_response(_mcp_text_reply(expected))

    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.post(
            f"/{tool_name}",
            headers={"X-User-Id": "joseph-lewis"},
            json={"arg": "value"},
        )

    assert r.status_code == 200, r.text
    assert r.json() == expected

    # Verify the bridge actually sent a tools/call envelope with the right
    # tool name and the request body forwarded as ``arguments``.
    proc = spawner.last_process
    assert proc is not None and len(proc.writes) == 1
    sent = json.loads(proc.writes[0].decode())
    assert sent["method"] == "tools/call"
    assert sent["params"]["name"] == tool_name
    assert sent["params"]["arguments"] == {"arg": "value"}
    assert sent["jsonrpc"] == "2.0"


@pytest.mark.parametrize("tool_name", MEMPALACE_TOOL_NAMES)
def test_per_tool_route_missing_x_user_id_returns_401(tmp_path, tool_name):
    """(b) Every per-tool route requires X-User-Id — same contract as /mcp."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.post(f"/{tool_name}", json={})
    assert r.status_code == 401
    assert spawner.spawn_calls == []  # No spawn before identity check.


@pytest.mark.parametrize("bad", [
    ".", "..", "../escape", "/abs-path", "back\\slash",
    "x" * 33, "-leading-dash", "has space", "with.dot",
])
def test_per_tool_route_adversarial_user_safe_id_returns_400(tmp_path, bad):
    """(c) Adversarial user_safe_id values rejected with 400 on every tool
    route, exercised on a representative subset of the 30 tools (status +
    search + sync) to keep the parametrized blast small without losing
    cross-route coverage. The validator itself is route-agnostic; the per-tool
    handlers share one Depends, so this also implicitly covers all routes."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    sample_routes = ["mempalace_status", "mempalace_search", "mempalace_sync"]
    with TestClient(app) as client:
        for tool in sample_routes:
            r = client.post(
                f"/{tool}",
                headers={"X-User-Id": bad},
                json={},
            )
            assert r.status_code == 400, (
                f"{tool!r} should have rejected user-id {bad!r}"
            )
    assert spawner.spawn_calls == []


def test_two_users_routed_to_different_palace_dbs(tmp_path):
    """(d) POST /mempalace_status from joseph-lewis and brother spawns two
    subprocesses pointed at two different palace.db files. Proves
    per-user routing actually keeps state isolated — the whole point of
    PRD §4.2."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)

    def hook(proc: FakeProcess) -> None:
        proc.queue_response(_mcp_text_reply({"user": proc.user_safe_id}))
    spawner.on_spawn = hook

    with TestClient(app) as client:
        r_a = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json={},
        )
        r_b = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "brother"},
            json={},
        )

    assert r_a.status_code == 200
    assert r_b.status_code == 200
    assert r_a.json() == {"user": "joseph-lewis"}
    assert r_b.json() == {"user": "brother"}

    # Two distinct palace paths spawned.
    palace_paths = {p for _, p in spawner.spawn_calls}
    assert palace_paths == {
        tmp_path / "joseph-lewis" / "palace.db",
        tmp_path / "brother" / "palace.db",
    }


def test_mcpo_wrapper_shape_unwrapped_to_parsed_object(tmp_path):
    """(e) Live mcpo extracts ``result.content[0].text`` and JSON-parses it
    before returning. The bridge MUST match this byte-for-byte or OpenHands'
    MCP client breaks after the CMD swap. Direct probe iter-23 confirmed the
    inner text is a JSON-encoded tool reply (e.g. mempalace_status returns
    ``{"total_drawers": 0, "wings": {}, "rooms": {}, ...}``)."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)

    # Realistic mempalace_status reply shape.
    tool_output = {
        "total_drawers": 0,
        "wings": {},
        "rooms": {},
        "protocol": "IMPORTANT — MemPalace Memory Protocol",
    }
    spawner.on_spawn = lambda p: p.queue_response(_mcp_text_reply(tool_output))

    with TestClient(app) as client:
        r = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json={},
        )

    assert r.status_code == 200
    # Unwrapped — NOT the JSON-RPC envelope, NOT the content array.
    assert r.json() == tool_output
    assert "jsonrpc" not in r.json()
    assert "content" not in r.json()


def test_unwrap_falls_back_to_text_when_inner_is_not_json(tmp_path):
    """Defensive: if the tool returns a non-JSON string (an MCP server choice
    — e.g. error messages), surface the raw text so callers still see the
    output instead of an empty body."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)

    raw_text_reply = {
        "jsonrpc": "2.0",
        "id": 1,
        "result": {
            "content": [{"type": "text", "text": "not-json-just-a-string"}],
        },
    }
    spawner.on_spawn = lambda p: p.queue_response(raw_text_reply)

    with TestClient(app) as client:
        r = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json={},
        )

    assert r.status_code == 200
    assert r.json() == "not-json-just-a-string"


def test_per_tool_route_empty_body_still_forwards_empty_arguments(tmp_path):
    """Smoke: ``POST /mempalace_status`` with body ``{}`` works (the live
    mcpo surface accepts ``-d '{}'`` for parameter-less tools). Verified
    that the forwarded ``arguments`` is an empty object."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    spawner.on_spawn = lambda p: p.queue_response(_mcp_text_reply({"ok": True}))

    with TestClient(app) as client:
        r = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json={},
        )

    assert r.status_code == 200
    sent = json.loads(spawner.last_process.writes[0].decode())
    assert sent["params"]["arguments"] == {}


def test_per_tool_route_absent_body_forwards_empty_arguments(tmp_path):
    """No request body at all → handler receives ``payload=None`` → forwards
    ``arguments={}``. Distinct from the ``json={}`` case (which explicitly
    sends an empty object). This exercises the None branch of the new
    422-defence in the handler."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    spawner.on_spawn = lambda p: p.queue_response(_mcp_text_reply({"ok": True}))

    with TestClient(app) as client:
        # No json= kwarg AND no content header → truly empty body.
        r = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
        )

    assert r.status_code == 200
    sent = json.loads(spawner.last_process.writes[0].decode())
    assert sent["params"]["arguments"] == {}


@pytest.mark.parametrize("bad_body", [
    [1, 2, 3],          # JSON array
    "just-a-string",    # JSON string
    42,                 # JSON number
    True,               # JSON boolean
])
def test_per_tool_route_rejects_non_object_bodies_with_422(tmp_path, bad_body):
    """Sentinel iter-23 medium finding mxrp5mheqtqivrh505wm0tn3: a
    non-object JSON body is a client bug — fail fast with 422 rather than
    silently invoking the tool with empty arguments."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    spawner.on_spawn = lambda p: p.queue_response(_mcp_text_reply({"ok": True}))

    with TestClient(app) as client:
        r = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json=bad_body,
        )

    assert r.status_code == 422, r.text
    # No spawn — request rejected before forwarding.
    assert spawner.spawn_calls == []


def test_openapi_json_enumerates_all_tool_routes(tmp_path):
    """(f) FastAPI auto-generates ``/openapi.json``; the doc must list every
    per-tool route AND preserve the legacy routes (``/health``, ``/sessions``,
    ``/mcp``). Diff-friendly for downstream MCP-client introspection."""
    mgr, _, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)
    with TestClient(app) as client:
        r = client.get("/openapi.json")
    assert r.status_code == 200
    doc = r.json()
    # Exit-criterion (f) calls for a 3.1.0 doc explicitly. FastAPI's default
    # emits 3.1.0; pin so any version drift is caught (Sentinel iter-23 low
    # finding kxgozd2m8fp76fyjm26vrd8g).
    assert doc["openapi"] == "3.1.0"
    paths = doc["paths"]
    # All 30 tool routes present.
    for tool_name in MEMPALACE_TOOL_NAMES:
        route = f"/{tool_name}"
        assert route in paths, f"missing route {route}"
        assert "post" in paths[route], f"{route} must support POST"
    # Legacy routes preserved (add-only change).
    assert "/health" in paths
    assert "/sessions" in paths
    assert "/mcp" in paths


def test_per_tool_route_uses_same_per_user_lock_as_mcp(tmp_path):
    """Two same-user calls — one via /mcp, one via /mempalace_status — must
    share the SAME per-user lock and the SAME warm subprocess. Verified by
    making both calls inside one TestClient context (one lifespan, so the
    subprocess survives between them) and asserting only one spawn happened
    with both writes ordered."""
    mgr, spawner, _, _ = make_manager(tmp_path)
    app = create_app(manager=mgr)

    responses = [
        _mcp_text_reply({"order": 1, "tag": "raw-mcp"}),
        _mcp_text_reply({"order": 2, "tag": "per-tool"}),
    ]

    def hook(p: FakeProcess) -> None:
        for resp in responses:
            p.queue_response(resp)
    spawner.on_spawn = hook

    with TestClient(app) as client:
        r1 = client.post(
            "/mcp",
            headers={"X-User-Id": "joseph-lewis"},
            json={
                "jsonrpc": "2.0",
                "id": 99,
                "method": "tools/call",
                "params": {
                    "name": "mempalace_status",
                    "arguments": {"tag": "raw-mcp"},
                },
            },
        )
        r2 = client.post(
            "/mempalace_status",
            headers={"X-User-Id": "joseph-lewis"},
            json={"tag": "per-tool"},
        )

    assert r1.status_code == 200
    assert r2.status_code == 200
    # Warm reuse: one spawn for both calls.
    assert len(spawner.spawn_calls) == 1
    proc = spawner.last_process
    sent_tags = [
        json.loads(w.decode())["params"]["arguments"]["tag"]
        for w in proc.writes
    ]
    assert sent_tags == ["raw-mcp", "per-tool"]
