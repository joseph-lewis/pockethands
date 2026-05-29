"""Pydantic catalog schema validator (Part 2 — PRD §5).

Validates a full catalog YAML file including the Part 2 `isolation:` block.
Unknown fields are REJECTED at every level (`extra='forbid'`). Path-traversal
attempts in `template` strings (`..` / `.` segments, backslashes, NUL bytes)
are rejected because the value is interpolated into filesystem paths with
`${user_safe_id}` / `${project_safe_id}` substitution at provisioning time
(see T-AP-E5 lesson in guardrails.md). Absolute paths (leading `/`) are
intentionally PERMITTED — `X-Vault-Path: /vaults/${user_safe_id}Default` is
a legitimate container-internal mount path per PRD §4.1.

This module is intentionally standalone — it does NOT replace the Part 1
dataclass validator (`openhands/server/mcp_catalog/validator.py`); a later
task will reconcile the two on the server side. For T-AP2-Y2 we just need
the schema + 6 unit tests to land.
"""
from __future__ import annotations

import re
from enum import Enum
from pathlib import Path
from typing import Any

import yaml
from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator, model_validator

_TEMPLATE_VAR_RE = re.compile(r'\$\{([^}]*)\}')
# `WINDOWS_HOST_USER` is allowed for the category-C Windows-host path templates
# (obsidian's `vault_dir_template` resolves it on the Windows host at provision
# time). It is not a server-side per-user substitution like `user_safe_id`, but
# it is a known catalog variable, so the unknown-variable guard must permit it.
_ALLOWED_TEMPLATE_VARS = frozenset({'user_safe_id', 'project_safe_id', 'WINDOWS_HOST_USER'})


class IsolationCategory(str, Enum):
    A = 'A'
    B = 'B'
    C = 'C'
    D = 'D'


class PerUserResourceType(str, Enum):
    VAULT_DIR = 'vault_dir'
    SQLITE_FILE = 'sqlite_file'
    SENTINEL_PROJECT_PREFIX = 'sentinel_project_prefix'
    CONTAINER_PER_USER = 'container_per_user'
    CONTAINER_PER_USER_PER_PROJECT = 'container_per_user_per_project'
    EMULATOR_AVD = 'emulator_avd'


class CleanupStrategy(str, Enum):
    ARCHIVE_THEN_DELETE = 'archive_then_delete'
    HARD_DELETE_IMMEDIATE = 'hard_delete_immediate'
    SENTINEL_SOFT_DELETE = 'sentinel_soft_delete'
    # Category-C opt-out strategies (2026-05-27 A→C promotion). Each tears down
    # the per-user container immediately, then archives the user's persistent
    # state for `archive_days` so a re-opt-in within the window restores it:
    #   - vault_archive   → obsidian's Windows-host vault dir
    #   - volume_archive  → mempalace's per-user named volume
    #   - secrets_archive → dbmcp's per-user `.env` secrets dir
    CONTAINER_HARD_THEN_VAULT_ARCHIVE = 'container_hard_then_vault_archive'
    CONTAINER_HARD_THEN_VOLUME_ARCHIVE = 'container_hard_then_volume_archive'
    CONTAINER_HARD_THEN_SECRETS_ARCHIVE = 'container_hard_then_secrets_archive'


def _reject_traversal(value: str, field_name: str) -> str:
    """Reject path-traversal-bait templates.

    The value is interpolated into filesystem paths server-side. Anything that
    could escape the per-user namespace (`..` segments, absolute paths,
    backslashes, NUL bytes) must be refused at schema time so the reconciler
    never sees it. Also rejects unknown `${...}` variables so a typo in a
    template can't silently produce an attacker-controlled path.
    """
    if not isinstance(value, str) or not value:
        raise ValueError(f'{field_name} must be a non-empty string')
    if '\x00' in value:
        raise ValueError(f'{field_name} contains NUL byte')
    if '\\' in value:
        raise ValueError(f'{field_name} contains backslash (use forward slashes)')
    segments = value.split('/')
    for seg in segments:
        if seg in ('..', '.'):
            raise ValueError(f'{field_name} contains traversal segment {seg!r}')
    for match in _TEMPLATE_VAR_RE.finditer(value):
        var = match.group(1)
        if var not in _ALLOWED_TEMPLATE_VARS:
            raise ValueError(
                f'{field_name} references unknown variable ${{{var}}} '
                f'(allowed: {sorted(_ALLOWED_TEMPLATE_VARS)})'
            )
    return value


