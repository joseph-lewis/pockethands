"""Unit tests for the router's conversation_id branch (patches-v72).

`POST /api/v1/admin/agent-config/sync` with `conversation_id` set delegates
to the conversation service resolved via the lazy in-handler import
`from openhands.app_server.config import get_app_conversation_service` —
a clean seam: injecting a fake `openhands.app_server.config` module into
`sys.modules` (per-test, via monkeypatch so it is always restored) lets the
tests drive the whole branch without the real DI graph.

Covered:

1. test_happy_path_uses_auth_user_id_and_persists — the service is called
   with the AUTH-derived user_id (never anything client-controlled), the
   parsed UUID, and dry_run; an error-free result persists the last-sync
   status file.
2. test_errors_result_not_persisted — a result carrying errors is returned
   in the body but must NOT write the status file.
3. test_invalid_uuid_400 — a non-UUID conversation_id raises HTTPException
   400 before any service work.
4. test_service_missing_method_500 — a conversation service without
   import_agent_config_for_conversation raises HTTPException 500 with an
   actionable detail.
5. test_dry_run_passthrough_never_persists — dry_run=True reaches the
   service as-is and never persists, even when error-free.

IMPORT-ORDER HYGIENE: this file is fully self-contained. It installs its
own minimal stand-ins for upstream deps that are absent in the standalone
overlay checkout (same `_stub_if_missing` discipline as test_router.py, but
duplicated here on purpose — this file must never depend on test_router.py
having run first, and shares no module-level state with it). In CI the real
modules import fine and no stub is registered. The fake
`openhands.app_server.config` is NEVER installed at module scope — only
per-test through monkeypatch.setitem(sys.modules, ...), because the router
imports it lazily inside the handler.
"""
from __future__ import annotations

import asyncio
import importlib
import sys
import types
import uuid
from pathlib import Path
from typing import Any

import pytest


# ─── Minimal stand-ins for absent upstream deps (CI keeps the real ones) ───

def _stub_if_missing(name: str, build) -> None:
    """Register `build()` under `name` in sys.modules only when the real
    module is genuinely *absent*. Catches ONLY ModuleNotFoundError so a real
    import-time regression in a present dep still fails the test run."""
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

    class FileSettingsStore:  # legacy-flow only; unused by these tests
        @classmethod
        async def get_instance(cls, user_id: Any = None) -> "FileSettingsStore":
            return cls()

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


# ─── Fakes for the conversation-service seam ──────────────────────────────

class _FakeAuth:
    def __init__(self, user_id: str | None) -> None:
        self._user_id = user_id

    async def get_user_id(self) -> str | None:
        return self._user_id


class _FakeServiceCtx:
    """Async context manager standing in for the injector's `.context()`."""

    def __init__(self, service: Any) -> None:
        self._service = service

    async def __aenter__(self) -> Any:
        return self._service

    async def __aexit__(self, *exc: Any) -> bool:
        return False


class _FakeConversationService:
    """Records every import_agent_config_for_conversation call's kwargs and
    returns the configured ImportResult."""

    def __init__(self, result: ImportResult) -> None:
        self._result = result
        self.calls: list[dict[str, Any]] = []

    async def import_agent_config_for_conversation(
        self, **kwargs: Any
    ) -> ImportResult:
        self.calls.append(kwargs)
        return self._result


class _MethodlessService:
    """Conversation service WITHOUT the patches-v72 method (case 4)."""


def _install_fake_config(
    monkeypatch, service: Any
) -> list[tuple[Any, Any]]:
    """Install a fake `openhands.app_server.config` exposing
    get_app_conversation_service(state, request). Returns the list that
    records each (state, request) call. Per-test via monkeypatch.setitem so
    sys.modules is restored afterwards (no cross-file pollution)."""
    calls: list[tuple[Any, Any]] = []
    mod = types.ModuleType("openhands.app_server.config")

    def get_app_conversation_service(state: Any, request: Any) -> _FakeServiceCtx:
        calls.append((state, request))
        return _FakeServiceCtx(service)

    mod.get_app_conversation_service = get_app_conversation_service
    monkeypatch.setitem(sys.modules, "openhands.app_server.config", mod)
    return calls


def _patch_user(monkeypatch, user_id: str) -> None:
    async def _get_user_auth(request: Any) -> _FakeAuth:
        return _FakeAuth(user_id)

    monkeypatch.setattr(R, "get_user_auth", _get_user_auth)


def _make_request() -> types.SimpleNamespace:
    """The handler touches request.state for the conversation branch."""
    return types.SimpleNamespace(state=object())


