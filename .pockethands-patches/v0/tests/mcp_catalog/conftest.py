"""Pytest conftest — make the v0 overlay importable.

The `.pockethands-patches/v0/openhands/...` tree is layered onto upstream
OpenHands at deploy time. For unit tests we treat it as a standalone package
by prepending the v0 root to sys.path. `openhands/` and `openhands/server/`
have no `__init__.py` (they are PEP 420 namespace packages), so the loader
finds the regular `mcp_catalog/` package below them.

Production at runtime layers this overlay on top of upstream OpenHands, which
provides `openhands.app_server.user_auth.user_auth`. In unit-test isolation
upstream is absent — we register a tiny stub module so the router import
succeeds. Tests then monkeypatch `get_user_auth` on the router module itself,
so this stub is never executed.
"""
from __future__ import annotations

import sys
import types
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))


def _install_user_auth_stub() -> None:
    """Stub `openhands.app_server.user_auth.user_auth` for unit tests.

    Only installs if upstream OpenHands isn't already importable (production
    deploy provides the real module via the overlay layering — never
    overridden)."""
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


def pytest_configure(config):
    config.addinivalue_line(
        'markers',
        'integration: tests that exercise the reconciler with a fake or real docker runner',
    )
    config.addinivalue_line(
        'markers',
        'deprecated: tests for legacy modules with no active consumers (e.g. '
        'category-A/B per-user actions after the 2026-05-27 A→C promotion); kept '
        'passing so the code is known-good if a future MCP ever needs it',
    )
