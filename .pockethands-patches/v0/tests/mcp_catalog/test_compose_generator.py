"""Unit tests for mcp_catalog.compose_generator (PRD §10 T-AP-G2).

Required cases from the PRD §10 G2 sketch:
1. Single registry entry → expected services + networks output
2. Single built-locally entry → `build:` block points to expected context dir
3. Entry with volumes → top-level `volumes:` populated with namespaced names
4. Disabled entry → omitted from output
5. Mixed catalog → all combine correctly
6. Empty catalog → empty services + still emits networks
"""
from __future__ import annotations

from pathlib import Path

from openhands.server.mcp_catalog.compose_generator import (
    BUILD_CONTEXT_ROOT,
    DEFAULTS,
    OH_MCP_NETWORK,
    SERVER_ENV_FILE,
    generate,
    write,
)
from openhands.server.mcp_catalog.validator import CatalogEntry


def _entry(**overrides) -> CatalogEntry:
    """Build a minimal valid CatalogEntry; overrides supply per-test fields."""
    defaults = dict(
        name='svc',
        image='ghcr.io/example/svc:1.0.0',
        port=4000,
        description='example service for tests',
    )
    defaults.update(overrides)
    return CatalogEntry(**defaults)


# --- 1. SINGLE REGISTRY ENTRY ----------------------------------------------


def test_single_registry_entry_produces_expected_service_and_networks() -> None:
    e = _entry(
        name='obsidian',
        image='ghcr.io/cyanheads/obsidian-mcp-server:3.1.4',
        port=3030,
        env_passthrough=['OBSIDIAN_API_KEY'],
    )
    doc = generate([e])

    assert set(doc.keys()) == {'services', 'networks'}
    assert 'volumes' not in doc

    assert doc['networks'] == {
        OH_MCP_NETWORK: {'name': OH_MCP_NETWORK, 'driver': 'bridge'},
    }

    assert list(doc['services'].keys()) == ['oh-mcp-obsidian']
    svc = doc['services']['oh-mcp-obsidian']
    assert svc['image'] == 'ghcr.io/cyanheads/obsidian-mcp-server:3.1.4'
    assert svc['container_name'] == 'oh-mcp-obsidian'
    assert svc['networks'] == [OH_MCP_NETWORK]
    assert svc['ports'] == ['127.0.0.1:3030:3030']
    assert svc['env_file'] == [SERVER_ENV_FILE]
    # env_passthrough must NOT emit a bare-key `environment:` block — docker-compose
    # treats bare keys as "forward from caller shell"; the reconciler runs with no
    # such shell, so the bare key resolves to undefined AND clobbers the env_file
    # value per compose precedence. env_file alone is the correct contract.
    assert 'environment' not in svc
    # Server defaults must be present and unmodifiable from catalog
    for k, v in DEFAULTS.items():
        assert svc[k] == v, f'default {k} not applied'
    assert 'build' not in svc
    assert 'volumes' not in svc


# --- 2. SINGLE BUILT-LOCALLY ENTRY -----------------------------------------


def test_built_locally_entry_emits_build_block_with_expected_context() -> None:
    e = _entry(
        name='sentinel',
        image='built-locally',
        build_from='pockethands/mcp-catalog/builds/sentinel',
        port=7777,
    )
    doc = generate([e])
    svc = doc['services']['oh-mcp-sentinel']

    assert svc['build'] == {
        'context': str(BUILD_CONTEXT_ROOT / 'sentinel'),
        'dockerfile': 'Dockerfile',
    }
    assert svc['image'] == 'pockethands-mcp-sentinel:from-catalog'


# --- 3. ENTRY WITH VOLUMES -------------------------------------------------


def test_entry_with_volumes_namespaces_them_into_top_level_volumes() -> None:
    e = _entry(
        name='sentinel',
        image='built-locally',
        build_from='pockethands/mcp-catalog/builds/sentinel',
        port=7777,
        volumes=['data:/data', 'cache:/var/cache'],
    )
    doc = generate([e])
    svc = doc['services']['oh-mcp-sentinel']

    assert svc['volumes'] == [
        'oh-mcp-sentinel-data:/data',
        'oh-mcp-sentinel-cache:/var/cache',
    ]
    assert doc['volumes'] == {
        'oh-mcp-sentinel-data': {'name': 'oh-mcp-sentinel-data'},
        'oh-mcp-sentinel-cache': {'name': 'oh-mcp-sentinel-cache'},
    }


# --- 4. DISABLED ENTRY OMITTED ---------------------------------------------


def test_disabled_entry_is_omitted_from_output() -> None:
    enabled = _entry(name='alive', port=4001)
    disabled = _entry(name='dead', port=4002, disabled=True)

    doc = generate([enabled, disabled])

    assert list(doc['services'].keys()) == ['oh-mcp-alive']
    assert 'oh-mcp-dead' not in doc['services']


# --- 5. MIXED CATALOG ------------------------------------------------------


