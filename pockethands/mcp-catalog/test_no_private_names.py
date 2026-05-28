"""Regression guard: no private project names leak into catalog descriptions (T-MP-3).

The catalog YAMLs are public-facing — each ``description:`` is rendered verbatim
on the MCP catalog row (``mcp_catalog_screen.dart``). Before this PRD, ``dbmcp.yml``
read "SQL Server bridge for MVR / Hub2One / project DBs", exposing Joseph-private
project names to every public user (PRD §1 Problem A, AC-CAT-2).

T-MP-1/T-MP-2 scrubbed those names. This test fails if any of them ever creep back
into a catalog YAML ``description:`` field. It mirrors the deny-list from T-MP-2 and
the ``git grep`` verification in AC-CAT-2. Matching is case-insensitive so a
lowercase reintroduction (e.g. "bigsms") is caught too.
"""
from __future__ import annotations

from pathlib import Path

import pytest
import yaml

CATALOG_DIR = Path(__file__).parent

# Private project / owner names that must never appear in a public-facing
# catalog description. Verbatim from T-MP-2 / AC-CAT-2.
DENY_LIST = (
    'alerc8',
    'MVR',
    'Hub2One',
    'MVRAssist',
    'joseph-lewis',
    'BIGSMS',
)

CATALOG_FILES = sorted(p.name for p in CATALOG_DIR.glob('*.yml'))


def _description(filename: str) -> str:
    data = yaml.safe_load((CATALOG_DIR / filename).read_text())
    assert isinstance(data, dict), f"{filename}: top-level YAML is not a mapping"
    desc = data.get('description', '')
    return desc if isinstance(desc, str) else ''


def _hits(text: str) -> list[str]:
    lowered = text.lower()
    return [name for name in DENY_LIST if name.lower() in lowered]


def test_catalog_dir_has_yaml_files() -> None:
    """Sanity: if the glob ever returns nothing the per-file sweep would vacuously pass."""
    assert CATALOG_FILES, f"no *.yml files found under {CATALOG_DIR}"


@pytest.mark.parametrize('filename', CATALOG_FILES)
def test_description_has_no_private_names(filename: str) -> None:
    hits = _hits(_description(filename))
    assert not hits, (
        f"{filename}: description contains private name(s) {hits} from the deny-list. "
        f"Catalog descriptions are public-facing — use generic wording (AC-CAT-2)."
    )


def test_deny_list_detection_is_not_a_noop() -> None:
    """Positive control: the matcher must actually catch a planted private name,
    so this regression test can't silently rot into a pass-everything no-op."""
    assert _hits('SQL Server bridge for MVR / Hub2One / project DBs') == ['MVR', 'Hub2One']
    assert _hits('a clean public description') == []
