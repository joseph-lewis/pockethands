"""Catalog YAML validator.

Validates a single catalog entry file against SCHEMA.md. Returns
(parsed_entry, errors) where parsed_entry is a dict with all
defaults applied, or None if validation failed.

NEVER raises — all errors are reported in the errors list. This makes
it safe for the FastAPI endpoint to call without try/except per file.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')
ENV_NAME_RE = re.compile(r'^[A-Z][A-Z0-9_]*$')
IMAGE_REGISTRY_RE = re.compile(r'^[a-zA-Z0-9._/\-]+:[a-zA-Z0-9._\-]+$')
USER_RE = re.compile(
    r'^(0|[1-9]\d{0,4}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])'
    r'(:(0|[1-9]\d{0,4}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5]))?$'
)

FORBIDDEN_KEYS = frozenset({
    'privileged', 'cap_add', 'cap_drop',
    'pid', 'ipc', 'uts',
    'network', 'network_mode',
    'devices', 'device_cgroup_rules',
    'runtime', 'userns_mode', 'sysctls',
})


@dataclass
class CatalogEntry:
    name: str
    image: str
    port: int
    description: str
    build_from: str | None = None
    env_passthrough: list[str] = field(default_factory=list)
    volumes: list[str] = field(default_factory=list)
    command: list[str] | None = None
    healthcheck: dict[str, Any] | None = None
    disabled: bool = False
    user: str | None = None
    publish_host: bool = True


def validate_file(yaml_path: Path) -> tuple[CatalogEntry | None, list[str]]:
    """Validate one catalog YAML file. Returns (entry, errors)."""
    errors: list[str] = []
    if not yaml_path.exists():
        return None, [f"{yaml_path}: file does not exist"]

    try:
        with yaml_path.open() as f:
            raw = yaml.safe_load(f)
    except yaml.YAMLError as e:
        return None, [f"{yaml_path}: invalid YAML — {e}"]

    if not isinstance(raw, dict):
        return None, [f"{yaml_path}: top-level must be a mapping"]

    for k in raw:
        if k in FORBIDDEN_KEYS:
            errors.append(f"{yaml_path}: forbidden key '{k}'")
        if isinstance(k, str) and k.startswith('x-'):
            errors.append(f"{yaml_path}: forbidden key '{k}' (custom extensions disallowed)")

    name = raw.get('name')
    if not isinstance(name, str) or not NAME_RE.match(name):
        errors.append(f"{yaml_path}: 'name' must match {NAME_RE.pattern}")
    if isinstance(name, str) and name != yaml_path.stem:
        errors.append(f"{yaml_path}: 'name' ({name}) must equal filename stem ({yaml_path.stem})")

    image = raw.get('image')
    build_from = raw.get('build_from')
    if image == 'built-locally':
        if not isinstance(build_from, str):
            errors.append(f"{yaml_path}: image=built-locally requires 'build_from'")
        elif not build_from.startswith('pockethands/mcp-catalog/builds/'):
            errors.append(f"{yaml_path}: 'build_from' must start with pockethands/mcp-catalog/builds/")
    elif not isinstance(image, str) or not IMAGE_REGISTRY_RE.match(image):
        errors.append(f"{yaml_path}: 'image' must be registry/name:tag (no :latest) or 'built-locally'")
    elif image.endswith(':latest'):
        errors.append(f"{yaml_path}: ':latest' tag disallowed — use explicit version")

    port = raw.get('port')
    if not isinstance(port, int) or isinstance(port, bool) or not 1024 <= port <= 65535:
        errors.append(f"{yaml_path}: 'port' must be integer 1024..65535")

    description = raw.get('description')
    if not isinstance(description, str) or not 5 <= len(description) <= 200:
        errors.append(f"{yaml_path}: 'description' must be string 5..200 chars")

    env_passthrough = raw.get('env_passthrough', [])
    if not isinstance(env_passthrough, list):
        errors.append(f"{yaml_path}: 'env_passthrough' must be a list")
        env_passthrough = []
    for e in env_passthrough:
        if not isinstance(e, str) or not ENV_NAME_RE.match(e):
            errors.append(f"{yaml_path}: env_passthrough entry '{e}' must match {ENV_NAME_RE.pattern}")

    volumes = raw.get('volumes', [])
    if not isinstance(volumes, list):
        errors.append(f"{yaml_path}: 'volumes' must be a list")
        volumes = []
    for v in volumes:
        if not isinstance(v, str):
            errors.append(f"{yaml_path}: volume entry must be string")
            continue
        if v.startswith('/') or v.startswith('~'):
            errors.append(f"{yaml_path}: volume '{v}' looks like a host bind mount (forbidden)")
        if ':' not in v:
            errors.append(f"{yaml_path}: volume '{v}' must be name:container-path form")
            continue
        vol_name, vol_path = v.split(':', 1)
        if not re.match(r'^[a-z][a-z0-9_-]*$', vol_name):
            errors.append(f"{yaml_path}: volume name '{vol_name}' must be lowercase alphanumeric")
        if '/var/run/docker.sock' in v or '/etc/' in v:
            errors.append(f"{yaml_path}: volume path '{vol_path}' targets host-sensitive area")

    command = raw.get('command')
    if command is not None:
        if not isinstance(command, list) or not all(isinstance(c, str) for c in command):
            errors.append(f"{yaml_path}: 'command' must be a list of strings (no shell)")

    healthcheck = raw.get('healthcheck')
    if healthcheck is not None:
        if not isinstance(healthcheck, dict):
            errors.append(f"{yaml_path}: 'healthcheck' must be a mapping")
        else:
            t = healthcheck.get('test')
            if not isinstance(t, list) or len(t) < 2 or t[0] not in ('CMD', 'CMD-SHELL'):
                errors.append(f"{yaml_path}: healthcheck.test must start with 'CMD' or 'CMD-SHELL'")

    disabled = raw.get('disabled', False)
    if not isinstance(disabled, bool):
        errors.append(f"{yaml_path}: 'disabled' must be a boolean")

    user = raw.get('user')
    if user is not None and (not isinstance(user, str) or not USER_RE.match(user)):
        errors.append(
            f"{yaml_path}: 'user' must be string of form 'UID' or 'UID:GID' "
            f"with UID/GID in 0..65535"
        )

    publish_host = raw.get('publish_host', True)
    if not isinstance(publish_host, bool):
        errors.append(f"{yaml_path}: 'publish_host' must be a boolean")

    if errors:
        return None, errors

    entry = CatalogEntry(
        name=name,
        image=image,
        port=port,
        description=description,
        build_from=build_from,
        env_passthrough=env_passthrough,
        volumes=volumes,
        command=command,
        healthcheck=healthcheck,
        disabled=disabled,
        user=user,
        publish_host=publish_host,
    )
    return entry, []


def validate_catalog_dir(dir_path: Path) -> tuple[list[CatalogEntry], list[str]]:
    """Validate all <name>.yml in a directory (skip SCHEMA.md)."""
    entries: list[CatalogEntry] = []
    errors: list[str] = []
    for p in sorted(dir_path.glob('*.yml')):
        entry, errs = validate_file(p)
        if entry:
            entries.append(entry)
        errors.extend(errs)
    seen: dict[str, str] = {}
    for e in entries:
        if e.name in seen:
            errors.append(f"duplicate name '{e.name}' in {seen[e.name]} and {e.name}.yml")
        seen[e.name] = f"{e.name}.yml"
    return entries, errors
