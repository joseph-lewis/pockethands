"""Unit tests for T-AP2-RC1 — per-user desired-state builder.

Exit criterion from `.ralph/tracker.md`:
    "log file shows desired-state list correctly for 2 synthetic users in
    a unit test."

These tests stand up two synthetic user settings JSONs against a small
in-memory catalog covering all four PRD §5 isolation categories (A/B/C/D),
run `build_desired_state`, and assert both the returned list AND the
structured log records.
"""
from __future__ import annotations

import json
import logging
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_category_c_actions import SAFE_ID_RE
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserContainerEntry,
    PerUserPerProjectContainerEntry,
    PerUserResourceEntry,
    SharedContainerEntry,
    _load_catalog_dir,
    _load_settings_dir,
    build_desired_state,
)


# ─── Catalog fixture helpers ─────────────────────────────────────────────────


def _write_catalog_yaml(catalog_dir: Path, name: str, category: str, *, per_user_resource_type: str | None = None) -> None:
    """Drop one catalog YAML covering the fields RC1's builder reads.

    Other fields (image/port/description/...) are present but RC1's loader
    ignores them — this keeps the fixture self-contained and avoids coupling
    to the full Part 2 catalog schema.
    """
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:test',
        'port': 9000,
        'description': f'fixture entry for {name} ({category})',
        'isolation': {
            'category': category,
        },
    }
    if per_user_resource_type is not None:
        body['isolation']['per_user_resource'] = {
            'type': per_user_resource_type,
            'template': '${user_safe_id}/' if category in ('A', 'C') else
                        '${user_safe_id}-${project_safe_id}',
        }
    import yaml as _yaml
    (catalog_dir / f'{name}.yml').write_text(_yaml.safe_dump(body))


def _write_settings_json(settings_dir: Path, user_safe_id: str, settings: dict[str, Any]) -> None:
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps(settings))


