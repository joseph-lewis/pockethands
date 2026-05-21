"""Windows-bridge FastAPI agent — WSL → Windows host operations.

Runs natively on the Windows host (NOT in WSL). Lets the OpenHands reconciler
(in WSL) drive Android emulators and AVDs on the Windows side via a small
localhost HTTP API.

Endpoints (all require Bearer token via ``Authorization`` header except ``/health``):

    POST /avd/clone         clone the template AVD for a user
    POST /emulator/start    boot an AVD headless, wait for adb to report ready
    POST /emulator/stop     adb emu kill the named emulator
    POST /emulator/snapshot save the AVD's ``default_boot`` snapshot
    GET  /emulator/status   list running emulator-NNNN devices via adb

Bearer token: env var ``WINDOWS_BRIDGE_TOKEN`` (compared in constant time).

PRD references: .ralph/prd.md §9.3 (clone), §9.4 (start), §9.5 (snapshot+stop).
"""
from __future__ import annotations

import os
import re
import secrets
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, status
from pydantic import BaseModel, Field, field_validator


# user_safe_id: matches Part 1 sanitiser. T-AP-E5 lesson — reject `.`, `..`,
# empty string, `/`, `\`; max 32 chars; leading char must be alphanumeric so
# the value can never collide with a CLI option (e.g. `-n`, `--force`).
_USER_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}$")
# AVD names follow `AVD_<user-or-template-token>_<image-tag>`, the same
# template Part 1's reconciler uses (see PRD §4.6).
_AVD_NAME_RE = re.compile(r"^AVD_[A-Za-z0-9][A-Za-z0-9-]{0,40}_[A-Za-z0-9]{1,30}$")
# Android emulator console-port range: even ints in [5554, 5680]. adb port =
# console + 1 (odd). The reconciler tracks the console port.
_MIN_ADB_PORT = 5554
_MAX_ADB_PORT = 5680

# Boot-poll budget. PRD §9.4 expects ~30s with a warm template snapshot; we
# cap a little higher so a cold/cold-cache boot doesn't 504 spuriously, but
# not so high that a broken snapshot pins the bridge for minutes.
_BOOT_POLL_TIMEOUT_SEC = 90
_BOOT_POLL_INTERVAL_SEC = 1.0

# Android SDK paths on Windows host (override via env vars).
_SDK_ROOT = Path(os.environ.get("ANDROID_SDK_ROOT", r"C:\Android\Sdk"))
_AVD_HOME = Path(os.environ.get(
    "ANDROID_AVD_HOME",
    str(Path.home() / ".android" / "avd"),
))
_ADB = _SDK_ROOT / "platform-tools" / "adb.exe"
_EMULATOR = _SDK_ROOT / "emulator" / "emulator.exe"
_AVDMANAGER = _SDK_ROOT / "cmdline-tools" / "latest" / "bin" / "avdmanager.bat"

_DEFAULT_SYSTEM_IMAGE = "system-images;android-34;google_apis;x86_64"
_DEFAULT_DEVICE = "pixel_6"
_DEFAULT_TEMPLATE = "AVD_TEMPLATE_Pixel6API34"
_DEFAULT_IMAGE_TAG = "Pixel6API34"
_SNAPSHOT_NAME = "default_boot"


def _is_safe_user_id(value: object) -> bool:
    if not isinstance(value, str):
        return False
    if value in ("", ".", ".."):
        return False
    if "/" in value or "\\" in value:
        return False
    return bool(_USER_SAFE_ID_RE.fullmatch(value))


def _is_safe_avd_name(value: object) -> bool:
    if not isinstance(value, str):
        return False
    if value in ("", ".", ".."):
        return False
    if "/" in value or "\\" in value:
        return False
    return bool(_AVD_NAME_RE.fullmatch(value))


def _is_safe_adb_port(value: object) -> bool:
    # bool is a subclass of int — reject it explicitly so True/False
    # cannot smuggle in as a "port".
    if isinstance(value, bool) or not isinstance(value, int):
        return False
    if value < _MIN_ADB_PORT or value > _MAX_ADB_PORT:
        return False
    return value % 2 == 0


class _Subprocess:
    """Thin subprocess seam. Tests override the dependency to inject a fake
    so we don't have to monkey-patch the real ``subprocess`` module."""

    @staticmethod
    def run(cmd: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
        kwargs.setdefault("capture_output", True)
        kwargs.setdefault("text", True)
        kwargs.setdefault("check", False)
        return subprocess.run(cmd, **kwargs)

    @staticmethod
    def popen(cmd: list[str], **kwargs: Any) -> subprocess.Popen:
        return subprocess.Popen(cmd, **kwargs)


def get_subprocess() -> _Subprocess:
    """FastAPI dependency — overridden in tests via ``dependency_overrides``."""
    return _Subprocess()


def _sleep(seconds: float) -> None:
    """Indirection so tests can patch the boot-poll sleep without hitting time.sleep."""
    time.sleep(seconds)


def get_bearer_token() -> str:
    """Re-read on each request so env-var rotation takes effect without restart.

    Raises 503 if the env var is missing — the bridge MUST NOT serve unauthenticated.
    """
    token = os.environ.get("WINDOWS_BRIDGE_TOKEN", "")
    if not token:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="WINDOWS_BRIDGE_TOKEN not configured",
        )
    return token


