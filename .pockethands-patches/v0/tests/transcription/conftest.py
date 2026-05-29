"""Pytest conftest — make the v0 overlay importable for transcription tests.

Same shape as the sibling overlay test suites (e.g. knowledge_health): prepend
the v0 root to sys.path so `openhands.server.transcription...` resolves as a
standalone package, and install a tiny stub for
`openhands.app_server.user_auth.user_auth` so `router.py` imports in unit-test
isolation (upstream is absent in the local Ralph shell). Tests that need FastAPI
guard with `pytest.importorskip('fastapi')`; the pure-Python logic tests
(dictionary isolation, context, backend selection) need neither stub nor FastAPI
and run unconditionally.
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
