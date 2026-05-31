"""Pytest conftest — make the v0 overlay importable for the presence tests.

Mirrors `tests/questions/conftest.py`: prepends the v0 root to `sys.path` so
`openhands.server.presence.*` resolves as a namespace package, and installs a
tiny stub for `openhands.app_server.user_auth.user_auth` (absent in unit-test
isolation; production layers the real module via the overlay). The route tests
monkeypatch `get_user_auth` on the router module directly, so the stub body is
never executed.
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