def _make_body(
    conversation_id: str | None, dry_run: bool = False
) -> types.SimpleNamespace:
    # `user_id` here is a DECOY: the wire model has no such field, and the
    # happy-path test asserts the service receives the auth-derived id, not
    # anything smuggled on the body.
    return types.SimpleNamespace(
        repo_path="/workspace/ignored-when-conversation-id-set",
        conversation_id=conversation_id,
        dry_run=dry_run,
        user_id="attacker-controlled-decoy",
    )


def _run(coro):
    return asyncio.new_event_loop().run_until_complete(coro)


# ─── 1. Happy path ──────────────────────────────────────────────────────────

def test_happy_path_uses_auth_user_id_and_persists(
    tmp_path: Path, monkeypatch
) -> None:
    """The service is called with the parsed UUID + AUTH-derived user_id
    (never the body decoy) and dry_run=False; the clean result persists the
    last-sync status file and comes back in the response body."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "auth-user")
    service = _FakeConversationService(ImportResult())
    ctx_calls = _install_fake_config(monkeypatch, service)

    conv_id = str(uuid.uuid4())
    request = _make_request()
    out = _run(R.sync_agent_config(request, _make_body(conv_id)))

    assert len(service.calls) == 1
    kwargs = service.calls[0]
    assert kwargs["conversation_id"] == uuid.UUID(conv_id)
    assert kwargs["user_id"] == "auth-user", (
        "user_id must come from UserAuth, never from the client body"
    )
    assert kwargs["user_id"] != "attacker-controlled-decoy"
    assert kwargs["dry_run"] is False

    # The DI seam received the request's state + the request itself.
    assert ctx_calls == [(request.state, request)]

    assert out["errors"] == []
    status_file = R._last_sync_file("auth-user")
    assert status_file.exists(), "a clean conversation sync must persist"


# ─── 2. Errors result is NOT persisted ──────────────────────────────────────

def test_errors_result_not_persisted(tmp_path: Path, monkeypatch) -> None:
    """A service result carrying errors is returned in the body but must NOT
    write the per-user last-sync status file (stale-error bug)."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "auth-user")
    bad = ImportResult()
    bad.errors.append("sandbox is not running")
    service = _FakeConversationService(bad)
    _install_fake_config(monkeypatch, service)

    out = _run(
        R.sync_agent_config(_make_request(), _make_body(str(uuid.uuid4())))
    )

    assert out["errors"] == ["sandbox is not running"]
    assert not R._last_sync_file("auth-user").exists(), (
        "an errored sync must NOT persist last-sync-status"
    )


# ─── 3. Invalid UUID → 400 ──────────────────────────────────────────────────

def test_invalid_uuid_400(tmp_path: Path, monkeypatch) -> None:
    """A malformed conversation_id fails fast with HTTPException 400 and
    never reaches the conversation service."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "auth-user")
    service = _FakeConversationService(ImportResult())
    _install_fake_config(monkeypatch, service)

    with pytest.raises(R.HTTPException) as excinfo:
        _run(R.sync_agent_config(_make_request(), _make_body("not-a-uuid")))

    assert excinfo.value.status_code == 400
    assert "not-a-uuid" in str(excinfo.value.detail)
    assert service.calls == [], "no service call may happen on a bad UUID"
    assert not R._last_sync_file("auth-user").exists()


# ─── 4. Service missing the method → 500 with clear detail ──────────────────

def test_service_missing_method_500(tmp_path: Path, monkeypatch) -> None:
    """A conversation service lacking import_agent_config_for_conversation
    (an app-server build without the patches-v72 overlay) surfaces a 500
    whose detail names the missing method."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "auth-user")
    _install_fake_config(monkeypatch, _MethodlessService())

    with pytest.raises(R.HTTPException) as excinfo:
        _run(
            R.sync_agent_config(
                _make_request(), _make_body(str(uuid.uuid4()))
            )
        )

    assert excinfo.value.status_code == 500
    detail = str(excinfo.value.detail)
    assert "import_agent_config_for_conversation" in detail
    assert "_MethodlessService" in detail
    assert not R._last_sync_file("auth-user").exists()


# ─── 5. dry_run passthrough never persists ──────────────────────────────────

def test_dry_run_passthrough_never_persists(
    tmp_path: Path, monkeypatch
) -> None:
    """dry_run=True reaches the service unchanged and never persists the
    status file, even for an error-free result."""
    monkeypatch.setenv("OPENHANDS_STATE_DIR", str(tmp_path))
    _patch_user(monkeypatch, "auth-user")
    service = _FakeConversationService(ImportResult())
    _install_fake_config(monkeypatch, service)

    out = _run(
        R.sync_agent_config(
            _make_request(), _make_body(str(uuid.uuid4()), dry_run=True)
        )
    )

    assert len(service.calls) == 1
    assert service.calls[0]["dry_run"] is True
    assert out["errors"] == []
    assert not R._last_sync_file("auth-user").exists(), (
        "dry_run must never persist last-sync-status"
    )
