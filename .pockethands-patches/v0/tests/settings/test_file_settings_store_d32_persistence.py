"""D3.2 regression tests for MCP opt-in persistence across fresh settings GETs.

The install→refresh bug was a path split: POST /mcp_opt_ins wrote one user's
settings file, while GET /api/v1/settings read a different path for the same
identity. These tests exercise FileSettingsStore's read-path resolver directly
with a minimal in-memory FileStore so they stay fast and do not need the full
OpenHands app boot.
"""
from __future__ import annotations

import sys
import types

import pytest

# The patch overlay test harness does not include upstream's FileStore module.
# Stub just enough for importing FileSettingsStore's helper functions.
_file_store_pkg = types.ModuleType("openhands.app_server.file_store")
_file_store_files = types.ModuleType("openhands.app_server.file_store.files")
_file_store_files.FileStore = object
sys.modules.setdefault("openhands.app_server.file_store", _file_store_pkg)
sys.modules.setdefault("openhands.app_server.file_store.files", _file_store_files)

_settings_models = types.ModuleType("openhands.app_server.settings.settings_models")
_settings_models.Settings = object
sys.modules.setdefault("openhands.app_server.settings.settings_models", _settings_models)

_settings_store = types.ModuleType("openhands.app_server.settings.settings_store")
_settings_store.SettingsStore = object
sys.modules.setdefault("openhands.app_server.settings.settings_store", _settings_store)

_async_utils = types.ModuleType("openhands.app_server.utils.async_utils")
async def _call_sync_from_async(func, *args, **kwargs):
    return func(*args, **kwargs)
_async_utils.call_sync_from_async = _call_sync_from_async
sys.modules.setdefault("openhands.app_server.utils.async_utils", _async_utils)

from openhands.app_server.settings.file_settings_store import (  # noqa: E402
    _resolve_existing_settings_path,
    _settings_paths_for_user,
)


class _MemoryFileStore:
    def __init__(self, files: dict[str, str] | None = None) -> None:
        self.files = dict(files or {})

    def read(self, path: str) -> str:
        if path not in self.files:
            raise FileNotFoundError(path)
        return self.files[path]

    def write(self, path: str, content: str) -> None:
        self.files[path] = content


@pytest.mark.asyncio
async def test_fresh_get_resolves_production_nested_colon_path() -> None:
    """POST writes nested raw-id layout; fresh GET must resolve that same file."""
    user_id = "github:224364721"
    nested_path = "users/github:224364721/settings.json"
    store = _MemoryFileStore({nested_path: '{"agent_settings":{"mcp_opt_ins":["mempalace"]}}'})

    assert await _resolve_existing_settings_path(store, user_id) == nested_path


@pytest.mark.asyncio
async def test_fresh_get_preserves_legacy_flat_opt_in_safe_path() -> None:
    """Existing flat files remain readable instead of being forked to nested."""
    user_id = "github:224364721"
    flat_path = "users/github-224364721.json"
    store = _MemoryFileStore({flat_path: '{"agent_settings":{"mcp_opt_ins":["mempalace"]}}'})

    assert await _resolve_existing_settings_path(store, user_id) == flat_path


@pytest.mark.asyncio
async def test_fresh_get_falls_back_to_underscore_flat_path() -> None:
    """Very old colon-to-underscore settings files stay readable."""
    user_id = "github:224364721"
    underscore_path = "users/github_224364721.json"
    store = _MemoryFileStore({underscore_path: '{"agent_settings":{"mcp_opt_ins":["mempalace"]}}'})

    assert await _resolve_existing_settings_path(store, user_id) == underscore_path


@pytest.mark.asyncio
async def test_missing_user_defaults_to_canonical_nested_path() -> None:
    user_id = "github:224364721"
    store = _MemoryFileStore()

    assert await _resolve_existing_settings_path(store, user_id) == "users/github:224364721/settings.json"


@pytest.mark.asyncio
async def test_two_user_isolation_paths_do_not_overlap() -> None:
    user_a = "github:224364721"
    user_b = "github:987654321"
    path_a = "users/github:224364721/settings.json"
    path_b = "users/github:987654321/settings.json"
    store = _MemoryFileStore({
        path_a: '{"agent_settings":{"mcp_opt_ins":["mempalace"]}}',
        path_b: '{"agent_settings":{"mcp_opt_ins":[]}}',
    })

    assert await _resolve_existing_settings_path(store, user_a) == path_a
    assert await _resolve_existing_settings_path(store, user_b) == path_b
    assert path_a != path_b


def test_candidate_path_order_matches_opt_in_write_then_legacy_fallbacks() -> None:
    assert _settings_paths_for_user("github:224364721") == [
        "users/github:224364721/settings.json",
        "users/github-224364721.json",
        "users/github_224364721.json",
    ]
