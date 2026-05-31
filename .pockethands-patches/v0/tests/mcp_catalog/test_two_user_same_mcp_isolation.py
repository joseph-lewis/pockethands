"""T-BE4 (PRD §3.4) — two users opting into the SAME MCP get TWO containers.

AC-5 / AC-GATE-4 / AC-GATE-5. This is the crux of AGENTS.md rule #3 and the
empirical proof the PRD's §2 gate depends on: when two distinct users both opt
into the SAME category-C MCP (`playwright`), the reconciler's desired state must
contain TWO DISTINCT per-user container entries (one per `user_safe_id`) and
NEVER a single shared container. Opting both users back out must leave ZERO
entries for that MCP (no orphan), and opting just one out must leave exactly the
OTHER user's container.

Why a new test (PRD §3.4 honesty check): the existing two-user suites
(`test_background_reconciler_two_users.py`, `test_background_reconciler_all_six_mcps.py`)
deliberately give each user a DIFFERENT set of MCPs (A→mempalace+sentinel,
B→obsidian+playwright …), so they never exercise the same-MCP→two-containers
path. `test_two_user_isolation_regression.py::test_each_user_opted_into_all_six…`
asserts the per-user `X-User-Id` HTTP header in each settings file, NOT the
`build_desired_state` container-count expansion. None of them pin the
desired-state-level assertion this gate needs, so AC-GATE-4 was not reproducible
in CW without live JWTs — this file closes that gap.

Scope matches the RC1 builder: `build_desired_state` is READ-ONLY (no docker, no
disk writes), so "two containers" here means two `PerUserContainerEntry` records
and "opt-out removes both" means those records disappear from the next build.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import yaml

from openhands.server.mcp_catalog.per_user_category_c_actions import SAFE_ID_RE
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserContainerEntry,
    SharedContainerEntry,
    build_desired_state,
)


# ─── Fixture helpers (match test_per_user_desired_state.py conventions) ───────


def _write_catalog_yaml(catalog_dir: Path, name: str, category: str, *, per_user_resource_type: str | None = None) -> None:
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:test',
        'port': 9000,
        'description': f'fixture entry for {name} ({category})',
        'isolation': {'category': category},
    }
    if per_user_resource_type is not None:
        body['isolation']['per_user_resource'] = {
            'type': per_user_resource_type,
            'template': '${user_safe_id}/',
        }
    (catalog_dir / f'{name}.yml').write_text(yaml.safe_dump(body))


def _write_flat_settings(settings_dir: Path, user_safe_id: str, opt_ins: list[str]) -> None:
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps({
        'user_id': user_safe_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _write_nested_settings(settings_dir: Path, dir_name: str, content_user_id: str, opt_ins: list[str]) -> None:
    """Write a NESTED prod-layout settings file under a colon-form dir name
    (`settings_dir/github:<id>/settings.json`) whose CONTENT carries a clean,
    sanitized `user_id` — exactly the real prod shape (PRD §1.5)."""
    nested_dir = settings_dir / dir_name
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(json.dumps({
        'user_id': content_user_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _playwright_catalog(tmp_path: Path) -> Path:
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')
    return catalog_dir


def _playwright_containers(report) -> list[PerUserContainerEntry]:
    return [
        e for e in report.entries
        if isinstance(e, PerUserContainerEntry) and e.mcp_name == 'playwright'
    ]


# ─── AC-GATE-4 — two users, SAME MCP → two distinct containers, no shared ─────


def test_two_users_same_mcp_yield_two_distinct_containers_no_shared(tmp_path: Path) -> None:
    """AC-GATE-4: both users opt into `playwright` → exactly TWO
    PerUserContainerEntry with distinct `user_safe_id`s, and ZERO
    SharedContainerEntry (category C is never shared)."""
    catalog_dir = _playwright_catalog(tmp_path)

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_flat_settings(settings_dir, 'alice', ['playwright'])
    _write_flat_settings(settings_dir, 'bob', ['playwright'])

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.users_scanned == 2

    containers = _playwright_containers(report)
    # TWO containers — one per user.
    assert len(containers) == 2
    container_users = sorted(e.user_safe_id for e in containers)
    assert container_users == ['alice', 'bob']
    # The two user-ids are DISTINCT (no collapse onto one shared id).
    assert len({e.user_safe_id for e in containers}) == 2

    # NEVER a shared container for a category-C MCP — that would be the leak.
    assert not any(
        isinstance(e, SharedContainerEntry) and e.mcp_name == 'playwright'
        for e in report.entries
    )
    assert 'playwright' not in report.shared_containers()
    # Whole desired state is exactly the two per-user containers, nothing else.
    assert len(report.entries) == 2


def test_two_real_prod_users_nested_layout_two_distinct_containers(tmp_path: Path) -> None:
    """AC-GATE-4 against the REAL prod shape: the two live users
    (`github:224364721`, `github:42229769`) stored in the NESTED colon-form
    dir layout both opt into `playwright`. The desired state must carry TWO
    distinct containers keyed by each user's sanitized CONTENT id — never the
    colon-form dir name, never a shared container."""
    catalog_dir = _playwright_catalog(tmp_path)

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_nested_settings(settings_dir, 'github:224364721', '224364721', ['playwright'])
    _write_nested_settings(settings_dir, 'github:42229769', '42229769', ['playwright'])

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.users_scanned == 2

    containers = _playwright_containers(report)
    assert len(containers) == 2
    container_users = sorted(e.user_safe_id for e in containers)
    # Sanitized CONTENT ids, both regex-valid, never the colon-form dir name.
    assert container_users == ['224364721', '42229769']
    for e in containers:
        assert SAFE_ID_RE.match(e.user_safe_id) is not None
        assert ':' not in e.user_safe_id
    assert all(
        getattr(e, 'user_safe_id', '') not in ('github:224364721', 'github:42229769')
        for e in report.entries
    )
    # No shared playwright container, ever.
    assert 'playwright' not in report.shared_containers()


# ─── AC-GATE-5 — opt-out removes BOTH containers, no orphan ───────────────────


def test_both_opt_out_removes_both_containers_no_orphan(tmp_path: Path) -> None:
    """AC-GATE-5: after both users opt OUT of playwright (it's gone from each
    `mcp_opt_ins`), the next desired-state build contains ZERO playwright
    containers — no orphan, no shared remnant."""
    catalog_dir = _playwright_catalog(tmp_path)

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    # Post-opt-out state: neither user lists playwright anymore.
    _write_flat_settings(settings_dir, 'alice', [])
    _write_flat_settings(settings_dir, 'bob', [])

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.users_scanned == 2
    assert _playwright_containers(report) == []
    assert 'playwright' not in report.shared_containers()
    # Nothing else leaked in either.
    assert report.entries == []


def test_one_user_opts_out_leaves_only_the_other_users_container(tmp_path: Path) -> None:
    """AC-GATE-5 (partial): one user opts out, the other stays opted in →
    exactly ONE container remains, keyed to the user who is still opted in.
    The opted-out user's container must NOT linger."""
    catalog_dir = _playwright_catalog(tmp_path)

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_flat_settings(settings_dir, 'alice', ['playwright'])  # still in
    _write_flat_settings(settings_dir, 'bob', [])                # opted out

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    containers = _playwright_containers(report)
    assert len(containers) == 1
    assert containers[0].user_safe_id == 'alice'
    # The opted-out user has no container.
    assert all(e.user_safe_id != 'bob' for e in containers)
    assert 'playwright' not in report.shared_containers()
