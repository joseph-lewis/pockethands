"""Tests for ``windows_bridge.main`` — fully mocked subprocess.

No real adb / emulator.exe / avdmanager.bat invocations. Each test injects a
``FakeSubprocess`` via FastAPI ``dependency_overrides`` so the dependency graph
is exercised end-to-end (auth → validation → handler → response model).
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from typing import Any, Callable

import pytest
from fastapi.testclient import TestClient

from windows_bridge import main as wb_main
from windows_bridge.main import create_app, get_subprocess


_TOKEN = "test-bearer-token-do-not-use-in-prod"


@dataclass
class FakeCompleted:
    returncode: int = 0
    stdout: str = ""
    stderr: str = ""


@dataclass
class FakeSubprocess:
    """Records every run/popen call and returns canned responses keyed by
    a per-test matcher function."""
    runs: list[list[str]] = field(default_factory=list)
    popens: list[list[str]] = field(default_factory=list)
    canned: list[tuple[Callable[[list[str]], bool], FakeCompleted]] = field(
        default_factory=list,
    )
    default_run: FakeCompleted = field(default_factory=FakeCompleted)

    def run(self, cmd: list[str], **kwargs: Any) -> FakeCompleted:
        self.runs.append(cmd)
        for matcher, response in self.canned:
            if matcher(cmd):
                return response
        return self.default_run

    def popen(self, cmd: list[str], **kwargs: Any) -> object:
        self.popens.append(cmd)
        class _FakeProc:
            pid = 12345
        return _FakeProc()


@pytest.fixture(autouse=True)
def _bearer_token_env(monkeypatch):
    monkeypatch.setenv("WINDOWS_BRIDGE_TOKEN", _TOKEN)


@pytest.fixture(autouse=True)
def _fast_boot_poll(monkeypatch):
    """Tighten boot-poll timing so /emulator/start tests stay fast."""
    monkeypatch.setattr(wb_main, "_BOOT_POLL_INTERVAL_SEC", 0.0)
    monkeypatch.setattr(wb_main, "_sleep", lambda _s: None)


@pytest.fixture
def fake_sp() -> FakeSubprocess:
    return FakeSubprocess()


@pytest.fixture
def client(fake_sp):
    app = create_app()
    app.dependency_overrides[get_subprocess] = lambda: fake_sp
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()


def _auth(token: str = _TOKEN) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


# ---------------------------------------------------------------------------
# auth + health
# ---------------------------------------------------------------------------

def test_health_does_not_require_auth(client):
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_avd_clone_missing_auth_returns_401(client):
    r = client.post("/avd/clone", json={"user_safe_id": "joseph-lewis"})
    assert r.status_code == 401
    assert r.headers.get("www-authenticate") == "Bearer"


def test_avd_clone_bad_token_returns_401(client):
    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers=_auth("wrong"),
    )
    assert r.status_code == 401


def test_avd_clone_malformed_authorization_returns_401(client):
    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers={"Authorization": "Basic abc"},
    )
    assert r.status_code == 401


def test_missing_bridge_token_env_returns_503(monkeypatch, fake_sp):
    monkeypatch.delenv("WINDOWS_BRIDGE_TOKEN", raising=False)
    app = create_app()
    app.dependency_overrides[get_subprocess] = lambda: fake_sp
    with TestClient(app) as c:
        r = c.post("/avd/clone", json={"user_safe_id": "a"}, headers=_auth())
        assert r.status_code == 503
        assert "WINDOWS_BRIDGE_TOKEN" in r.json()["detail"]


# ---------------------------------------------------------------------------
# input validation
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("bad_id", [
    "", ".", "..", "../etc", "a/b", "a\\b", "a b", "a!", "a@b",
    "-leading-hyphen", "x" * 33, "a/", "/a", "a\\.",
])
def test_avd_clone_rejects_bad_user_safe_id(client, bad_id):
    r = client.post(
        "/avd/clone",
        json={"user_safe_id": bad_id},
        headers=_auth(),
    )
    assert r.status_code == 422, f"expected 422 for {bad_id!r}, got {r.status_code}"


@pytest.mark.parametrize("bad_template", [
    "", ".", "..", "../etc", "joseph", "AVD__missing-mid",
    "AVD_x_", "AVD_x_y/", "AVD_x_y\\",
])
def test_avd_clone_rejects_bad_template_name(client, bad_template):
    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis", "template_name": bad_template},
        headers=_auth(),
    )
    assert r.status_code == 422


@pytest.mark.parametrize("bad_avd", [
    "", ".", "..", "../etc", "joseph", "AVD__missing-mid",
    "AVD_x_", "AVD_x_y/", "AVD_x_y\\", "AVD_/etc/passwd_xx",
])
def test_emulator_start_rejects_bad_avd_name(client, bad_avd):
    r = client.post(
        "/emulator/start",
        json={"avd_name": bad_avd, "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 422


@pytest.mark.parametrize("bad_port", [0, 1234, 5553, 5555, 5681, 99999, -1])
def test_emulator_start_rejects_bad_adb_port(client, bad_port):
    r = client.post(
        "/emulator/start",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": bad_port},
        headers=_auth(),
    )
    assert r.status_code == 422


def test_emulator_start_rejects_boolean_adb_port(client):
    # bool is a subclass of int — must be explicitly rejected to prevent
    # ``True`` being smuggled as port 1.
    r = client.post(
        "/emulator/start",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": True},
        headers=_auth(),
    )
    assert r.status_code == 422


# ---------------------------------------------------------------------------
# /avd/clone
# ---------------------------------------------------------------------------

def test_avd_clone_happy_path_creates_avd(client, fake_sp, tmp_path, monkeypatch):
    monkeypatch.setattr(wb_main, "_AVD_HOME", tmp_path)
    template_snap = (
        tmp_path / "AVD_TEMPLATE_Pixel6API34.avd" / "snapshots" / "default_boot"
    )
    template_snap.mkdir(parents=True)
    (template_snap / "snapshot.pb").write_bytes(b"fake")

    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers=_auth(),
    )
    assert r.status_code == 200
    body = r.json()
    assert body == {"avd_name": "AVD_joseph-lewis_Pixel6API34", "cloned": True}

    # avdmanager was called exactly once with the expected flags.
    assert len(fake_sp.runs) == 1
    cmd = fake_sp.runs[0]
    assert any("avdmanager" in part.lower() for part in cmd)
    assert "create" in cmd and "avd" in cmd
    assert cmd[cmd.index("-n") + 1] == "AVD_joseph-lewis_Pixel6API34"
    assert cmd[cmd.index("--device") + 1] == "pixel_6"
    assert cmd[cmd.index("-k") + 1] == "system-images;android-34;google_apis;x86_64"

    # Template snapshot was copied into the new AVD.
    new_snap = (
        tmp_path / "AVD_joseph-lewis_Pixel6API34.avd"
        / "snapshots" / "default_boot" / "snapshot.pb"
    )
    assert new_snap.exists()
    assert new_snap.read_bytes() == b"fake"


def test_avd_clone_idempotent_when_existing(client, fake_sp, tmp_path, monkeypatch):
    monkeypatch.setattr(wb_main, "_AVD_HOME", tmp_path)
    (tmp_path / "AVD_joseph-lewis_Pixel6API34.avd").mkdir(parents=True)

    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers=_auth(),
    )
    assert r.status_code == 200
    assert r.json() == {"avd_name": "AVD_joseph-lewis_Pixel6API34", "cloned": False}
    # avdmanager was NOT invoked — we short-circuit on the existing dir.
    assert fake_sp.runs == []


def test_avd_clone_handles_missing_template_snapshot(client, fake_sp, tmp_path, monkeypatch):
    """If the template AVD has no warm snapshot, clone still succeeds —
    the per-user AVD just won't get a copied snapshot dir."""
    monkeypatch.setattr(wb_main, "_AVD_HOME", tmp_path)
    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers=_auth(),
    )
    assert r.status_code == 200
    assert r.json()["cloned"] is True


