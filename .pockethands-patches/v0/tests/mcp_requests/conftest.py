"""Pytest conftest for the mcp_requests test suite.

Mirrors `tests/billing/conftest.py` — prepends the v0 overlay root to
`sys.path` so `openhands.server.mcp_requests.*` packages resolve, and points
the storage layer at a throwaway SQLite file under `tmp_path`.

Also installs a minimal stub for `openhands.app_server.user_auth.user_auth`
(upstream is absent in this isolated venv; production layers it on at deploy
time) so the route tests can import + monkeypatch `get_user_auth` — same
pattern as `tests/mcp_community/conftest.py`.
"""
from __future__ import annotations

import sys
import types
from pathlib import Path
from typing import Iterator

import pytest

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

    for parent in ('openhands.app_server', 'openhands.app_server.user_auth'):
        if parent not in sys.modules:
            sys.modules[parent] = types.ModuleType(parent)

    stub = types.ModuleType(mod_path)

    class UserAuth:
        async def get_user_id(self) -> str | None:  # pragma: no cover - stub
            return None

    async def get_user_auth(request):  # pragma: no cover - replaced in tests
        return UserAuth()

    stub.UserAuth = UserAuth  # type: ignore[attr-defined]
    stub.get_user_auth = get_user_auth  # type: ignore[attr-defined]
    sys.modules[mod_path] = stub


_install_user_auth_stub()


@pytest.fixture
def tmp_db_path(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> Iterator[Path]:
    from openhands.server.mcp_requests import storage
    from openhands.server.mcp_requests.config import DB_PATH_ENV

    db = tmp_path / 'mcp_requests' / 'mcp_requests.db'
    monkeypatch.setenv(DB_PATH_ENV, str(db))
    storage.reset_engine_cache()
    yield db
    storage.reset_engine_cache()