def require_bearer(
    authorization: str | None = Header(default=None),
    expected: str = Depends(get_bearer_token),
) -> None:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    presented = authorization[len("Bearer "):]
    if not secrets.compare_digest(presented, expected):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )


class AvdCloneRequest(BaseModel):
    """``POST /avd/clone`` body. ``template_name`` and ``system_image`` default
    to PRD §9.2 values; the reconciler may override per-user."""
    user_safe_id: str
    template_name: str = Field(default=_DEFAULT_TEMPLATE)
    system_image: str = Field(default=_DEFAULT_SYSTEM_IMAGE)
    device: str = Field(default=_DEFAULT_DEVICE)

    @field_validator("user_safe_id")
    @classmethod
    def _v_user_safe_id(cls, v: str) -> str:
        if not _is_safe_user_id(v):
            raise ValueError("invalid user_safe_id")
        return v

    @field_validator("template_name")
    @classmethod
    def _v_template_name(cls, v: str) -> str:
        if not _is_safe_avd_name(v):
            raise ValueError("invalid template_name")
        return v


class AvdCloneResponse(BaseModel):
    avd_name: str
    cloned: bool  # True if this call created it; False if it already existed.


class EmulatorRequest(BaseModel):
    """Body for start/stop/snapshot.

    Note vs PRD §9.5: PRD textually shows ``{avd_name}`` for stop/snapshot, but
    addressing adb requires the console port (``emulator-NNNN`` device serial).
    The reconciler always knows both — it allocated them at start time — so the
    bridge stays stateless across restarts by accepting both fields.
    """
    avd_name: str
    adb_port: int

    @field_validator("avd_name")
    @classmethod
    def _v_avd_name(cls, v: str) -> str:
        if not _is_safe_avd_name(v):
            raise ValueError("invalid avd_name")
        return v

    @field_validator("adb_port")
    @classmethod
    def _v_adb_port(cls, v: int) -> int:
        if not _is_safe_adb_port(v):
            raise ValueError(
                f"adb_port must be an even integer in "
                f"[{_MIN_ADB_PORT}, {_MAX_ADB_PORT}]"
            )
        return v


class EmulatorStartResponse(BaseModel):
    avd_name: str
    adb_port: int
    boot_completed: bool
    boot_seconds: float


class EmulatorDevice(BaseModel):
    serial: str
    state: str  # "device" | "offline" | "unauthorized" | ...


class EmulatorStatusResponse(BaseModel):
    devices: list[EmulatorDevice]


def _avd_dir(avd_name: str) -> Path:
    return _AVD_HOME / f"{avd_name}.avd"


def _trunc_stderr(stderr: str | None) -> str:
    return (stderr or "").strip()[:400]


