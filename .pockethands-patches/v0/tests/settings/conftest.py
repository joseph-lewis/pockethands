"""Pytest conftest — make the v0 overlay importable.

Mirrors the conftest in tests/mcp_catalog: prepends the v0 root to sys.path
so `openhands.app_server.agent_settings_part2` resolves via PEP 420 namespace
packages (no __init__.py in openhands/ or openhands/app_server/).
"""
from __future__ import annotations

import sys
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))
