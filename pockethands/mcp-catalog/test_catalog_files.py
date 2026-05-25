"""Validate the 5 existing catalog YAMLs against the Part 2 schema (T-AP2-Y1).

Each YAML must load cleanly through `catalog_schema.validate_file` after the
`isolation:` block lands. One test per file plus a parameterized sanity sweep
so a single regression points at the offender directly.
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
]


@pytest.mark.parametrize('filename', EXISTING_CATALOG_FILES)
def test_existing_catalog_file_validates(filename: str) -> None:
    path = CATALOG_DIR / filename
    entry, errors = validate_file(path)
    assert errors == [], f"{filename}: {errors}"
    assert isinstance(entry, CatalogEntrySchema)
    assert entry.isolation is not None


def test_sentinel_category_a_prefix() -> None:
    entry, errors = validate_file(CATALOG_DIR / 'sentinel.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.A
    assert entry.isolation.per_user_resource is not None
    assert entry.isolation.per_user_resource.type == PerUserResourceType.SENTINEL_PROJECT_PREFIX
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.SENTINEL_SOFT_DELETE


def test_obsidian_category_a_vault_dir() -> None:
    entry, errors = validate_file(CATALOG_DIR / 'obsidian.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.A
    assert entry.isolation.per_user_resource.type == PerUserResourceType.VAULT_DIR
    assert '${user_safe_id}' in entry.isolation.per_user_resource.template
    headers = entry.isolation.request_headers_template or {}
    assert 'X-Vault-Path' in headers
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.ARCHIVE_THEN_DELETE
    assert entry.isolation.cleanup_on_optout.archive_days == 7


def test_mempalace_category_a_sqlite() -> None:
    entry, errors = validate_file(CATALOG_DIR / 'mempalace.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.A
    assert entry.isolation.per_user_resource.type == PerUserResourceType.SQLITE_FILE
    assert entry.isolation.per_user_resource.template.endswith('palace.db')
    assert '${user_safe_id}' in entry.isolation.per_user_resource.template
    headers = entry.isolation.request_headers_template or {}
    assert headers.get('X-User-Id') == '${user_safe_id}'
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.ARCHIVE_THEN_DELETE
    assert entry.isolation.cleanup_on_optout.archive_days == 7


def test_dbmcp_category_b_per_project_container() -> None:
    entry, errors = validate_file(CATALOG_DIR / 'dbmcp.yml')
    assert errors == []
    assert entry.isolation.category == IsolationCategory.B
    assert (
        entry.isolation.per_user_resource.type
        == PerUserResourceType.CONTAINER_PER_USER_PER_PROJECT
    )
    assert entry.isolation.port_allocation is not None
    lo, hi = entry.isolation.port_allocation.range
    assert (lo, hi) == (5000, 5999)
    assert entry.isolation.cleanup_on_optout.strategy == CleanupStrategy.HARD_DELETE_IMMEDIATE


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
