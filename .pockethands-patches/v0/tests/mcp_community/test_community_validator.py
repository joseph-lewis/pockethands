"""Unit tests for the second-pass community validator (PRD §2.5).

The base validator (`mcp_catalog/validator.py`) already covers the
security rules. These tests focus on the community-tier additions:

  1. Image registry allowlist
  2. `built-locally` blocked
  3. Name collision (catalog + pending)
  4. Description ≥ 20 chars
  5. Isolation category in {A, B, C}
  6. env_passthrough names documented in description
"""
from __future__ import annotations

from pathlib import Path

from openhands.server.mcp_community.community_validator import (
    validate_community_yaml,
)


def _valid_body(**overrides: str) -> str:
    fields = {
        'name': 'my-mcp',
        'image': 'ghcr.io/me/my-mcp:0.1.0',
        'port': '4500',
        'description': 'A useful community MCP that does X for Y users.',
        'category': 'C',
    }
    fields.update(overrides)
    return (
        f"name: {fields['name']}\n"
        f"image: {fields['image']}\n"
        f"port: {fields['port']}\n"
        f"description: {fields['description']}\n"
        'isolation:\n'
        f"  category: {fields['category']}\n"
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        f"    template: oh-mcp-{fields['name']}-${{user_safe_id}}\n"
    )


def test_valid_yaml_passes_both_passes(tmp_catalog_dir: Path) -> None:
    parsed, errors = validate_community_yaml(
        _valid_body(), catalog_dir=tmp_catalog_dir, pending_names=set(),
    )
    assert errors == []
    assert parsed is not None
    assert parsed['name'] == 'my-mcp'


def test_invalid_yaml_returns_parse_error(tmp_catalog_dir: Path) -> None:
    parsed, errors = validate_community_yaml(
        ':\n  - bad: [unclosed',
        catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert errors and 'invalid YAML' in errors[0]


def test_non_mapping_yaml_rejected(tmp_catalog_dir: Path) -> None:
    parsed, errors = validate_community_yaml(
        '- just\n- a\n- list\n',
        catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('top-level YAML must be a mapping' in e for e in errors)


def test_disallowed_image_registry_rejected(tmp_catalog_dir: Path) -> None:
    body = _valid_body(image='evil.example.com/foo:v1')
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('does not start with any allowed registry' in e for e in errors)


def test_built_locally_blocked(tmp_catalog_dir: Path) -> None:
    body = _valid_body(image='built-locally')
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any("'built-locally' is not allowed" in e for e in errors)


def test_short_description_rejected(tmp_catalog_dir: Path) -> None:
    body = _valid_body(description='too short')
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('description must be ≥ 20 chars' in e for e in errors)


def test_isolation_category_d_blocked(tmp_catalog_dir: Path) -> None:
    body = _valid_body(category='D')
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('category=' in e and 'D' in e for e in errors)


def test_missing_isolation_block_rejected(tmp_catalog_dir: Path) -> None:
    body = (
        'name: my-mcp\n'
        'image: ghcr.io/me/my-mcp:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
    )
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('isolation' in e for e in errors)


def test_name_collision_with_existing_catalog_entry(
    tmp_catalog_dir: Path,
) -> None:
    (tmp_catalog_dir / 'my-mcp.yml').write_text('name: my-mcp\n')
    parsed, errors = validate_community_yaml(
        _valid_body(), catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('already taken' in e for e in errors)


def test_name_collision_with_pending(tmp_catalog_dir: Path) -> None:
    parsed, errors = validate_community_yaml(
        _valid_body(),
        catalog_dir=tmp_catalog_dir,
        pending_names={'my-mcp'},
    )
    assert parsed is None
    assert any('another pending submission' in e for e in errors)


def test_env_passthrough_must_appear_in_description(
    tmp_catalog_dir: Path,
) -> None:
    body = (
        'name: my-mcp\n'
        'image: ghcr.io/me/my-mcp:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'env_passthrough:\n'
        '  - SECRET_TOKEN\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        '    template: oh-mcp-my-mcp-${user_safe_id}\n'
    )
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any('SECRET_TOKEN' in e for e in errors)


def test_malformed_name_rejected(tmp_catalog_dir: Path) -> None:
    body = _valid_body(name='UPPER-bad')
    parsed, errors = validate_community_yaml(
        body, catalog_dir=tmp_catalog_dir,
    )
    assert parsed is None
    assert any("'name'" in e for e in errors)
