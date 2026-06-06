"""Acceptance gate: the Generic Inbound Webhook Notify PRD is **notify-only** —
it does NOT touch the `agent_config_import` pipeline.

PRD: `.ralph/prd.md` (Generic Inbound Webhook Notify) §0 ("What this PRD does
NOT do"), which states config-sync for cloud builders is explicitly out of
scope, and §8 acceptance criterion #6 ("`agent_config_import` is untouched
(this PRD is notify-only)").

The webhook PRD's entire production footprint lives under
`openhands/server/push/` (the new `InboundWebhook` model + `/notify/hook`
routes + a `dispatcher` source-label fallback). None of that work has any
business reaching into the agent-config import/sync pipeline
(`openhands/server/agent_config_import/`). This module pins that from two
angles so a future drift that wires notify into config-import — or breaks the
import package as collateral — fails loudly:

A. **No coupling (the regression vector).** The notify production modules the
   PRD created/edited (`push/models.py`, `push/notify_routes.py`,
   `push/dispatcher.py`) contain NO reference to `agent_config_import` — no
   import, no string mention. Symmetrically, the `agent_config_import` modules
   contain NO reference to the new inbound-webhook surface. The two subsystems
   stay decoupled.

B. **agent_config_import intact.** The package still parses (py_compile) and
   imports cleanly, and its documented public surface
   (`import_agent_config_from_repo`, `classify_mcp_entry`, `parse_mcp_json`,
   `import_into_user_namespace`, the FastAPI `router`) is present — proving the
   notify PRD did not break the config-import pipeline as a side effect.

Pure static + import-level checks: no Firebase, no real JWT, no network, no
production code touched.
"""
from __future__ import annotations

import importlib
import py_compile
from pathlib import Path

import pytest

# v0 overlay root (…/.pockethands-patches/v0) — conftest already prepends it to
# sys.path, but we also need it to locate source files on disk for scanning.
_V0_ROOT = Path(__file__).resolve().parents[2]

# The production modules this PRD created or edited (its full server footprint).
_NOTIFY_PROD_MODULES = (
    _V0_ROOT / 'openhands' / 'server' / 'push' / 'models.py',
    _V0_ROOT / 'openhands' / 'server' / 'push' / 'notify_routes.py',
    _V0_ROOT / 'openhands' / 'server' / 'push' / 'dispatcher.py',
)

# The agent-config import pipeline the PRD must leave untouched.
_AGENT_CONFIG_PKG_DIR = _V0_ROOT / 'openhands' / 'server' / 'agent_config_import'
_AGENT_CONFIG_MODULES = (
    _AGENT_CONFIG_PKG_DIR / '__init__.py',
    _AGENT_CONFIG_PKG_DIR / 'core.py',
    _AGENT_CONFIG_PKG_DIR / 'router.py',
)


# --------------------------------------------------------------------------
# A. No coupling between the notify PRD and the config-import pipeline
# --------------------------------------------------------------------------
@pytest.mark.parametrize('mod_path', _NOTIFY_PROD_MODULES, ids=lambda p: p.name)
def test_notify_modules_do_not_reference_agent_config_import(mod_path: Path) -> None:
    """No notify production module mentions `agent_config_import` at all.

    A bare substring scan is the strongest possible decoupling assertion: it
    catches an `import`, a `from … import`, a dotted attribute access, and even
    a stray string literal — any of which would mean the notify-only fence in
    §0 was crossed.
    """
    assert mod_path.exists(), f'expected notify module missing: {mod_path}'
    source = mod_path.read_text(encoding='utf-8')
    assert 'agent_config_import' not in source, (
        f'{mod_path.name} references agent_config_import — the webhook PRD must '
        f'be notify-only (PRD §0 / §8 acceptance #6).'
    )


@pytest.mark.parametrize('mod_path', _AGENT_CONFIG_MODULES, ids=lambda p: p.name)
def test_agent_config_import_does_not_reference_inbound_webhooks(mod_path: Path) -> None:
    """Symmetric guard: the config-import pipeline never reaches into the new
    inbound-webhook surface (no reverse coupling)."""
    assert mod_path.exists(), f'expected agent_config_import module missing: {mod_path}'
    source = mod_path.read_text(encoding='utf-8')
    for needle in ('InboundWebhook', 'inbound_webhooks', '/notify/hook', 'notify_routes'):
        assert needle not in source, (
            f'{mod_path.name} references {needle!r} — the config-import pipeline '
            f'must stay decoupled from the notify webhook feature.'
        )


# --------------------------------------------------------------------------
# B. agent_config_import is intact (parses, imports, public surface present)
# --------------------------------------------------------------------------
@pytest.mark.parametrize('mod_path', _AGENT_CONFIG_MODULES, ids=lambda p: p.name)
def test_agent_config_import_modules_still_compile(mod_path: Path) -> None:
    """Every agent_config_import module still parses — the PRD did not leave it
    syntactically broken as collateral."""
    assert mod_path.exists(), f'expected agent_config_import module missing: {mod_path}'
    # Raises py_compile.PyCompileError on a syntax error.
    py_compile.compile(str(mod_path), doraise=True)


def test_agent_config_import_core_public_surface_present() -> None:
    """`core` imports cleanly and still exposes its documented public API."""
    core = importlib.import_module('openhands.server.agent_config_import.core')
    for symbol in (
        'import_agent_config_from_repo',
        'import_into_user_namespace',
        'classify_mcp_entry',
        'parse_mcp_json',
        'ImportResult',
    ):
        assert hasattr(core, symbol), (
            f'agent_config_import.core lost public symbol {symbol!r} — the '
            f'notify PRD must not have altered the config-import pipeline.'
        )


def test_agent_config_import_router_endpoints_intact() -> None:
    """The config-import FastAPI router still declares its `APIRouter` plus the
    two documented admin endpoints (`/sync`, `/last-sync-status`).

    We assert at the source level rather than importing the module: `router.py`
    pulls the full `openhands.app_server` DI graph (settings/file-store), which
    is intentionally absent in unit-test isolation. py_compile already proves
    the module parses; this proves its public route surface is unchanged.
    """
    source = (_AGENT_CONFIG_PKG_DIR / 'router.py').read_text(encoding='utf-8')
    assert 'APIRouter(' in source, 'config-import router no longer defines an APIRouter'
    assert '.post("/sync")' in source, 'config-import lost its POST /sync endpoint'
    assert '.get("/last-sync-status")' in source, (
        'config-import lost its GET /last-sync-status endpoint'
    )
