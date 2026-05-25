"""Pytest conftest for the mcp_community test suite.

Mirrors `tests/mcp_catalog/conftest.py` — prepends the v0 overlay root to
`sys.path` so the `openhands.server.mcp_community.*` packages resolve, and
installs a minimal stub for `openhands.app_server.user_auth.user_auth`
(upstream is absent in this isolated venv; production layers it on at
deploy time). Tests that need a real caller identity monkeypatch
`get_user_auth` on the relevant route module — the stub is only the
import-time fallback.

Provides shared fixtures for the on-disk artefacts every test needs:

  * `tmp_db_path`        — fresh SQLite file under tmp_path + env wired
  * `tmp_catalog_dir`    — fresh catalog dir under tmp_path + env wired
  * `tmp_locks_dir`      — fresh locks dir under tmp_path + env wired
  * `reset_storage`      — drops the storage engine cache between tests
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
    from openhands.server.mcp_community import storage
    from openhands.server.mcp_community.config import DB_PATH_ENV

    db = tmp_path / 'mcp_community' / 'submissions.db'
    monkeypatch.setenv(DB_PATH_ENV, str(db))
    storage.reset_engine_cache()
    yield db
    storage.reset_engine_cache()


@pytest.fixture
def tmp_catalog_dir(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> Path:
    from openhands.server.mcp_community.config import CATALOG_DIR_ENV

    cat = tmp_path / 'mcp-catalog'
    cat.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv(CATALOG_DIR_ENV, str(cat))
    return cat


@pytest.fixture
def tmp_locks_dir(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> Path:
    from openhands.server.mcp_community.config import LOCKS_DIR_ENV

    locks = tmp_path / '.locks'
    locks.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv(LOCKS_DIR_ENV, str(locks))
    return locks


@pytest.fixture
def valid_yaml() -> str:
    """Minimal community-valid submission body — passes both validator passes."""
    return (
        'name: my-cool-mcp\n'
        'image: ghcr.io/me/my-cool-mcp:0.1.0\n'
        'port: 4500\n'
        'description: A cool MCP that does X for Y users in a useful way.\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        '    template: oh-mcp-my-cool-mcp-${user_safe_id}\n'
    )
