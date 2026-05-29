"""Pytest conftest for the mcp_requests test suite.

Mirrors `tests/billing/conftest.py` — prepends the v0 overlay root to
`sys.path` so `openhands.server.mcp_requests.*` packages resolve, and points
the storage layer at a throwaway SQLite file under `tmp_path`.
"""
from __future__ import annotations

import sys
from pathlib import Path
from typing import Iterator

import pytest

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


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