class PerUserResource(BaseModel):
    model_config = ConfigDict(extra='forbid')

    type: PerUserResourceType
    template: str
    seed_from: str | None = None
    # Category-C per-user path/volume templates (2026-05-27 A→C promotion).
    # obsidian uses `vault_dir_template` (+ `vault_seed_from`) for its Windows-host
    # vault; mempalace uses `volume_template` for its per-user Docker named volume.
    # All three are interpolated into filesystem paths / volume names server-side,
    # so they go through the same path-traversal guard as `template`.
    vault_dir_template: str | None = None
    vault_seed_from: str | None = None
    volume_template: str | None = None

    @field_validator('template')
    @classmethod
    def _validate_template(cls, v: str) -> str:
        return _reject_traversal(v, 'per_user_resource.template')

    @field_validator('seed_from')
    @classmethod
    def _validate_seed_from(cls, v: str | None) -> str | None:
        if v is None:
            return v
        return _reject_traversal(v, 'per_user_resource.seed_from')

    @field_validator('vault_dir_template')
    @classmethod
    def _validate_vault_dir_template(cls, v: str | None) -> str | None:
        if v is None:
            return v
        return _reject_traversal(v, 'per_user_resource.vault_dir_template')

    @field_validator('vault_seed_from')
    @classmethod
    def _validate_vault_seed_from(cls, v: str | None) -> str | None:
        if v is None:
            return v
        return _reject_traversal(v, 'per_user_resource.vault_seed_from')

    @field_validator('volume_template')
    @classmethod
    def _validate_volume_template(cls, v: str | None) -> str | None:
        if v is None:
            return v
        return _reject_traversal(v, 'per_user_resource.volume_template')


class PortAllocation(BaseModel):
    model_config = ConfigDict(extra='forbid')

    range: tuple[int, int]
    persistence: str

    @field_validator('range')
    @classmethod
    def _validate_range(cls, v: tuple[int, int]) -> tuple[int, int]:
        lo, hi = v
        if not (1024 <= lo <= 65535 and 1024 <= hi <= 65535):
            raise ValueError('port_allocation.range bounds must be in 1024..65535')
        if lo >= hi:
            raise ValueError('port_allocation.range must have lo < hi')
        return v


class CleanupOnOptout(BaseModel):
    model_config = ConfigDict(extra='forbid')

    strategy: CleanupStrategy
    archive_days: int | None = None

    @model_validator(mode='after')
    def _check_archive_days(self) -> 'CleanupOnOptout':
        archive_strategies = {
            CleanupStrategy.ARCHIVE_THEN_DELETE,
            CleanupStrategy.CONTAINER_HARD_THEN_VAULT_ARCHIVE,
            CleanupStrategy.CONTAINER_HARD_THEN_VOLUME_ARCHIVE,
            CleanupStrategy.CONTAINER_HARD_THEN_SECRETS_ARCHIVE,
        }
        if self.strategy in archive_strategies:
            if self.archive_days is None or self.archive_days < 1:
                raise ValueError(
                    'cleanup_on_optout.archive_days >= 1 required when '
                    f'strategy={self.strategy.value}'
                )
        return self


class ResourceLimits(BaseModel):
    model_config = ConfigDict(extra='forbid')

    max_per_user_mb: int | None = None
    max_concurrent_users: int | None = None


class IsolationBlock(BaseModel):
    model_config = ConfigDict(extra='forbid')

    category: IsolationCategory
    per_user_resource: PerUserResource | None = None
    request_headers_template: dict[str, str] | None = None
    port_allocation: PortAllocation | None = None
    cleanup_on_optout: CleanupOnOptout | None = None
    resource_limits: ResourceLimits | None = None
    default_opted_in_users: list[str] = Field(default_factory=list)

    @model_validator(mode='after')
    def _check_category_requirements(self) -> 'IsolationBlock':
        if self.category in (IsolationCategory.A, IsolationCategory.B, IsolationCategory.C):
            if self.per_user_resource is None:
                raise ValueError(
                    f'per_user_resource is required for category {self.category.value}'
                )
        if self.category == IsolationCategory.D and self.per_user_resource is not None:
            raise ValueError('per_user_resource must be absent for category D (stateless)')
        if self.request_headers_template is not None:
            for key, value in self.request_headers_template.items():
                _reject_traversal(value, f'request_headers_template[{key}]')
        return self


_NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')
_IMAGE_RE = re.compile(r'^[a-zA-Z0-9._/\-]+:[a-zA-Z0-9._\-]+$')