def test_mixed_catalog_combines_registry_built_locally_volumes_and_healthcheck(
    tmp_path: Path,
) -> None:
    registry = _entry(
        name='playwright',
        image='mcr.microsoft.com/playwright/mcp:1.50.0',
        port=8931,
    )
    built_with_vol = _entry(
        name='mempalace',
        image='built-locally',
        build_from='pockethands/mcp-catalog/builds/mempalace',
        port=8765,
        volumes=['store:/data'],
        healthcheck={
            'test': ['CMD', 'curl', '-f', 'http://localhost:8765/health'],
            'interval': '30s',
        },
    )
    built_no_vol = _entry(
        name='dbmcp',
        image='built-locally',
        build_from='pockethands/mcp-catalog/builds/dbmcp',
        port=5050,
        env_passthrough=['DBMCP_TARGETS'],
        command=['python', '-m', 'dbmcp.server'],
    )
    disabled = _entry(name='gone', port=4100, disabled=True)

    doc = generate([registry, built_with_vol, built_no_vol, disabled])

    assert set(doc['services'].keys()) == {
        'oh-mcp-playwright',
        'oh-mcp-mempalace',
        'oh-mcp-dbmcp',
    }

    # registry path
    assert doc['services']['oh-mcp-playwright']['image'] == 'mcr.microsoft.com/playwright/mcp:1.50.0'
    assert 'build' not in doc['services']['oh-mcp-playwright']

    # built-locally with volumes + healthcheck
    mp = doc['services']['oh-mcp-mempalace']
    assert mp['image'] == 'pockethands-mcp-mempalace:from-catalog'
    assert mp['volumes'] == ['oh-mcp-mempalace-store:/data']
    assert mp['healthcheck']['test'] == ['CMD', 'curl', '-f', 'http://localhost:8765/health']

    # built-locally with env + command, no volumes
    db = doc['services']['oh-mcp-dbmcp']
    assert db['image'] == 'pockethands-mcp-dbmcp:from-catalog'
    assert db['env_file'] == [SERVER_ENV_FILE]
    assert 'environment' not in db
    assert db['command'] == ['python', '-m', 'dbmcp.server']
    assert 'volumes' not in db

    # only the volume-using service contributed to top-level volumes
    assert doc['volumes'] == {'oh-mcp-mempalace-store': {'name': 'oh-mcp-mempalace-store'}}

    # write() round-trips through PyYAML cleanly
    target = tmp_path / 'compose.yml'
    written = write([registry, built_with_vol, built_no_vol, disabled], target=target)
    assert written == target
    assert target.exists()
    import yaml as _yaml
    reparsed = _yaml.safe_load(target.read_text())
    assert set(reparsed['services'].keys()) == set(doc['services'].keys())


# --- 6. ENV_PASSTHROUGH ABSENT EMITS NEITHER env_file NOR environment -------


def test_entry_without_env_passthrough_emits_no_env_file_or_environment() -> None:
    e = _entry(name='quiet', port=4500)
    doc = generate([e])
    svc = doc['services']['oh-mcp-quiet']
    assert 'env_file' not in svc
    assert 'environment' not in svc


# --- 6b. USER FIELD PROPAGATES (PER ORACLE Q-20260520T161439Z) -------------


def test_user_field_propagates_into_service() -> None:
    e = _entry(name='mempalace', port=8765, user='0:0')
    doc = generate([e])
    svc = doc['services']['oh-mcp-mempalace']
    assert svc['user'] == '0:0'


def test_user_field_absent_uses_default_uid() -> None:
    e = _entry(name='quietuser', port=4501)
    doc = generate([e])
    svc = doc['services']['oh-mcp-quietuser']
    assert svc['user'] == DEFAULTS['user']
    assert svc['user'] == '65534:65534'


# --- 6c. publish_host FIELD CONTROLS HOST PORT BINDING ---------------------


def test_publish_host_true_default_emits_ports_block() -> None:
    e = _entry(name='sentinel', port=7777)
    doc = generate([e])
    svc = doc['services']['oh-mcp-sentinel']
    assert svc['ports'] == ['127.0.0.1:7777:7777']


def test_publish_host_false_omits_ports_block() -> None:
    e = _entry(name='dbmcp', port=5050, publish_host=False)
    doc = generate([e])
    svc = doc['services']['oh-mcp-dbmcp']
    assert 'ports' not in svc
    # the service is still reachable in-cluster via the oh-mcp network
    assert svc['networks'] == [OH_MCP_NETWORK]


# --- 7. EMPTY CATALOG ------------------------------------------------------


def test_empty_catalog_emits_networks_and_empty_services() -> None:
    doc = generate([])

    assert doc['services'] == {}
    assert doc['networks'] == {
        OH_MCP_NETWORK: {'name': OH_MCP_NETWORK, 'driver': 'bridge'},
    }
    assert 'volumes' not in doc