@pytest.fixture
def two_users_catalog(tmp_path: Path) -> dict[str, Path]:
    """Stand up the canonical 2-user fixture used by the headline test.

    User joseph-lewis opts into: sentinel (A), dbmcp (B, project=mvr),
    playwright (C). User brother opts into: mempalace (A), shadcn (D).
    """
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'sentinel', 'A', per_user_resource_type='sentinel_project_prefix')
    _write_catalog_yaml(catalog_dir, 'mempalace', 'A', per_user_resource_type='sqlite_file')
    _write_catalog_yaml(catalog_dir, 'dbmcp', 'B', per_user_resource_type='container_per_user_per_project')
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')
    _write_catalog_yaml(catalog_dir, 'shadcn', 'D')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'joseph-lewis', {
        'user_id': 'joseph-lewis',
        'agent_settings': {
            'mcp_opt_ins': ['sentinel', 'dbmcp', 'playwright'],
            'mcp_resources': {
                'dbmcp': {
                    'projects': [{'name': 'mvr'}],
                },
            },
            'mcp_opt_in_history': [],
        },
    })
    _write_settings_json(settings_dir, 'brother', {
        'user_id': 'brother',
        'agent_settings': {
            'mcp_opt_ins': ['mempalace', 'shadcn'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    })

    return {'catalog': catalog_dir, 'settings': settings_dir}


# ─── Headline test (the one named by the tracker exit criterion) ─────────────


def test_build_desired_state_two_synthetic_users_logs_and_returns_correct_list(
    two_users_catalog: dict[str, Path],
    caplog: pytest.LogCaptureFixture,
) -> None:
    """The RC1 exit criterion: 2 synthetic users, desired-state list logged.

    Asserts both that the returned `DesiredStateReport.entries` matches the
    PRD §8.1 expansion AND that the structured log records the per-entry
    decisions plus a `desired_state_summary` tail line.
    """
    caplog.set_level(logging.INFO, logger='openhands.server.mcp_catalog.per_user_desired_state')

    report = build_desired_state(
        settings_dir=two_users_catalog['settings'],
        catalog_dir=two_users_catalog['catalog'],
    )

    assert report.users_scanned == 2
    assert report.catalog_entries == 5

    expected_entries = {
        # category A — shared once + per-user resource for each opted-in user
        SharedContainerEntry(mcp_name='sentinel'),
        PerUserResourceEntry(
            mcp_name='sentinel',
            user_safe_id='joseph-lewis',
            resource_type='sentinel_project_prefix',
        ),
        SharedContainerEntry(mcp_name='mempalace'),
        PerUserResourceEntry(
            mcp_name='mempalace',
            user_safe_id='brother',
            resource_type='sqlite_file',
        ),
        # category B — one per (user, project)
        PerUserPerProjectContainerEntry(
            mcp_name='dbmcp',
            user_safe_id='joseph-lewis',
            project_name='mvr',
        ),
        # category C — one per user
        PerUserContainerEntry(
            mcp_name='playwright',
            user_safe_id='joseph-lewis',
            resource_type='container_per_user',
        ),
        # category D — shared once, no per-user entries
        SharedContainerEntry(mcp_name='shadcn'),
    }
    assert set(report.entries) == expected_entries
    assert len(report.entries) == len(expected_entries)

    # Each shared container appears exactly once (deduped across users).
    assert sorted(report.shared_containers()) == ['mempalace', 'sentinel', 'shadcn']

    # Per-entry structured log records.
    log_messages = [r.getMessage() for r in caplog.records]
    assert any('desired_state kind=shared_container mcp=sentinel category=A' in m for m in log_messages)
    assert any('desired_state kind=shared_container mcp=mempalace category=A' in m for m in log_messages)
    assert any('desired_state kind=shared_container mcp=shadcn category=D' in m for m in log_messages)
    assert any('desired_state kind=per_user_resource mcp=sentinel user=joseph-lewis' in m for m in log_messages)
    assert any('desired_state kind=per_user_resource mcp=mempalace user=brother' in m for m in log_messages)
    assert any('desired_state kind=per_user_per_project_container mcp=dbmcp user=joseph-lewis project=mvr' in m for m in log_messages)
    assert any('desired_state kind=per_user_container mcp=playwright user=joseph-lewis' in m for m in log_messages)

    # Summary tail line — exact substring the reconciler's caller will grep for.
    summary_lines = [m for m in log_messages if 'desired_state_summary' in m]
    assert len(summary_lines) == 1
    assert 'users_scanned=2' in summary_lines[0]
    assert 'catalog_entries=5' in summary_lines[0]
    assert f'entries={len(expected_entries)}' in summary_lines[0]


# ─── Edge-case coverage (small + scoped, RC1 only) ───────────────────────────


def test_skip_unknown_mcp_logs_warning(tmp_path: Path, caplog: pytest.LogCaptureFixture) -> None:
    """An opt-in that names a catalog entry not present must be logged + skipped."""
    caplog.set_level(logging.WARNING, logger='openhands.server.mcp_catalog.per_user_desired_state')

    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'sentinel', 'A', per_user_resource_type='sentinel_project_prefix')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'joseph-lewis', {
        'user_id': 'joseph-lewis',
        'agent_settings': {
            'mcp_opt_ins': ['sentinel', 'ghost-mcp'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    })

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.skipped_unknown_mcps == {'joseph-lewis': ['ghost-mcp']}
    assert any(
        'skipped_unknown_mcp user=joseph-lewis mcp=ghost-mcp' in r.getMessage()
        for r in caplog.records
    )


def test_category_b_without_projects_is_skipped(tmp_path: Path, caplog: pytest.LogCaptureFixture) -> None:
    """B opt-in with no `mcp_resources[name].projects` must be skipped (not crash)."""
    caplog.set_level(logging.WARNING, logger='openhands.server.mcp_catalog.per_user_desired_state')

    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'dbmcp', 'B', per_user_resource_type='container_per_user_per_project')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'joseph-lewis', {
        'user_id': 'joseph-lewis',
        'agent_settings': {
            'mcp_opt_ins': ['dbmcp'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    })

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.entries == []
    assert report.skipped_missing_resources == {'joseph-lewis': ['dbmcp']}
    assert any(
        'skipped_missing_resources user=joseph-lewis mcp=dbmcp' in r.getMessage()
        for r in caplog.records
    )


def test_object_form_opt_ins_are_handled(tmp_path: Path) -> None:
    """T-AP2-RC2 will flip array elements to objects; RC1 must tolerate that
    forward form (via opt_ins_as_strings) — verified ahead of time so the
    contract doesn't drift."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'sentinel', 'A', per_user_resource_type='sentinel_project_prefix')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'joseph-lewis', {
        'user_id': 'joseph-lewis',
        'agent_settings': {
            'mcp_opt_ins': [{'name': 'sentinel', 'status': 'active'}],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    })

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)
    kinds = {type(e).__name__ for e in report.entries}
    assert kinds == {'SharedContainerEntry', 'PerUserResourceEntry'}


def test_missing_dirs_do_not_crash(tmp_path: Path) -> None:
    """A reconciler boot before any settings file exists must produce an
    empty report, not raise."""
    report = build_desired_state(
        settings_dir=tmp_path / 'no-such-settings',
        catalog_dir=tmp_path / 'no-such-catalog',
    )
    assert report.entries == []
    assert report.users_scanned == 0
    assert report.catalog_entries == 0


def test_nested_and_flat_layouts_both_discovered(
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """AC-1 (PRD §3.1): `_load_settings_dir` must discover the NESTED prod
    layout `settings_dir/<user>/settings.json` AND keep the flat
    `settings_dir/<user>.json` layout working — in the same pass, deduped.

    The flat user is `flat-user.json`; the nested user lives under
    `settings_dir/github:42229769/settings.json` (the colon-form prod dir
    name). Both opt into a category-C MCP, so each must yield exactly one
    PerUserContainerEntry.
    """
    caplog.set_level(logging.INFO, logger='openhands.server.mcp_catalog.per_user_desired_state')

    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()

    # Flat (legacy / test-fixture) layout.
    _write_settings_json(settings_dir, 'flat-user', {
        'user_id': 'flat-user',
        'agent_settings': {
            'mcp_opt_ins': ['playwright'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    })

    # Nested per-user (production) layout: settings_dir/<dir>/settings.json,
    # where the dir name is the colon-form raw identity.
    nested_dir = settings_dir / 'github:42229769'
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(json.dumps({
        'user_id': 'nested-user',
        'agent_settings': {
            'mcp_opt_ins': ['playwright'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    # Both layouts found in one pass.
    assert report.users_scanned == 2

    container_users = sorted(
        e.user_safe_id
        for e in report.entries
        if isinstance(e, PerUserContainerEntry) and e.mcp_name == 'playwright'
    )
    assert container_users == ['flat-user', 'nested-user']

    summary_lines = [r.getMessage() for r in caplog.records if 'desired_state_summary' in r.getMessage()]
    assert len(summary_lines) == 1
    assert 'users_scanned=2' in summary_lines[0]


def test_nested_settings_file_loaded_only_once(tmp_path: Path) -> None:
    """A user present ONLY in the nested layout must be discovered exactly once
    (no double-count from the flat + nested passes)."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    nested_dir = settings_dir / 'github:224364721'
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(json.dumps({
        'user_id': 'solo-nested',
        'agent_settings': {
            'mcp_opt_ins': ['playwright'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    assert report.users_scanned == 1
    assert [e.user_safe_id for e in report.entries if isinstance(e, PerUserContainerEntry)] == ['solo-nested']


def test_nested_user_safe_id_derived_from_content_not_colon_dir_name(
    tmp_path: Path,
) -> None:
    """AC-2 (PRD §1.5 / §3.1): for a NESTED prod settings file whose containing
    directory is the colon-form raw identity (`github:42229769` — NOT a valid
    `user_safe_id`), `_load_settings_dir` must derive each user's id from the
    settings CONTENT, yielding a sanitized id that matches the reconciler's
    `SAFE_ID_RE` — never the colon-form directory name.

    This is the crux of PRD R3: if resolution fell back to the colon-form dir
    name, the create() paths (`_validated_safe_id`) would reject it and opt-in
    would hang at "provisioning". The test pins content-precedence so a future
    refactor of `_load_settings_dir`'s fallback can't silently regress it.
    """
    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()

    # Colon-form prod dir name; content carries a clean, sanitized `user_safe_id`.
    nested_dir = settings_dir / 'github:42229769'
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(json.dumps({
        'user_safe_id': 'github-42229769',
        'agent_settings': {
            'mcp_opt_ins': ['playwright'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))

    loaded = _load_settings_dir(settings_dir)

    assert len(loaded) == 1
    resolved_id, _settings = loaded[0]

    # Derived from CONTENT, not the colon-form directory name.
    assert resolved_id == 'github-42229769'
    assert resolved_id != 'github:42229769'
    assert ':' not in resolved_id
    # The resolved id is a valid reconciler safe-id (won't be rejected by
    # `_validated_safe_id` on the create() paths).
    assert SAFE_ID_RE.match(resolved_id) is not None


def test_nested_user_safe_id_content_overrides_unsafe_dir_name_end_to_end(
    tmp_path: Path,
) -> None:
    """AC-2 end-to-end: the sanitized content id flows through
    `build_desired_state` into the per-user container entry — the colon-form
    dir name never appears as a `user_safe_id` anywhere in the desired state."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    nested_dir = settings_dir / 'github:42229769'
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(json.dumps({
        # `user_id` is the first key `_detect_user_safe_id` consults; a clean
        # value here is what the sanitized prod settings carry.
        'user_id': '42229769',
        'agent_settings': {
            'mcp_opt_ins': ['playwright'],
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)

    container_entries = [
        e for e in report.entries
        if isinstance(e, PerUserContainerEntry) and e.mcp_name == 'playwright'
    ]
    assert len(container_entries) == 1
    assert container_entries[0].user_safe_id == '42229769'
    assert SAFE_ID_RE.match(container_entries[0].user_safe_id) is not None
    # No entry ever carries the colon-form dir name.
    assert all(
        getattr(e, 'user_safe_id', '') != 'github:42229769'
        for e in report.entries
    )


def test_pre_part2_settings_without_opt_ins_yield_no_entries(tmp_path: Path) -> None:
    """Pre-Part-2 settings JSON (no `mcp_opt_ins` key) must be tolerated
    (normalize_agent_settings fills the empty defaults)."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'sentinel', 'A', per_user_resource_type='sentinel_project_prefix')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'pre-part2-user', {
        'user_id': 'pre-part2-user',
        'agent_settings': {
            'mcp_config': {'servers': {}},
        },
    })

    report = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)
    assert report.entries == []
    assert report.users_scanned == 1


def test_non_utf8_catalog_file_is_skipped_other_entries_still_load(
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """FOLLOW-UP (AC-4): a non-UTF8 `*.yml` in the catalog mirror (e.g. a macOS
    AppleDouble `._*.yml` sidecar) must be skipped with a warning, NOT crash the
    whole reconciler tick. The other valid catalog entries must still load.

    Found during AC-4 prod deploy: `._sentinel.yml` sidecars synced into the
    catalog bind-mount carried non-UTF8 bytes, and `yaml.safe_load` raised an
    uncaught `UnicodeDecodeError` (a `ValueError` subclass) that aborted the
    entire `_load_catalog_dir` pass. See
    `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`.
    """
    caplog.set_level(logging.WARNING, logger='openhands.server.mcp_catalog.per_user_desired_state')

    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    # Two valid, UTF8 catalog entries.
    _write_catalog_yaml(catalog_dir, 'sentinel', 'A', per_user_resource_type='sentinel_project_prefix')
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', per_user_resource_type='container_per_user')
    # One non-UTF8 sidecar masquerading as a catalog YAML — invalid UTF8 bytes
    # (0x80 0x81 are not valid UTF8 start bytes) so the text-mode read raises
    # UnicodeDecodeError mid-parse.
    (catalog_dir / '._sentinel.yml').write_bytes(b'name: junk\nisolation:\n  category: \x80\x81\n')

    catalog = _load_catalog_dir(catalog_dir)

    # The bad file was skipped; the two good entries survived.
    assert set(catalog.keys()) == {'sentinel', 'playwright'}
    assert catalog['sentinel']['category'] == 'A'
    assert catalog['playwright']['category'] == 'C'
    # And it was skipped with the standard per-file warning, not by raising.
    assert any(
        'skipping catalog file ._sentinel.yml' in r.getMessage()
        and 'UnicodeDecodeError' in r.getMessage()
        for r in caplog.records
    )
