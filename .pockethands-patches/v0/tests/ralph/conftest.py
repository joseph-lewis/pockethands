"""Pytest conftest — make the v0 overlay importable for the Ralph tests.

The `.pockethands-patches/v0/openhands/...` tree is layered onto upstream
OpenHands at deploy time. For unit tests we treat it as a standalone package
by prepending the v0 root to `sys.path`. `openhands/` and `openhands/server/`
have no `__init__.py` (PEP 420 namespace packages), so the loader finds the
regular `services/` package below them.

`ralph_supervisor` imports nothing from upstream OpenHands, so — unlike the
mcp_catalog / knowledge_health suites — no user-auth stub is needed here.
"""
from __future__ import annotations

import sys
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))
