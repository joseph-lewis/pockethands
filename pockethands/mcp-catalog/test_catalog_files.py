"""Validate the 6 existing catalog YAMLs against the Part 2 schema (T-AP2-Y1).

Each YAML must load cleanly through `catalog_schema.validate_file` after the
`isolation:` block lands. One test per file plus a parameterized sanity sweep
so a single regression points at the offender directly.

2026-05-27 (T-MP-9a): all 6 MCPs were promoted A/B → category C (one container
per opt-in user). The per-MCP assertions below were updated from the old cat-A/B
shape to the cat-C shape, and `marionette.yml` was added to the sweep so all 6
files validate clean. The validator (`catalog_schema.py`) gained the cat-C
fields (`vault_dir_template`, `vault_seed_from`, `volume_template`) and cleanup
strategies (`container_hard_then_{vault,volume,secrets}_archive`) the new YAMLs use.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from catalog_schema import (
    CatalogEntrySchema,
    CleanupStrategy,
    IsolationCategory,
    PerUserResourceType,
    validate_file,
)

CATALOG_DIR = Path(__file__).parent

EXISTING_CATALOG_FILES = [
    'sentinel.yml',
    'obsidian.yml',
    'mempalace.yml',
    'dbmcp.yml',
    'playwright.yml',
    'marionette.yml',
]


@pytest.mark.parametrize('filename', EXISTING_CATALOG_FILES)
def test_existing_catalog_file_validates(filename: str) -> None:
    path = CATALOG_DIR / filename
    entry, errors = validate_file(path)
    assert errors == [], f"{filename}: {errors}"
    assert isinstance(entry, CatalogEntrySchema)
    assert entry.isolation is not None


def test_sentinel_category_c_per_user_container() -> None:
    # Promoted A → C (2026-05-27): per-user sentinel container, private SQLite DB,
    # no more shared `oh-mcp-sentinel` + cross-user prefix juggling.
    entry, errors = validate_file(CATALOG_DIR / 'sentinel.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.C
    assert entry.isolation.per_user_resource is not None
    assert entry.isolation.per_user_resource.type == PerUserResourceType.CONTAINER_PER_USER
    assert entry.isolation.per_user_resource.template == 'oh-mcp-sentinel-${user_safe_id}'
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.HARD_DELETE_IMMEDIATE


def test_obsidian_category_c_vault_container() -> None:
    # Promoted A → C (2026-05-27): per-user obsidian-mcp container talking to the
    # user's own Windows-host vault dir; vault archived 7 days on opt-out.
    entry, errors = validate_file(CATALOG_DIR / 'obsidian.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.C
    assert entry.isolation.per_user_resource.type == PerUserResourceType.CONTAINER_PER_USER
    assert entry.isolation.per_user_resource.template == 'oh-mcp-obsidian-${user_safe_id}'
    assert '${user_safe_id}' in entry.isolation.per_user_resource.vault_dir_template
    assert entry.isolation.per_user_resource.vault_seed_from is not None
    assert (
        entry.isolation.cleanup_on_optout.strategy
        == CleanupStrategy.CONTAINER_HARD_THEN_VAULT_ARCHIVE
    )
    assert entry.isolation.cleanup_on_optout.archive_days == 7


def test_mempalace_category_c_volume_container() -> None:
    # Promoted A → C (2026-05-27): per-user mempalace container + per-user named
    # volume; resolves the shared chroma.sqlite3 limitation (one user per process).
    entry, errors = validate_file(CATALOG_DIR / 'mempalace.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.C
    assert entry.isolation.per_user_resource.type == PerUserResourceType.CONTAINER_PER_USER
    assert entry.isolation.per_user_resource.template == 'oh-mcp-mempalace-${user_safe_id}'
    assert (
        entry.isolation.per_user_resource.volume_template
        == 'oh-mcp-mempalace-${user_safe_id}-data'
    )
    assert (
        entry.isolation.cleanup_on_optout.strategy
        == CleanupStrategy.CONTAINER_HARD_THEN_VOLUME_ARCHIVE
    )
    assert entry.isolation.cleanup_on_optout.archive_days == 7


def test_dbmcp_category_c_per_user_container() -> None:
    # Promoted B → C (2026-05-27): one container per user serving N target DBs via
    # the per-user `DBMCP_TARGETS` .env; secrets dir archived 7 days on opt-out.
    entry, errors = validate_file(CATALOG_DIR / 'dbmcp.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.C
    assert entry.isolation.per_user_resource.type == PerUserResourceType.CONTAINER_PER_USER
    assert entry.isolation.per_user_resource.template == 'oh-mcp-dbmcp-${user_safe_id}'
    assert entry.isolation.port_allocation is not None
    lo, hi = entry.isolation.port_allocation.range
    assert (lo, hi) == (5000, 5099)
    assert (
        entry.isolation.cleanup_on_optout.strategy
        == CleanupStrategy.CONTAINER_HARD_THEN_SECRETS_ARCHIVE
    )
    assert entry.isolation.cleanup_on_optout.archive_days == 7


def test_playwright_category_c_per_user_container() -> None:
    entry, errors = validate_file(CATALOG_DIR / 'playwright.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.C
    assert (
        entry.isolation.per_user_resource.type
        == PerUserResourceType.CONTAINER_PER_USER
    )
    assert entry.isolation.per_user_resource.template == 'oh-mcp-playwright-${user_safe_id}'
    assert entry.isolation.port_allocation is not None
    assert entry.isolation.port_allocation.range == (6000, 6099)
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.HARD_DELETE_IMMEDIATE
