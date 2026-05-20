"""Pytest conftest — make the v0 overlay importable.

The `.pockethands-patches/v0/openhands/...` tree is layered onto upstream
OpenHands at deploy time. For unit tests we treat it as a standalone package
by prepending the v0 root to sys.path. `openhands/` and `openhands/server/`
have no `__init__.py` (they are PEP 420 namespace packages), so the loader
finds the regular `agent_config_import/` package below them.
"""
from __future__ import annotations

import sys
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[4]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))
