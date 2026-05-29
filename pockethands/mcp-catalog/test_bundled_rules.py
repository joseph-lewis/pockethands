"""T15 (PRD §5.3): each default MCP's YAML resolves a readable bundled rule file.

PRD §5.3 says every default-ON catalog MCP gains a bundled microagent rule at
`pockethands/mcp-catalog/rules/<name>.md`, referenced from the YAML's optional
`bundled_rules:` field. dbmcp is default-OFF (§5.1.1) and has no bundled rule
until a user opts in, so it must NOT declare `bundled_rules`.

These tests prove the wiring: the field parses through the schema, every
declared path resolves to a readable non-empty file under the catalog tree, the
five default MCPs each declare exactly their own rule, and dbmcp declares none.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from catalog_schema import validate_file

CATALOG_DIR = Path(__file__).parent

# The five general-purpose MCPs that are default-ON (§5.1) and therefore ship a
# bundled usage rule. dbmcp is intentionally excluded (default-OFF, §5.1.1).
DEFAULT_ON_MCPS = ['sentinel', 'obsidian', 'mempalace', 'playwright', 'marionette']


@pytest.mark.parametrize('name', DEFAULT_ON_MCPS)
def test_default_mcp_resolves_readable_rule(name: str) -> None:
    entry, errors = validate_file(CATALOG_DIR / f'{name}.yml')
    assert errors == [], f"{name}.yml: {errors}"
    assert entry is not None
    assert entry.bundled_rules, f"{name}.yml must declare bundled_rules"
    for rel in entry.bundled_rules:
        rule_path = CATALOG_DIR / rel
        assert rule_path.is_file(), f"{name}: {rel} does not resolve to a file"
        text = rule_path.read_text(encoding='utf-8')
        assert text.strip(), f"{name}: {rel} is empty"


@pytest.mark.parametrize('name', DEFAULT_ON_MCPS)
def test_default_mcp_declares_its_own_rule(name: str) -> None:
    entry, errors = validate_file(CATALOG_DIR / f'{name}.yml')
    assert errors == []
    assert entry.bundled_rules == [f'rules/{name}.md']


def test_dbmcp_has_no_bundled_rule() -> None:
    # dbmcp is default-OFF (§5.1.1): its rule simply never exists until opt-in.
    entry, errors = validate_file(CATALOG_DIR / 'dbmcp.yml')
    assert errors == []
    assert not entry.bundled_rules


def test_bundled_rules_traversal_rejected(tmp_path: Path) -> None:
    # A catalog typo must never reference a file outside the catalog tree.
    body = (
        'name: evil\n'
        'image: built-locally\n'
        'build_from: pockethands/mcp-catalog/builds/evil\n'
        'port: 9999\n'
        'description: traversal-bait bundled_rules\n'
        'bundled_rules:\n'
        '  - rules/../../../etc/passwd.md\n'
        'isolation:\n'
        '  category: D\n'
    )
    p = tmp_path / 'evil.yml'
    p.write_text(body)
    entry, errors = validate_file(p)
    assert entry is None
    assert any('traversal' in e.lower() for e in errors), errors


def test_bundled_rules_must_be_under_rules_dir(tmp_path: Path) -> None:
    body = (
        'name: evil\n'
        'image: built-locally\n'
        'build_from: pockethands/mcp-catalog/builds/evil\n'
        'port: 9999\n'
        'description: out-of-rules bundled_rules\n'
        'bundled_rules:\n'
        '  - other/sentinel.md\n'
        'isolation:\n'
        '  category: D\n'
    )
    p = tmp_path / 'evil.yml'
    p.write_text(body)
    entry, errors = validate_file(p)
    assert entry is None
    assert any('rules/' in e for e in errors), errors