class CatalogEntrySchema(BaseModel):
    """Full catalog entry including Part 2 isolation block.

    Unknown top-level fields are rejected. Sub-models also reject unknowns.
    """

    model_config = ConfigDict(extra='forbid')

    name: str
    image: str
    port: int
    description: str
    build_from: str | None = None
    env_passthrough: list[str] = Field(default_factory=list)
    volumes: list[str] = Field(default_factory=list)
    command: list[str] | None = None
    healthcheck: dict[str, Any] | None = None
    extra_hosts: list[str] | None = None
    publish_host: bool = True
    disabled: bool = False
    user: str | None = None
    # PRD §5.3: optional bundled microagent rule(s) describing how to use this
    # MCP. Each entry is a catalog-relative path under `rules/` (e.g.
    # `rules/sentinel.md`). The opt-in engine (§5.3.1, T17) attaches each as
    # `mcp-<name>-<stem>.md` into the user's microagents when the MCP is opted
    # into, and detaches it on opt-out. Absent/empty = no bundled rule (e.g.
    # dbmcp, §5.1.1). Path-traversal-bait entries are rejected so a catalog typo
    # can never reference a file outside the catalog tree.
    bundled_rules: list[str] | None = None
    isolation: IsolationBlock

    @field_validator('name')
    @classmethod
    def _validate_name(cls, v: str) -> str:
        if not _NAME_RE.match(v):
            raise ValueError(f"name must match {_NAME_RE.pattern}")
        return v

    @field_validator('image')
    @classmethod
    def _validate_image(cls, v: str) -> str:
        if v == 'built-locally':
            return v
        if not _IMAGE_RE.match(v):
            raise ValueError("image must be registry/name:tag or 'built-locally'")
        if v.endswith(':latest'):
            raise ValueError("':latest' tag disallowed — pin to a version")
        return v

    @field_validator('port')
    @classmethod
    def _validate_port(cls, v: int) -> int:
        if isinstance(v, bool) or not 1024 <= v <= 65535:
            raise ValueError('port must be integer 1024..65535')
        return v

    @field_validator('bundled_rules')
    @classmethod
    def _validate_bundled_rules(cls, v: list[str] | None) -> list[str] | None:
        if v is None:
            return v
        for item in v:
            _reject_traversal(item, 'bundled_rules[]')
            if not item.startswith('rules/'):
                raise ValueError(
                    f'bundled_rules entry {item!r} must be under rules/'
                )
            if not item.endswith('.md'):
                raise ValueError(
                    f'bundled_rules entry {item!r} must be a .md file'
                )
        return v

    @model_validator(mode='after')
    def _check_build_from(self) -> 'CatalogEntrySchema':
        if self.image == 'built-locally' and not self.build_from:
            raise ValueError("image='built-locally' requires build_from")
        if self.build_from:
            if not self.build_from.startswith('pockethands/mcp-catalog/builds/'):
                raise ValueError("build_from must start with pockethands/mcp-catalog/builds/")
            for seg in self.build_from.split('/'):
                if seg in ('..', '.'):
                    raise ValueError(f"build_from contains traversal segment {seg!r}")
        return self


def validate_file(yaml_path: Path) -> tuple[CatalogEntrySchema | None, list[str]]:
    """Validate one catalog YAML against the Part 2 schema.

    Returns (entry, errors). On any validation error, entry is None and errors
    is a non-empty list of human-readable messages. Never raises.
    """
    if not yaml_path.exists():
        return None, [f"{yaml_path}: file does not exist"]
    try:
        with yaml_path.open() as f:
            raw = yaml.safe_load(f)
    except yaml.YAMLError as e:
        return None, [f"{yaml_path}: invalid YAML — {e}"]
    except OSError as e:
        return None, [f"{yaml_path}: cannot read file — {e}"]
    except UnicodeDecodeError as e:
        return None, [f"{yaml_path}: file is not valid UTF-8 — {e}"]
    if not isinstance(raw, dict):
        return None, [f"{yaml_path}: top-level must be a mapping"]
    try:
        entry = CatalogEntrySchema.model_validate(raw)
    except ValidationError as e:
        return None, [f"{yaml_path}: {err}" for err in _format_errors(e)]
    if entry.name != yaml_path.stem:
        return None, [
            f"{yaml_path}: name ({entry.name}) must equal filename stem ({yaml_path.stem})"
        ]
    return entry, []


def _format_errors(exc: ValidationError) -> list[str]:
    out: list[str] = []
    for err in exc.errors():
        loc = '.'.join(str(x) for x in err['loc'])
        out.append(f"{loc}: {err['msg']}")
    return out
