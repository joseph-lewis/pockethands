"""Unit tests for catalog_schema (T-AP2-Y2).

Covers: valid full entry + 5 error paths from the tracker spec
(missing category, unknown category, bad per_user_resource type,
traversal-bait template, unknown top-level field). Plus a category-D
sanity test that per_user_resource must be absent for stateless MCPs.
"""
from __future__ import annotations

from pathlib import Path

from catalog_schema import (
    CatalogEntrySchema,
    IsolationCategory,
    PerUserResourceType,
    validate_file,
)


def _write(tmp_path: Path, name: str, body: str) -> Path:
    p = tmp_path / name
    p.write_text(body)
    return p


VALID_OBSIDIAN = """\
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3010
description: Obsidian Local REST API bridge
env_passthrough:
  - OBSIDIAN_API_KEY
isolation:
  category: A
  per_user_resource:
    type: vault_dir
    template: "vaults/${user_safe_id}Default"
    seed_from: "templates/empty-vault"
  request_headers_template:
    X-Vault-Path: "/vaults/${user_safe_id}Default"
  cleanup_on_optout:
    strategy: archive_then_delete
    archive_days: 7
"""


def test_valid_full_entry(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', VALID_OBSIDIAN)
    entry, errors = validate_file(p)
    assert errors == []
    assert isinstance(entry, CatalogEntrySchema)
    assert entry.isolation.category == IsolationCategory.A
    assert entry.isolation.per_user_resource is not None
    assert entry.isolation.per_user_resource.type == PerUserResourceType.VAULT_DIR


def test_missing_category(tmp_path: Path) -> None:
    body = """\
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3010
description: Obsidian Local REST API bridge
isolation:
  per_user_resource:
    type: vault_dir
    template: "vaults/${user_safe_id}Default"
  cleanup_on_optout:
    strategy: archive_then_delete
    archive_days: 7
"""
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('isolation.category' in e for e in errors), errors


def test_unknown_category(tmp_path: Path) -> None:
    body = VALID_OBSIDIAN.replace('category: A', 'category: Z')
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('isolation.category' in e for e in errors), errors


def test_bad_per_user_resource_type(tmp_path: Path) -> None:
    body = VALID_OBSIDIAN.replace('type: vault_dir', 'type: hyperdrive_partition')
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('per_user_resource.type' in e for e in errors), errors


def test_traversal_bait_template(tmp_path: Path) -> None:
    body = VALID_OBSIDIAN.replace(
        'template: "vaults/${user_safe_id}Default"',
        'template: "vaults/${user_safe_id}/../../etc/passwd"',
    )
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('traversal' in e.lower() for e in errors), errors


def test_unknown_top_level_field(tmp_path: Path) -> None:
    body = VALID_OBSIDIAN + 'privileged: true\n'
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('privileged' in e and 'extra' in e.lower() for e in errors), errors


def test_category_d_rejects_per_user_resource(tmp_path: Path) -> None:
    body = """\
name: shadcn
image: example/shadcn-mcp:1.0.0
port: 9000
description: shadcn UI component registry — stateless
isolation:
  category: D
  per_user_resource:
    type: vault_dir
    template: "vaults/${user_safe_id}Default"
"""
    entry, errors = validate_file(_write(tmp_path, 'shadcn.yml', body))
    assert entry is None
    assert any('category D' in e for e in errors), errors


def test_unknown_template_variable_rejected(tmp_path: Path) -> None:
    # Uppercase / unusual-char variants must ALL be caught — a regex that only
    # matched lowercase identifiers would silently accept ${ADMIN_TOKEN} and
    # defeat the security claim.
    body = VALID_OBSIDIAN.replace(
        'template: "vaults/${user_safe_id}Default"',
        'template: "vaults/${ADMIN_TOKEN}/data"',
    )
    entry, errors = validate_file(_write(tmp_path, 'obsidian.yml', body))
    assert entry is None
    assert any('ADMIN_TOKEN' in e for e in errors), errors
