"""Marionette capacity: assert there is NO software cap (T-MP-9d).

2026-05-27 — Joseph's full-isolation directive removed the old
`max_concurrent_users: 3` ceiling from `marionette.yml`. Marionette is now a
plain category-C MCP like every other: one container + one dedicated Android
AVD per opt-in user, with NO software ceiling. Real capacity is bounded only by
**Windows-host RAM (~4 GB per AVD)** — when the host runs out of memory the
`windows_bridge` returns HTTP 503 and the per-user category-C action surfaces
that as a transient opt-in failure (same UX as any other bridge error). Scale =
add RAM, not bump a config number.

This test FILE previously asserted the 3-user ceiling + queue/auto-grant
semantics implemented by `mcp_catalog.capacity` (`enforce_capacity`,
`load_capacity_ceilings`, `apply_capacity_statuses`). That whole
capacity-enforcement layer is now obsolete: the cap field is gone from the YAML
and the `capacity.py` module has no production consumer. So the test is
rewritten to lock in the *absence* of a cap:

  1. the YAML's `isolation:` block declares no `resource_limits` and no
     `max_concurrent_users` anywhere (the comment that documents the removal
     is stripped by the YAML parser, so this is a structural check);
  2. the catalog validator (`catalog_schema.validate_file`) validates
     `marionette.yml` clean WITHOUT a cap — i.e. it does not *require* one
     (`resource_limits` is `Optional` and absent);
  3. a minimal cat-C marionette entry with no `resource_limits` block still
     validates, proving the field is genuinely optional, not mandatory;
  4. Marionette stays a category-C / `emulator_avd` / hard-delete-on-optout
     entry — the ephemeral, RAM-bounded shape this no-cap policy assumes.

Anyone who re-introduces a software ceiling (in the YAML or the schema) breaks
these tests, which is the intended guard rail.
"""
from __future__ import annotations

import sys
from pathlib import Path

import yaml

# `marionette.yml` and its isolation-aware validator (`catalog_schema`) live in
# the repo's catalog dir, not the server overlay. Put that dir on sys.path so
# `catalog_schema` imports the same way `pockethands/mcp-catalog/test_catalog_files.py`
# does (it sits beside the schema). __file__ is
# `.pockethands-patches/v0/tests/mcp_catalog/test_marionette_capacity.py`, so the
# repo root is parents[4].
_REPO_ROOT = Path(__file__).resolve().parents[4]
_CATALOG_DIR = _REPO_ROOT / 'pockethands' / 'mcp-catalog'
if str(_CATALOG_DIR) not in sys.path:
    sys.path.insert(0, str(_CATALOG_DIR))

from catalog_schema import (  # noqa: E402  (sys.path set up above)
    CleanupStrategy,
    IsolationCategory,
    PerUserResourceType,
    validate_file,
)

_MARIONETTE_YML = _CATALOG_DIR / 'marionette.yml'


def _find_key(obj: object, key: str) -> bool:
    """True if `key` appears anywhere in a nested dict/list structure."""
    if isinstance(obj, dict):
        if key in obj:
            return True
        return any(_find_key(v, key) for v in obj.values())
    if isinstance(obj, list):
        return any(_find_key(v, key) for v in obj)
    return False


# ─── 1. The YAML declares no software cap ────────────────────────────────────


def test_marionette_yaml_has_no_resource_limits_block() -> None:
    """The `isolation:` block carries no `resource_limits` key (cap removed)."""
    raw = yaml.safe_load(_MARIONETTE_YML.read_text())
    isolation = raw['isolation']
    assert 'resource_limits' not in isolation


def test_marionette_yaml_has_no_max_concurrent_users_anywhere() -> None:
    """`max_concurrent_users` appears nowhere in the parsed YAML.

    Note: the YAML *source* still has a comment explaining the 2026-05-27
    removal, but comments are stripped by `yaml.safe_load`, so the structural
    document must be free of the key.
    """
    raw = yaml.safe_load(_MARIONETTE_YML.read_text())
    assert not _find_key(raw, 'max_concurrent_users')


# ─── 2. The validator does not require a cap ─────────────────────────────────


def test_validator_accepts_marionette_without_a_cap() -> None:
    """`marionette.yml` validates clean even though it declares no cap.

    `IsolationBlock.resource_limits` is `Optional` (defaults to `None`), so the
    validator does not require a ceiling — the absence of one is valid.
    """
    entry, errors = validate_file(_MARIONETTE_YML)
    assert errors == [], errors
    assert entry is not None
    assert entry.isolation.resource_limits is None


def test_schema_treats_resource_limits_as_optional(tmp_path: Path) -> None:
    """A minimal cat-C marionette entry with no `resource_limits` validates.

    Proves the no-cap shape is accepted in general, not just for the one file
    on disk — i.e. the validator genuinely does not mandate a software ceiling.
    """
    p = tmp_path / 'marionette.yml'
    p.write_text(
        'name: marionette\n'
        'image: built-locally\n'
        'build_from: pockethands/mcp-catalog/builds/marionette\n'
        'port: 8930\n'
        'description: Marionette MCP — per-user Android emulator.\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: emulator_avd\n'
        '    template: "AVD_${user_safe_id}_Pixel6API34"\n'
        '  cleanup_on_optout:\n'
        '    strategy: hard_delete_immediate\n'
    )
    entry, errors = validate_file(p)
    assert errors == [], errors
    assert entry is not None
    assert entry.isolation.resource_limits is None


# ─── 3. Marionette keeps its ephemeral, RAM-bounded cat-C shape ──────────────


def test_marionette_is_category_c_emulator_avd_ephemeral() -> None:
    """Marionette is a plain cat-C / emulator-AVD / hard-delete entry.

    This is the shape the no-cap, RAM-bounded policy assumes: one AVD per user,
    deleted immediately on opt-out (emulator state is ephemeral — no archive).
    """
    entry, errors = validate_file(_MARIONETTE_YML)
    assert errors == [], errors
    assert entry.isolation.category == IsolationCategory.C
    assert entry.isolation.per_user_resource is not None
    assert (
        entry.isolation.per_user_resource.type == PerUserResourceType.EMULATOR_AVD
    )
    assert (
        entry.isolation.cleanup_on_optout.strategy
        == CleanupStrategy.HARD_DELETE_IMMEDIATE
    )
