"""Unit tests for mcp_catalog.validator (PRD §10 T-AP-G1).

Covers the failure-mode list from the PRD §10 G1 sketch:
- valid registry / built-locally / disabled=true entries
- missing required fields
- bad name regex / name-mismatch-filename
- forbidden keys (privileged, network, pid, x-* extension)
- bad env_passthrough name
- host-bind-mount volume / docker.sock-targeting volume
- ':latest' tag rejected
- healthcheck without 'CMD' prefix
- duplicate name across two files
- malformed YAML → returns single error, no exception
- built-locally with bad build_from prefix
"""
from __future__ import annotations

from pathlib import Path

import pytest

from openhands.server.mcp_catalog.validator import (
    CatalogEntry,
    validate_catalog_dir,
    validate_file,
)


def _write(tmp_path: Path, name: str, body: str) -> Path:
    p = tmp_path / name
    p.write_text(body)
    return p


# --- VALID ENTRIES ---------------------------------------------------------


def test_valid_registry_entry(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', """\
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
description: Obsidian Local REST API bridge
env_passthrough:
  - OBSIDIAN_API_KEY
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert isinstance(entry, CatalogEntry)
    assert entry.name == 'obsidian'
    assert entry.port == 3030
    assert entry.env_passthrough == ['OBSIDIAN_API_KEY']
    assert entry.disabled is False


def test_valid_built_locally_entry(tmp_path: Path) -> None:
    p = _write(tmp_path, 'sentinel.yml', """\
name: sentinel
image: built-locally
build_from: pockethands/mcp-catalog/builds/sentinel
port: 7777
description: Second-opinion code review via Sentinel Core
volumes:
  - data:/data
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:7777/health"]
  interval: 30s
  timeout: 3s
  retries: 3
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.image == 'built-locally'
    assert entry.build_from == 'pockethands/mcp-catalog/builds/sentinel'
    assert entry.volumes == ['data:/data']
    assert entry.healthcheck is not None
    assert entry.healthcheck['test'][0] == 'CMD'


def test_valid_disabled_true(tmp_path: Path) -> None:
    p = _write(tmp_path, 'redis.yml', """\
name: redis
image: redis:7.4-alpine
port: 6379
description: Redis MCP server (disabled while we wait on perf bench)
disabled: true
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.disabled is True


# --- MISSING REQUIRED FIELDS ----------------------------------------------


def test_missing_name(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', """\
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
description: Obsidian REST bridge
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'name' must match" in e for e in errors)


def test_missing_image(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', """\
name: obsidian
port: 3030
description: Obsidian REST bridge
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'image' must be registry/name:tag" in e for e in errors)


def test_missing_port(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', """\
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
description: Obsidian REST bridge
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'port' must be integer" in e for e in errors)


def test_missing_description(tmp_path: Path) -> None:
    p = _write(tmp_path, 'obsidian.yml', """\
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'description' must be string 5..200 chars" in e for e in errors)


# --- NAME REGEX / FILENAME MISMATCH ---------------------------------------


def test_bad_name_regex(tmp_path: Path) -> None:
    p = _write(tmp_path, 'Bad-Name.yml', """\
name: Bad-Name
image: redis:7.4-alpine
port: 6379
description: redis server with bad name
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'name' must match" in e for e in errors)


def test_name_mismatch_filename(tmp_path: Path) -> None:
    p = _write(tmp_path, 'redis.yml', """\
name: cache
image: redis:7.4-alpine
port: 6379
description: redis server
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("must equal filename stem" in e for e in errors)


# --- FORBIDDEN KEYS -------------------------------------------------------


def test_forbidden_key_privileged(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
privileged: true
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("forbidden key 'privileged'" in e for e in errors)


def test_forbidden_key_network(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
network: host
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("forbidden key 'network'" in e for e in errors)


def test_forbidden_key_pid(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
pid: host
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("forbidden key 'pid'" in e for e in errors)


def test_forbidden_x_extension_key(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
x-custom-thing: whatever
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("custom extensions disallowed" in e for e in errors)


# --- ENV / VOLUMES / IMAGE-TAG ---------------------------------------------


def test_bad_env_passthrough_name(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
env_passthrough:
  - lowercase_var
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("env_passthrough entry 'lowercase_var'" in e for e in errors)


def test_volume_host_bind_mount(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
volumes:
  - /host/path:/data
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("looks like a host bind mount" in e for e in errors)


def test_volume_docker_sock(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
volumes:
  - docksock:/var/run/docker.sock
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("host-sensitive area" in e for e in errors)


def test_latest_tag_rejected(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:latest
port: 6379
description: redis server with latest tag
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("':latest' tag disallowed" in e for e in errors)


# --- HEALTHCHECK / BUILT-LOCALLY ------------------------------------------


def test_healthcheck_without_cmd_prefix(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server
healthcheck:
  test: ["curl", "-f", "http://localhost:6379/"]
  interval: 30s
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any(
        "healthcheck.test must start with 'CMD' or 'CMD-SHELL'" in e
        for e in errors
    )


def test_healthcheck_cmd_shell_accepted(tmp_path: Path) -> None:
    p = _write(tmp_path, 'mempalace.yml', """\
name: mempalace
image: built-locally
build_from: pockethands/mcp-catalog/builds/mempalace
port: 8765
description: MemPalace knowledge graph MCP server
healthcheck:
  test: ["CMD-SHELL", "exec 3<>/dev/tcp/127.0.0.1/8765 && echo ok >&3"]
  interval: 30s
  timeout: 3s
  retries: 3
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.healthcheck is not None
    assert entry.healthcheck['test'][0] == 'CMD-SHELL'


def test_built_locally_bad_build_from(tmp_path: Path) -> None:
    p = _write(tmp_path, 'foo.yml', """\
name: foo
image: built-locally
build_from: /tmp/foo
port: 6379
description: locally built MCP with bad build_from
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'build_from' must start with pockethands/mcp-catalog/builds/" in e for e in errors)


# --- MALFORMED YAML / CATALOG-DIR / DUPLICATES ----------------------------


def test_malformed_yaml(tmp_path: Path) -> None:
    p = _write(tmp_path, 'bad.yml', "name: r\n  image: : :\n  - bad indent\n")
    entry, errors = validate_file(p)
    assert entry is None
    assert len(errors) == 1
    assert "invalid YAML" in errors[0]


# --- USER FIELD (PER ORACLE Q-20260520T161439Z) ----------------------------


def test_valid_user_uid_gid(tmp_path: Path) -> None:
    p = _write(tmp_path, 'mempalace.yml', """\
name: mempalace
image: redis:7.4-alpine
port: 8765
description: mempalace MCP needing root in container to write the named volume
user: "0:0"
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.user == '0:0'


def test_invalid_user_non_numeric_rejected(tmp_path: Path) -> None:
    p = _write(tmp_path, 'r.yml', """\
name: r
image: redis:7.4-alpine
port: 6379
description: redis server with bogus user field
user: "abc"
""")
    entry, errors = validate_file(p)
    assert entry is None
    assert any("'user' must be string of form" in e for e in errors)


def test_publish_host_defaults_true_when_absent(tmp_path: Path) -> None:
    p = _write(tmp_path, 'sentinel.yml', """\
name: sentinel
image: redis:7.4-alpine
port: 7777
description: sentinel without explicit publish_host defaults to True
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.publish_host is True


def test_publish_host_false_parses_cleanly(tmp_path: Path) -> None:
    p = _write(tmp_path, 'dbmcp.yml', """\
name: dbmcp
image: redis:7.4-alpine
port: 5050
publish_host: false
description: dbmcp opts out of host port binding (internal-only via oh-mcp net)
""")
    entry, errors = validate_file(p)
    assert errors == []
    assert entry is not None
    assert entry.publish_host is False


def test_duplicate_name_across_files(tmp_path: Path) -> None:
    _write(tmp_path, 'a.yml', """\
name: a
image: redis:7.4-alpine
port: 6379
description: redis server A
""")
    _write(tmp_path, 'b.yml', """\
name: a
image: redis:7.4-alpine
port: 6380
description: redis server B claiming same name
""")
    entries, errors = validate_catalog_dir(tmp_path)
    assert any("duplicate name 'a'" in e for e in errors) or any("'name' (a) must equal filename stem (b)" in e for e in errors)
