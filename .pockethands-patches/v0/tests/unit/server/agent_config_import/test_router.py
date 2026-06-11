"""Unit tests for agent_config_import.router (PRD §3 T-1/T-2, §5 T-5).

These cover the persistence-gating + clear-status behaviour of the
`/api/v1/admin/agent-config` endpoints — the fix for the stale red
"Errors: 1 — repo_path /workspace/project does not exist" banner that
`GET /last-sync-status` replayed forever:

1. test_failed_sync_does_not_persist_status — a sync whose result carries
   errors returns those errors in the response body but does NOT write
   (or overwrite) the per-user status file.
2. test_clean_sync_persists_status — a clean (error-free) sync DOES write
   the status file, even when it synced 0 items (a legitimate timestamp
   refresh).
3. test_clear_last_sync_status_deletes_file — DELETE removes the file and
   returns the zeroed never-synced shape; a second DELETE is idempotent.
4. test_clear_is_user_scoped — clearing user A's status leaves user B's
   file untouched (per-user isolation, PRD §0 rule 2 / §5 AC 4).

The `.pockethands-patches/v0` overlay is layered onto upstream OpenHands
at deploy time, so the router's upstream imports
(`fastapi`, `pydantic`, `openhands.app_server.user_auth.user_auth`,
`openhands.app_server.settings.file_settings_store`) are present in CI but
NOT in this standalone overlay checkout. We therefore install *minimal*
stand-ins ONLY for the deps that fail to import — in CI the real modules
load and no stub is registered, so there is no sys.modules pollution. The
endpoints are then driven directly as plain async functions, with
`get_user_auth` / `FileSettingsStore` / the importer monkeypatched on the
router module so no real auth/DB/repo is needed.
"""
from __future__ import annotations

import asyncio
import importlib
import json
import sys
import types
from pathlib import Path
from typing import Any


# ─── Minimal stand-ins for absent upstream deps (CI keeps the real ones) ───

def _stub_if_missing(name: str, build) -> None:
    """Register `build()` under `name` in sys.modules only when the real
    module is genuinely *absent*. Keeps CI on the genuine modules.

    We catch ONLY `ModuleNotFoundError` (not bare `Exception`): if a dep is
    present but raises at import time — a real import-time regression,
    config error, or transitive failure — that exception must propagate and
    fail the test, not be silently papered over with a fake module.
    """
    try:
        importlib.import_module(name)
        return
    except ModuleNotFoundError:
        sys.modules[name] = build()


def _build_fastapi() -> types.ModuleType:
    mod = types.ModuleType("fastapi")

    class APIRouter:
        def __init__(self, *a: Any, **k: Any) -> None:
            pass

        def _decorator(self, *a: Any, **k: Any):
            def wrap(fn):
                return fn

            return wrap

        post = get = delete = put = patch = _decorator

    class HTTPException(Exception):
        def __init__(self, status_code: int, detail: Any = None) -> None:
            self.status_code = status_code
            self.detail = detail
            super().__init__(detail)

    class Request:  # noqa: D401 - passthrough marker only
        pass

    mod.APIRouter = APIRouter
    mod.HTTPException = HTTPException
    mod.Request = Request
    return mod


def _build_pydantic() -> types.ModuleType:
    mod = types.ModuleType("pydantic")

    class BaseModel:
        pass

    def Field(default: Any = None, **k: Any) -> Any:
        return default

    mod.BaseModel = BaseModel
    mod.Field = Field
    return mod


def _build_namespace(name: str) -> types.ModuleType:
    return types.ModuleType(name)


def _build_user_auth() -> types.ModuleType:
    mod = types.ModuleType("openhands.app_server.user_auth.user_auth")

    class UserAuth:
        pass

    async def get_user_auth(request: Any):  # monkeypatched per-test
        raise NotImplementedError

    mod.UserAuth = UserAuth
    mod.get_user_auth = get_user_auth
    return mod


def _build_file_settings_store() -> types.ModuleType:
    mod = types.ModuleType("openhands.app_server.settings.file_settings_store")

    class FileSettingsStore:  # monkeypatched per-test
        @classmethod
        def get_instance(cls, user_id: Any = None):
            return None

    mod.FileSettingsStore = FileSettingsStore
    return mod