def test_avd_clone_fails_when_avdmanager_returns_nonzero(client, fake_sp, tmp_path, monkeypatch):
    monkeypatch.setattr(wb_main, "_AVD_HOME", tmp_path)
    fake_sp.default_run = FakeCompleted(returncode=1, stderr="quota exceeded")

    r = client.post(
        "/avd/clone",
        json={"user_safe_id": "joseph-lewis"},
        headers=_auth(),
    )
    assert r.status_code == 500
    assert "quota exceeded" in r.json()["detail"]


# ---------------------------------------------------------------------------
# /emulator/start
# ---------------------------------------------------------------------------

def test_emulator_start_polls_until_boot_completed(client, fake_sp):
    def matcher(cmd):
        return "getprop" in cmd and "sys.boot_completed" in cmd
    fake_sp.canned.append((matcher, FakeCompleted(returncode=0, stdout="1\n")))

    r = client.post(
        "/emulator/start",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 200
    body = r.json()
    assert body["avd_name"] == "AVD_joseph-lewis_Pixel6API34"
    assert body["adb_port"] == 5554
    assert body["boot_completed"] is True

    assert len(fake_sp.popens) == 1
    popen_cmd = fake_sp.popens[0]
    assert any("emulator" in part.lower() for part in popen_cmd)
    assert popen_cmd[popen_cmd.index("-avd") + 1] == "AVD_joseph-lewis_Pixel6API34"
    assert popen_cmd[popen_cmd.index("-port") + 1] == "5554"
    assert "-no-window" in popen_cmd and "-no-audio" in popen_cmd

    # At least one adb getprop call was made.
    assert any(
        "getprop" in cmd and "emulator-5554" in cmd for cmd in fake_sp.runs
    )


def test_emulator_start_times_out_if_never_boots(client, fake_sp, monkeypatch):
    monkeypatch.setattr(wb_main, "_BOOT_POLL_TIMEOUT_SEC", 0.05)
    fake_sp.default_run = FakeCompleted(returncode=0, stdout="")

    r = client.post(
        "/emulator/start",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 504
    assert "did not finish booting" in r.json()["detail"]


def test_emulator_start_treats_partial_output_as_not_ready(client, fake_sp, monkeypatch):
    """Sentinel: a stray ``0`` from getprop must not be misread as ready."""
    monkeypatch.setattr(wb_main, "_BOOT_POLL_TIMEOUT_SEC", 0.05)
    fake_sp.default_run = FakeCompleted(returncode=0, stdout="0\n")

    r = client.post(
        "/emulator/start",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 504


# ---------------------------------------------------------------------------
# /emulator/stop
# ---------------------------------------------------------------------------

def test_emulator_stop_calls_adb_emu_kill(client, fake_sp):
    r = client.post(
        "/emulator/stop",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 200
    body = r.json()
    assert body == {
        "avd_name": "AVD_joseph-lewis_Pixel6API34",
        "adb_port": 5554,
        "stopped": True,
    }
    cmd = fake_sp.runs[-1]
    assert "emu" in cmd and "kill" in cmd
    assert "emulator-5554" in cmd


def test_emulator_stop_propagates_failure(client, fake_sp):
    fake_sp.default_run = FakeCompleted(returncode=1, stderr="no such device")
    r = client.post(
        "/emulator/stop",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 500
    assert "no such device" in r.json()["detail"]


# ---------------------------------------------------------------------------
# /emulator/snapshot
# ---------------------------------------------------------------------------

def test_emulator_snapshot_calls_adb_snapshot_save(client, fake_sp):
    r = client.post(
        "/emulator/snapshot",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 200
    body = r.json()
    assert body["snapshot"] == "default_boot"

    cmd = fake_sp.runs[-1]
    assert "snapshot" in cmd and "save" in cmd
    assert "default_boot" in cmd
    assert "emulator-5554" in cmd


def test_emulator_snapshot_propagates_failure(client, fake_sp):
    fake_sp.default_run = FakeCompleted(returncode=1, stderr="snapshot dir full")
    r = client.post(
        "/emulator/snapshot",
        json={"avd_name": "AVD_joseph-lewis_Pixel6API34", "adb_port": 5554},
        headers=_auth(),
    )
    assert r.status_code == 500
    assert "snapshot dir full" in r.json()["detail"]


# ---------------------------------------------------------------------------
# /emulator/status
# ---------------------------------------------------------------------------

def test_emulator_status_parses_adb_devices_output(client, fake_sp):
    fake_sp.default_run = FakeCompleted(
        returncode=0,
        stdout=(
            "List of devices attached\n"
            "emulator-5554\tdevice\n"
            "emulator-5556\toffline\n"
            "127.0.0.1:9999\tdevice\n"  # non-emulator must be excluded
            "\n"
        ),
    )
    r = client.get("/emulator/status", headers=_auth())
    assert r.status_code == 200
    devices = r.json()["devices"]
    by_serial = {d["serial"]: d["state"] for d in devices}
    assert by_serial == {"emulator-5554": "device", "emulator-5556": "offline"}


def test_emulator_status_empty_when_no_devices(client, fake_sp):
    fake_sp.default_run = FakeCompleted(
        returncode=0,
        stdout="List of devices attached\n",
    )
    r = client.get("/emulator/status", headers=_auth())
    assert r.status_code == 200
    assert r.json()["devices"] == []


def test_emulator_status_propagates_adb_failure(client, fake_sp):
    fake_sp.default_run = FakeCompleted(
        returncode=1, stderr="adb server not running",
    )
    r = client.get("/emulator/status", headers=_auth())
    assert r.status_code == 500
    assert "adb server not running" in r.json()["detail"]


def test_emulator_status_requires_auth(client):
    r = client.get("/emulator/status")
    assert r.status_code == 401


# ---------------------------------------------------------------------------
# safety helpers — direct unit tests for the validators
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("value,expected", [
    ("joseph-lewis", True),
    ("a", True),
    ("A1", True),
    ("x" * 32, True),
    ("", False),
    (".", False),
    ("..", False),
    ("-leading", False),
    ("x" * 33, False),
    ("a/b", False),
    ("a\\b", False),
    ("a b", False),
    ("a.b", False),
    (None, False),
    (42, False),
])
def test_is_safe_user_id(value, expected):
    assert wb_main._is_safe_user_id(value) is expected


@pytest.mark.parametrize("value,expected", [
    (5554, True),
    (5556, True),
    (5680, True),
    (5555, False),  # odd
    (5553, False),  # below range
    (5682, False),  # above range
    (0, False),
    (-1, False),
    (True, False),  # bool subclass — must reject
    (False, False),
    ("5554", False),
    (None, False),
])
def test_is_safe_adb_port(value, expected):
    assert wb_main._is_safe_adb_port(value) is expected
