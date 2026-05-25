"""Community-tier validator — second pass over a submitted MCP YAML.

The base validator (`openhands.server.mcp_catalog.validator.validate_file`)
already enforces the SECURITY rules — no privileged, no host mounts,
no `:latest`, etc. This module applies the additional rules from
PRD §2.5 that only apply to user-submitted catalog entries:

  1. Image must come from an allowlisted registry prefix.
  2. `built-locally` is forbidden for community submissions in v1.
  3. Name must not collide with an existing catalog YAML.
  4. Description must be ≥ 20 chars (base allows ≥ 5).
  5. Isolation category must be A, B, or C (not D).
  6. Every env_passthrough name must appear in the description.

The base validator works on a file path; we feed it the submitted YAML
by writing to a tmp file. Errors from BOTH passes are merged and
returned in a flat list — the route handler surfaces them as the 422
body (PRD §4.1).
"""
from __future__ import annotations

import re
import tempfile
from pathlib import Path
from typing import Any

import yaml

from openhands.server.mcp_catalog.validator import validate_file
from openhands.server.mcp_community.config import (
    catalog_dir as default_catalog_dir,
    image_registry_allowlist,
)

ALLOWED_CATEGORIES = frozenset({'A', 'B', 'C'})
BLOCKED_CATEGORIES = frozenset({'D'})

# A relaxed name regex — the base validator enforces the stricter pattern.
NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')


def _parse(yaml_body: str) -> tuple[dict[str, Any] | None, list[str]]:
    """Parse yaml_body to a dict. Returns (raw, errors)."""
    try:
        raw = yaml.safe_load(yaml_body)
    except yaml.YAMLError as exc:
        return None, [f'invalid YAML — {exc}']
    if not isinstance(raw, dict):
        return None, ['top-level YAML must be a mapping']
    return raw, []


def _existing_catalog_names(catalog_dir: Path) -> set[str]:
    """Names of every YAML file already present in the catalog directory.

    File stem matches the catalog entry name (the base validator enforces
    this). A missing dir = empty catalog (deploys without the catalog yet
    still let community submissions through name-collision checks).
    """
    if not catalog_dir.exists():
        return set()
    names: set[str] = set()
    for path in list(catalog_dir.glob('*.yml')) + list(catalog_dir.glob('*.yaml')):
        names.add(path.stem)
    return names


def _validate_image_registry(image: Any) -> list[str]:
    if image == 'built-locally':
        return [
            "image='built-locally' is not allowed for community submissions "
            '(v1 requires a pre-built published image)'
        ]
    if not isinstance(image, str):
        return []  # base validator already flagged the type
    allowlist = image_registry_allowlist()
    if not any(image.startswith(prefix) for prefix in allowlist):
        return [
            f"image '{image}' does not start with any allowed registry "
            f'prefix ({", ".join(sorted(allowlist))})'
        ]
    return []


def _validate_description(description: Any) -> list[str]:
    if not isinstance(description, str):
        return []  # base validator handles type
    if len(description) < 20:
        return [
            f"description must be ≥ 20 chars for community submissions "
            f'(got {len(description)})'
        ]
    return []


def _validate_isolation(raw: dict[str, Any]) -> list[str]:
    iso = raw.get('isolation')
    if not isinstance(iso, dict):
        return [
            "isolation block (with at least 'category') is required for "
            'community submissions'
        ]
    category = iso.get('category')
    if not isinstance(category, str):
        return ["isolation.category must be a string ('A', 'B', or 'C')"]
    if category in BLOCKED_CATEGORIES:
        return [
            f"isolation.category='{category}' is blocked for community v1 "
            '(no-isolation MCPs need careful audit)'
        ]
    if category not in ALLOWED_CATEGORIES:
        return [
            f"isolation.category='{category}' is not one of "
            f'{sorted(ALLOWED_CATEGORIES)}'
        ]
    return []


def _validate_env_passthrough_documented(raw: dict[str, Any]) -> list[str]:
    env_pt = raw.get('env_passthrough')
    description = raw.get('description')
    if not isinstance(env_pt, list) or not isinstance(description, str):
        return []
    errors: list[str] = []
    for entry in env_pt:
        if not isinstance(entry, str):
            continue  # base validator flagged it
        if entry not in description:
            errors.append(
                f"env_passthrough entry '{entry}' is not mentioned in the "
                'description (community submissions must document every '
                'env var they request)'
            )
    return errors


def _validate_name_collision(
    raw: dict[str, Any],
    catalog_dir: Path,
    pending_names: set[str],
) -> list[str]:
    name = raw.get('name')
    if not isinstance(name, str):
        return []  # base validator catches type
    existing = _existing_catalog_names(catalog_dir)
    if name in existing:
        return [f"name '{name}' is already taken by an approved catalog entry"]
    if name in pending_names:
        return [
            f"name '{name}' is already in use by another pending submission"
        ]
    return []


def validate_community_yaml(
    yaml_body: str,
    *,
    catalog_dir: Path | None = None,
    pending_names: set[str] | None = None,
) -> tuple[dict[str, Any] | None, list[str]]:
    """Run the base + community validation passes over `yaml_body`.

    `pending_names` lets the caller pass the set of names already used by
    pending submissions so a collision can be flagged before a row is
    inserted (PRD §2.5 rule 3). Defaults to an empty set when omitted.

    Returns `(parsed_dict, errors)`. On any error `parsed_dict` is None
    and `errors` is non-empty. The caller decides the HTTP shape.
    """
    raw, parse_errors = _parse(yaml_body)
    if parse_errors:
        return None, parse_errors
    assert raw is not None  # for type checker — parse_errors == [] ⇒ raw set

    errors: list[str] = []

    # Run the base validator by writing to a tmp file. validate_file matches
    # filename stem against `name`, so the tmp filename must equal `<name>.yml`.
    name_for_file = raw.get('name')
    if not isinstance(name_for_file, str) or not NAME_RE.match(name_for_file):
        # Without a usable name we can't materialize the file. Still capture
        # what we can from the community pass and return early.
        errors.append("'name' is missing or malformed (must match "
                      "[a-z][a-z0-9_-]{1,30})")
    else:
        with tempfile.TemporaryDirectory(prefix='oh-mcp-community-') as td:
            yaml_path = Path(td) / f'{name_for_file}.yml'
            yaml_path.write_text(yaml_body)
            _, base_errors = validate_file(yaml_path)
            # Strip the tmp path prefix so the error messages aren't noisy.
            tmp_prefix = f'{yaml_path}: '
            errors.extend(
                e.replace(tmp_prefix, '') for e in base_errors
            )

    errors.extend(_validate_image_registry(raw.get('image')))
    errors.extend(_validate_description(raw.get('description')))
    errors.extend(_validate_isolation(raw))
    errors.extend(_validate_env_passthrough_documented(raw))
    errors.extend(_validate_name_collision(
        raw,
        catalog_dir if catalog_dir is not None else default_catalog_dir(),
        pending_names if pending_names is not None else set(),
    ))

    if errors:
        return None, errors
    return raw, []