def create_app() -> FastAPI:
    app = FastAPI(
        title="windows-bridge",
        version="0.1.0",
        description="WSL → Windows host bridge for Android emulator ops.",
    )

    @app.get("/health")
    def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.post(
        "/avd/clone",
        response_model=AvdCloneResponse,
        dependencies=[Depends(require_bearer)],
    )
    def avd_clone(
        req: AvdCloneRequest,
        sp: _Subprocess = Depends(get_subprocess),
    ) -> AvdCloneResponse:
        avd_name = f"AVD_{req.user_safe_id}_{_DEFAULT_IMAGE_TAG}"
        # Defence-in-depth: re-validate the computed name (paranoia for the
        # case where the regex or template changes in the future).
        if not _is_safe_avd_name(avd_name):
            raise HTTPException(400, "computed avd_name failed safety check")

        target_dir = _avd_dir(avd_name)
        if target_dir.exists():
            return AvdCloneResponse(avd_name=avd_name, cloned=False)

        result = sp.run(
            [
                str(_AVDMANAGER), "create", "avd",
                "-n", avd_name,
                "--device", req.device,
                "-k", req.system_image,
                "--force",
            ],
            input="no\n",
        )
        if result.returncode != 0:
            raise HTTPException(
                500,
                f"avdmanager create failed (rc={result.returncode}): "
                f"{_trunc_stderr(getattr(result, 'stderr', ''))}",
            )

        # Warm-snapshot copy (PRD §9.3 step 2 — cuts first-boot 90s → ~5s).
        template_snap = (
            _avd_dir(req.template_name) / "snapshots" / _SNAPSHOT_NAME
        )
        if template_snap.exists():
            target_snap_dir = target_dir / "snapshots"
            target_snap_dir.mkdir(parents=True, exist_ok=True)
            target_snap = target_snap_dir / _SNAPSHOT_NAME
            if not target_snap.exists():
                shutil.copytree(template_snap, target_snap)

        return AvdCloneResponse(avd_name=avd_name, cloned=True)

    @app.post(
        "/emulator/start",
        response_model=EmulatorStartResponse,
        dependencies=[Depends(require_bearer)],
    )
    def emulator_start(
        req: EmulatorRequest,
        sp: _Subprocess = Depends(get_subprocess),
    ) -> EmulatorStartResponse:
        # Background launch — emulator.exe stays running for the session.
        sp.popen([
            str(_EMULATOR),
            "-avd", req.avd_name,
            "-port", str(req.adb_port),
            "-no-window", "-no-audio", "-no-boot-anim",
            "-gpu", "swiftshader_indirect",
        ])

        device_serial = f"emulator-{req.adb_port}"
        start = time.monotonic()
        boot_completed = False
        while time.monotonic() - start < _BOOT_POLL_TIMEOUT_SEC:
            result = sp.run([
                str(_ADB), "-P", "5037", "-s", device_serial,
                "shell", "getprop", "sys.boot_completed",
            ])
            if result.returncode == 0 and (getattr(result, "stdout", "") or "").strip() == "1":
                boot_completed = True
                break
            _sleep(_BOOT_POLL_INTERVAL_SEC)

        if not boot_completed:
            raise HTTPException(
                504,
                f"emulator {req.avd_name} did not finish booting within "
                f"{_BOOT_POLL_TIMEOUT_SEC}s",
            )
        return EmulatorStartResponse(
            avd_name=req.avd_name,
            adb_port=req.adb_port,
            boot_completed=True,
            boot_seconds=round(time.monotonic() - start, 2),
        )

    @app.post(
        "/emulator/stop",
        dependencies=[Depends(require_bearer)],
    )
    def emulator_stop(
        req: EmulatorRequest,
        sp: _Subprocess = Depends(get_subprocess),
    ) -> dict[str, Any]:
        device_serial = f"emulator-{req.adb_port}"
        result = sp.run([
            str(_ADB), "-P", "5037", "-s", device_serial, "emu", "kill",
        ])
        if result.returncode != 0:
            raise HTTPException(
                500,
                f"adb emu kill failed (rc={result.returncode}): "
                f"{_trunc_stderr(getattr(result, 'stderr', ''))}",
            )
        return {"avd_name": req.avd_name, "adb_port": req.adb_port, "stopped": True}

    @app.post(
        "/emulator/snapshot",
        dependencies=[Depends(require_bearer)],
    )
    def emulator_snapshot(
        req: EmulatorRequest,
        sp: _Subprocess = Depends(get_subprocess),
    ) -> dict[str, Any]:
        device_serial = f"emulator-{req.adb_port}"
        result = sp.run([
            str(_ADB), "-P", "5037", "-s", device_serial,
            "emu", "avd", "snapshot", "save", _SNAPSHOT_NAME,
        ])
        if result.returncode != 0:
            raise HTTPException(
                500,
                f"adb emu snapshot save failed (rc={result.returncode}): "
                f"{_trunc_stderr(getattr(result, 'stderr', ''))}",
            )
        return {
            "avd_name": req.avd_name,
            "adb_port": req.adb_port,
            "snapshot": _SNAPSHOT_NAME,
        }

    @app.get(
        "/emulator/status",
        response_model=EmulatorStatusResponse,
        dependencies=[Depends(require_bearer)],
    )
    def emulator_status(
        sp: _Subprocess = Depends(get_subprocess),
    ) -> EmulatorStatusResponse:
        result = sp.run([str(_ADB), "-P", "5037", "devices"])
        if result.returncode != 0:
            raise HTTPException(
                500,
                f"adb devices failed (rc={result.returncode}): "
                f"{_trunc_stderr(getattr(result, 'stderr', ''))}",
            )
        devices: list[EmulatorDevice] = []
        for line in (getattr(result, "stdout", "") or "").splitlines():
            line = line.strip()
            if not line or line.startswith("List of devices"):
                continue
            parts = line.split()
            if len(parts) >= 2 and parts[0].startswith("emulator-"):
                devices.append(EmulatorDevice(serial=parts[0], state=parts[1]))
        return EmulatorStatusResponse(devices=devices)

    return app


# Module-level app for `uvicorn windows_bridge.main:app` shipping.
app = create_app()


__all__ = [
    "create_app",
    "app",
    "get_subprocess",
    "get_bearer_token",
    "require_bearer",
    "AvdCloneRequest",
    "AvdCloneResponse",
    "EmulatorRequest",
    "EmulatorStartResponse",
    "EmulatorDevice",
    "EmulatorStatusResponse",
]