_stub_if_missing("fastapi", _build_fastapi)
_stub_if_missing("pydantic", _build_pydantic)
# Parent namespace packages must exist before the leaf `from ... import`.
for _pkg in (
    "openhands.app_server",
    "openhands.app_server.user_auth",
    "openhands.app_server.settings",
):
    _stub_if_missing(_pkg, lambda _pkg=_pkg: _build_namespace(_pkg))
_stub_if_missing(
    "openhands.app_server.user_auth.user_auth", _build_user_auth
)
_stub_if_missing(
    "openhands.app_server.settings.file_settings_store",
    _build_file_settings_store,
)

from openhands.server.agent_config_import import router as R  # noqa: E402
from openhands.server.agent_config_import.core import (  # noqa: E402
    ImportResult,
)


# ─── Test helpers ──────────────────────────────────────────────────────────

class _FakeAuth:
    def __init__(self, user_id: str | None) -> None:
        self._user_id = user_id

    async def get_user_id(self) -> str | None:
        return self._user_id


class _FakeSettingsStore:
    # async, mirroring the REAL FileSettingsStore.get_instance — the missing
    # await on this call was the patches-v71 prod bug ("'coroutine' object
    # has no attribute 'load'").
    @classmethod
    async def get_instance(cls, user_id: Any = None) -> "_FakeSettingsStore":
        return cls()


def _patch_user(monkeypatch, user_id: str) -> None:
    async def _get_user_auth(request: Any) -> _FakeAuth:
        return _FakeAuth(user_id)

    monkeypatch.setattr(R, "get_user_auth", _get_user_auth)
    monkeypatch.setattr(R, "FileSettingsStore", _FakeSettingsStore)


def _patch_clean_import(monkeypatch) -> None:
    """Stand-in for the (now async) core importer: a default ImportResult()
    is a 0-synced, 0-error success."""
    async def _fake_import(**kw: Any) -> ImportResult:
        return ImportResult()

    monkeypatch.setattr(R, "import_agent_config_from_repo", _fake_import)


def _patch_repo_dir_exists(monkeypatch, repo_path_str: str) -> None:
    """Make the router's allow-list + is_dir gate pass for `repo_path_str`
    without needing a real /workspace dir on the test host (and without the
    macOS /tmp→/private/tmp resolve() trap). Only the exact tested path is
    faked; every other Path() call in the router stays real."""
    real_path = R.Path

    class _FakeResolved:
        def __init__(self, raw: str) -> None:
            self._raw = raw

        def resolve(self) -> "_FakeResolved":
            return self

        def is_relative_to(self, _root: Any) -> bool:
            return True

        def is_dir(self) -> bool:
            return True

        def __str__(self) -> str:
            return self._raw

        __repr__ = __str__

    def _path(arg: Any, *a: Any, **k: Any):
        if arg == repo_path_str:
            return _FakeResolved(arg)
        return real_path(arg, *a, **k)

    monkeypatch.setattr(R, "Path", _path)


def _run(coro):
    return asyncio.new_event_loop().run_until_complete(coro)


# ─── T-1: persistence gating ────────────────────────────────────────────────

