"""Pytest conftest — make the v0 overlay importable for the Ralph tests.

The `.pockethands-patches/v0/openhands/...` tree is layered onto upstream
OpenHands at deploy time. For unit tests we treat it as a standalone package
by prepending the v0 root to `sys.path`. `openhands/` and `openhands/server/`
have no `__init__.py` (PEP 420 namespace packages), so the loader finds the
regular `services/` / `routes/` packages below them.

`ralph_supervisor` imports nothing from upstream OpenHands. The `routes/ralph`
router, however, imports `openhands.app_server.user_auth.user_auth` for its
auth dependency — absent in unit-test isolation — so (like the mcp_catalog /
knowledge_health suites) we register a tiny stub module here so the router
import succeeds. Tests then monkeypatch `get_user_auth` on the router module
itself, so the stub is never executed.
"""
from __future__ import annotations

import sys
import types
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


def _install_user_auth_stub() -> None:
    mod_path = 'openhands.app_server.user_auth.user_auth'
    if mod_path in sys.modules:
        return
    try:
        __import__(mod_path)
        return
    except ImportError:
        pass

    for parent in (
        'openhands.app_server',
        'openhands.app_server.user_auth',
    ):
        if parent not in sys.modules:
            sys.modules[parent] = types.ModuleType(parent)

    stub = types.ModuleType(mod_path)

    class UserAuth:  # type: ignore[no-redef]
        async def get_user_id(self) -> str | None:  # pragma: no cover - stub
            return None

    async def get_user_auth(request):  # pragma: no cover - replaced by tests
        return UserAuth()

    stub.UserAuth = UserAuth  # type: ignore[attr-defined]
    stub.get_user_auth = get_user_auth  # type: ignore[attr-defined]
    sys.modules[mod_path] = stub


_install_user_auth_stub()
