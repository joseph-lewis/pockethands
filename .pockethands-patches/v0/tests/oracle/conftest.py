"""Pytest conftest for the Learned Oracle (PRD §5) module tests.

Mirrors ``tests/questions/conftest.py``: prepends the v0 overlay root to
``sys.path`` so ``openhands.server.oracle.*`` resolves as a namespace package.
The oracle store/features/calibration/engine modules are pure-stdlib (no
FastAPI / auth), so no app-server stub is needed here.

The shared :func:`users_dir` fixture points the per-user state tree
(``store._users_root`` via the ``OPENHANDS_USERS_DIR`` override, read fresh per
call) at an isolated ``tmp_path`` so every test gets a clean, real on-disk
oracle store with NO cross-test or cross-user bleed — the isolation invariant
(PRD §5, §1.1, AGENTS.md rule 3) is the headline thing these tests defend.
"""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

_V0_ROOT = Path(__file__).resolve().parents[2]
if str(_V0_ROOT) not in sys.path:
    sys.path.insert(0, str(_V0_ROOT))

# Import AFTER the path insert so the overlay package resolves.
from openhands.server.oracle import store as _store  # noqa: E402


@pytest.fixture
def users_dir(tmp_path, monkeypatch):
    """Point the oracle per-user state tree at an isolated tmp directory.

    ``store._users_root()`` reads :data:`store.ENV_USERS_DIR`
    (``OPENHANDS_USERS_DIR``) fresh on every call, so overriding the env var is
    enough to redirect ``decisions.jsonl`` / ``calibration.json`` / ``index/``
    for the whole oracle stack (store, calibration, engine, embeddings) without
    touching ``$HOME``. Returns the root :class:`~pathlib.Path`.
    """
    root = tmp_path / 'users'
    root.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv(_store.ENV_USERS_DIR, str(root))
    return root
