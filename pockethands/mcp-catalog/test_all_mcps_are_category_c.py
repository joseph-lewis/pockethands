"""Regression guard: every catalog MCP is isolation category C (T-MP-9e).

2026-05-27: all 6 MCPs were promoted A/B → category C (one container per
opt-in user) so no per-user state is ever shared across tenants (PRD §1.5
"Catalog YAML isolation hardening", AC-ISO-1). The schema-level validation
lives in ``test_catalog_files.py``; THIS test is the narrow, schema-independent
regression that reads the raw YAML and fails the instant any catalog entry
drops back to ``A``/``B``/``D``.

Asserting on the raw ``isolation.category`` string (not the parsed enum) means
a category downgrade is caught even if the schema layer is later loosened.
"""
from __future__ import annotations

from pathlib import Path

import pytest
import yaml

CATALOG_DIR = Path(__file__).parent

# The catalog ships exactly these 6 MCPs (PRD §1.5). Pinned so the per-file
# sweep can't vacuously pass if a YAML is removed or the glob silently changes.
EXPECTED_CATALOG_FILES = (
    'dbmcp.yml',
    'marionette.yml',
    'mempalace.yml',
    'obsidian.yml',
    'playwright.yml',
    'sentinel.yml',
)

CATALOG_FILES = sorted(p.name for p in CATALOG_DIR.glob('*.yml'))


def _category(filename: str) -> str:
    data = yaml.safe_load((CATALOG_DIR / filename).read_text())
    assert isinstance(data, dict), f"{filename}: top-level YAML is not a mapping"
    isolation = data.get('isolation')
    assert isinstance(isolation, dict), f"{filename}: missing/invalid `isolation:` block"
    return isolation.get('category', '')


def test_catalog_dir_has_expected_yaml_files() -> None:
    """Sanity: the catalog is exactly the 6 PRD §1.5 MCPs, so the per-file
    category sweep below can't pass by silently iterating over fewer files."""
    assert CATALOG_FILES == sorted(EXPECTED_CATALOG_FILES), (
        f"catalog YAML set drifted: found {CATALOG_FILES}, "
        f"expected {sorted(EXPECTED_CATALOG_FILES)}"
    )


@pytest.mark.parametrize('filename', EXPECTED_CATALOG_FILES)
def test_mcp_is_category_c(filename: str) -> None:
    category = _category(filename)
    assert category == 'C', (
        f"{filename}: isolation.category is {category!r}, expected 'C'. "
        f"Every catalog MCP must be category C (one container per opt-in user) "
        f"so no per-user state is shared across tenants (PRD §1.5, AC-ISO-1)."
    )


def test_category_reader_is_not_a_noop() -> None:
    """Positive control: ``_category`` must reflect the real field, so a
    downgrade is actually caught instead of silently passing."""
    assert _category('sentinel.yml') == 'C'
