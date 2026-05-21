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
