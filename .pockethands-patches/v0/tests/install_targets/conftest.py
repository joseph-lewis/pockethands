"""Pytest conftest — make the v0 overlay importable for the install-targets tests.

Mirrors `tests/apk_build/conftest.py`: the `.pockethands-patches/v0/openhands/...`
tree is layered onto upstream OpenHands at deploy time; for unit tests we treat
it as a standalone package by prepending the v0 root to `sys.path`. The PURE
flow module (`install_targets_flow.py`) imports ZERO web framework, so these
tests run on the Mac dev box with no FastAPI installed.
"""
from __future__ import annotations

import sys
from pathlib import Path

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))