def test_failed_sync_does_not_persist_status(tmp_path: Path, monkeypatch) -> None:
    """A sync that returns errors (a non-existent repo under an allowed
    sandbox root) reports those errors in the response body but must NOT
    create / overwrite the persisted last-sync-status file."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "user-a")

    # `/workspace` is on the allow-list and is not a symlink on either
    # platform, so `.resolve()` keeps the path under the root and the
    # allow-list check passes — the router's own missing-dir branch then
    # produces the error result (post-v72 the core is never reached for a
    # missing legacy repo_path; same observable outcome as the 2026-05-27
    # scenario).
    body = types.SimpleNamespace(
        repo_path="/workspace/project/does-not-exist",
        conversation_id=None,
        dry_run=False,
    )
    result = _run(R.sync_agent_config(object(), body))

    assert result["errors"], "a missing repo must report errors in the body"
    status_file = R._last_sync_file("user-a")
    assert not status_file.exists(), (
        "a failed sync must NOT persist last-sync-status (stale-error bug)"
    )


def test_failed_sync_leaves_prior_good_status_unchanged(
    tmp_path: Path, monkeypatch
) -> None:
    """If a good status already exists, a later FAILED sync must leave it
    byte-for-byte intact (it must not clobber a real prior run)."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "user-a")

    status_file = R._last_sync_file("user-a")
    status_file.parent.mkdir(parents=True, exist_ok=True)
    good = json.dumps(ImportResult().to_dict(), indent=2)
    status_file.write_text(good)

    body = types.SimpleNamespace(
        repo_path="/workspace/project/does-not-exist",
        conversation_id=None,
        dry_run=False,
    )
    result = _run(R.sync_agent_config(object(), body))

    assert result["errors"]
    assert status_file.read_text() == good, (
        "a failed sync must not overwrite an existing good status"
    )


def test_clean_sync_persists_status(tmp_path: Path, monkeypatch) -> None:
    """A clean (error-free) sync DOES persist the status file — even with
    0 synced items, which is a legitimate timestamp refresh."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "user-a")
    _patch_clean_import(monkeypatch)
    _patch_repo_dir_exists(monkeypatch, "/workspace/project/clean")

    body = types.SimpleNamespace(
        repo_path="/workspace/project/clean",
        conversation_id=None,
        dry_run=False,
    )
    result = _run(R.sync_agent_config(object(), body))

    assert result["errors"] == []
    status_file = R._last_sync_file("user-a")
    assert status_file.exists(), "a clean sync must persist last-sync-status"
    persisted = json.loads(status_file.read_text())
    assert persisted["errors"] == []


def test_dry_run_does_not_persist(tmp_path: Path, monkeypatch) -> None:
    """A dry-run never persists, even when error-free, so it can't mask a
    real prior run."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "user-a")
    _patch_clean_import(monkeypatch)
    _patch_repo_dir_exists(monkeypatch, "/workspace/project/clean")

    body = types.SimpleNamespace(
        repo_path="/workspace/project/clean",
        conversation_id=None,
        dry_run=True,
    )
    _run(R.sync_agent_config(object(), body))

    assert not R._last_sync_file("user-a").exists()


# ─── T-2: clear endpoint ────────────────────────────────────────────────────

def test_clear_last_sync_status_deletes_file(tmp_path: Path, monkeypatch) -> None:
    """DELETE removes the user's status file and returns the zeroed
    never-synced shape; a second DELETE is idempotent (still 200/zeroed)."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "user-a")

    status_file = R._last_sync_file("user-a")
    status_file.parent.mkdir(parents=True, exist_ok=True)
    status_file.write_text(
        json.dumps({"errors": ["repo_path /workspace/project does not exist"]})
    )
    assert status_file.exists()

    out = _run(R.clear_last_sync_status(object()))
    assert not status_file.exists(), "DELETE must unlink the status file"
    assert out == {
        "synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
        "skipped": {"duplicate": 0, "non_portable": 0},
        "errors": [],
        "portability_warnings": [],
        "timestamp": None,
    }

    # Idempotent: clearing an already-absent file still returns the zeroed
    # shape (no exception, no 404 semantics).
    out2 = _run(R.clear_last_sync_status(object()))
    assert out2 == out


def test_clear_is_user_scoped(tmp_path: Path, monkeypatch) -> None:
    """Clearing user A's status must NOT touch user B's file — per-user
    isolation (PRD §5 AC 4)."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))

    # Seed both users' status files directly.
    file_a = R._last_sync_file("user-a")
    file_b = R._last_sync_file("user-b")
    for f in (file_a, file_b):
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(json.dumps({"errors": []}))
    assert file_a.exists() and file_b.exists()
    assert file_a != file_b, "distinct users must map to distinct files"

    _patch_user(monkeypatch, "user-a")
    _run(R.clear_last_sync_status(object()))

    assert not file_a.exists(), "user A's status should be cleared"
    assert file_b.exists(), "user B's status must be untouched"
