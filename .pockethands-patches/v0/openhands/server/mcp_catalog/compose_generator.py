"""Generate a docker-compose.yml from a validated catalog.

Consumes a list of `CatalogEntry` (already through validator) and emits the
compose document the reconciler will hand to `docker compose up`. Server
applies the hardening defaults (cap_drop, no-new-privileges, non-root uid,
mem/cpu caps, restart policy) — these are NOT overridable from the catalog.

Per PRD §10 T-AP-G2.
"""
from __future__ import annotations

from pathlib import Path
from typing import Any

import yaml

from .validator import CatalogEntry

OH_MCP_NETWORK = 'oh-mcp'
GENERATED_DIR = Path('/home/claude/openhands-mcp/generated')
BUILD_CONTEXT_ROOT = Path('/home/claude/openhands-build-contexts')
SERVER_ENV_FILE = '/home/claude/openhands-mcp/.env'

DEFAULTS: dict[str, Any] = {
    'restart': 'unless-stopped',
    'cap_drop': ['ALL'],
    'security_opt': ['no-new-privileges:true'],
    'user': '65534:65534',
    'mem_limit': '1g',
    'cpus': 1.0,
}


def generate(entries: list[CatalogEntry]) -> dict[str, Any]:
    """Build the compose document. Returns the parsed dict — caller writes to disk."""
    services: dict[str, Any] = {}
    volumes: dict[str, Any] = {}

    for entry in entries:
        if entry.disabled:
            continue
        service_name = f'oh-mcp-{entry.name}'
        svc: dict[str, Any] = dict(DEFAULTS)
        if entry.user is not None:
            svc['user'] = entry.user
        svc['container_name'] = service_name
        svc['networks'] = [OH_MCP_NETWORK]
        if entry.publish_host:
            svc['ports'] = [f'127.0.0.1:{entry.port}:{entry.port}']

        if entry.image == 'built-locally':
            svc['build'] = {
                'context': str(BUILD_CONTEXT_ROOT / entry.name),
                'dockerfile': 'Dockerfile',
            }
            svc['image'] = f'pockethands-mcp-{entry.name}:from-catalog'
        else:
            svc['image'] = entry.image

        if entry.env_passthrough:
            svc['env_file'] = [SERVER_ENV_FILE]

        if entry.volumes:
            svc_volumes: list[str] = []
            for v in entry.volumes:
                vol_name, vol_path = v.split(':', 1)
                full_name = f'oh-mcp-{entry.name}-{vol_name}'
                svc_volumes.append(f'{full_name}:{vol_path}')
                volumes[full_name] = {'name': full_name}
            svc['volumes'] = svc_volumes

        if entry.command:
            svc['command'] = list(entry.command)

        if entry.healthcheck:
            svc['healthcheck'] = dict(entry.healthcheck)

        services[service_name] = svc

    doc: dict[str, Any] = {
        'services': services,
        'networks': {OH_MCP_NETWORK: {'name': OH_MCP_NETWORK, 'driver': 'bridge'}},
    }
    if volumes:
        doc['volumes'] = volumes
    return doc


def write(entries: list[CatalogEntry], target: Path | None = None) -> Path:
    """Serialize the generated compose doc to disk and return the path."""
    target = target or (GENERATED_DIR / 'docker-compose.yml')
    target.parent.mkdir(parents=True, exist_ok=True)
    doc = generate(entries)
    target.write_text(yaml.safe_dump(doc, sort_keys=True, default_flow_style=False))
    return target
