"""Unit tests for the admin-vs-public response shaping helpers (T-MP-4).

Covers the two pure helpers added to `mcp_catalog.router`:

  - `_status_label(raw_status, disabled)` — maps a raw docker `{{.Status}}`
    string to one of active/inactive/restarting/disabled.
  - `_strip_admin_fields(entry, *, is_admin)` — non-admins get name +
    description + disabled + status_label; admins get the full payload
    plus status_label. The raw status string / image / port / errors /
    last_health are dropped for non-admins (AC-CAT-3 / AC-CAT-4).

These helpers do no I/O, so they need neither docker, a JWT, nor the
OpenHands settings store. conftest puts the v0 overlay on sys.path.
"""
from __future__ import annotations

import pytest

from openhands.server.mcp_catalog import router as router_module

_status_label = router_module._status_label
_strip_admin_fields = router_module._strip_admin_fields


# --------------------------------------------------------------------------- #
# _status_label — the docker-string cases from the recon                      #
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize(
    'raw_status, expected',
    [
        # `Up ...` family → active
        ('Up 4 days (healthy)', 'active'),
        ('Up 5 minutes', 'active'),
        ('Up About a minute', 'active'),
        ('Up 4 hours (healthy)', 'active'),
        ('up 2 seconds', 'active'),  # case-insensitive
        # `Restarting ...` family → restarting
        ('Restarting (1) 30 seconds ago', 'restarting'),
        ('restarting (255) 5 seconds ago', 'restarting'),
        # everything else → inactive
        ('Exited (0) 2 hours ago', 'inactive'),
        ('Exited (137) About an hour ago', 'inactive'),
        ('Created', 'inactive'),
        ('Paused', 'inactive'),
        ('Dead', 'inactive'),
        ('Removal In Progress', 'inactive'),
        ('stopped', 'inactive'),  # our synthetic default in current_status()
        ('', 'inactive'),
        ('   ', 'inactive'),
    ],
)
def test_status_label_maps_docker_strings(raw_status: str, expected: str) -> None:
    assert _status_label(raw_status, disabled=False) == expected


def test_status_label_disabled_always_wins() -> None:
    # A disabled entry reports `disabled` no matter what docker says — the
    # admin turned it off, so a transiently-running container is irrelevant.
    assert _status_label('Up 4 days (healthy)', disabled=True) == 'disabled'
    assert _status_label('Restarting (1) 30 seconds ago', disabled=True) == 'disabled'
    assert _status_label('', disabled=True) == 'disabled'


def test_status_label_returns_only_known_labels() -> None:
    allowed = {'active', 'inactive', 'restarting', 'disabled'}
    for raw in ('Up 1 second', 'Restarting (1)', 'Exited (0)', 'whatever', ''):
        for disabled in (True, False):
            assert _status_label(raw, disabled) in allowed


# --------------------------------------------------------------------------- #
# _strip_admin_fields                                                         #
# --------------------------------------------------------------------------- #


def _sample_entry() -> dict:
    return {
        'name': 'dbmcp',
        'image': 'built-locally',
        'port': 8901,
        'description': 'SQL Server bridge — connect your own SQL Server databases.',
        'status': 'Up 4 hours (healthy)',
        'last_health': '2026-05-27T00:00:00Z',
        'errors': ['some internal error'],
        'disabled': False,
    }


def test_strip_non_admin_drops_admin_fields_and_adds_label() -> None:
    out = _strip_admin_fields(_sample_entry(), is_admin=False)
    assert out == {
        'name': 'dbmcp',
        'description': 'SQL Server bridge — connect your own SQL Server databases.',
        'disabled': False,
        'status_label': 'active',
    }
    # None of the admin-only / infra-leaking fields survive.
    for k in ('image', 'port', 'status', 'last_health', 'errors'):
        assert k not in out


def test_strip_admin_keeps_full_payload_plus_label() -> None:
    entry = _sample_entry()
    out = _strip_admin_fields(entry, is_admin=True)
    # Full payload retained...
    for k in ('image', 'port', 'status', 'last_health', 'errors'):
        assert out[k] == entry[k]
    # ...plus the curated label.
    assert out['status_label'] == 'active'


def test_strip_does_not_mutate_input() -> None:
    entry = _sample_entry()
    snapshot = dict(entry)
    _strip_admin_fields(entry, is_admin=False)
    _strip_admin_fields(entry, is_admin=True)
    assert entry == snapshot
    assert 'status_label' not in entry


def test_strip_disabled_entry_reports_disabled_label() -> None:
    entry = _sample_entry()
    entry['disabled'] = True
    out = _strip_admin_fields(entry, is_admin=False)
    assert out['status_label'] == 'disabled'
    assert out['disabled'] is True


def test_strip_catalog_errors_sentinel_is_admin_only() -> None:
    sentinel = {'_catalog_errors': ['bad.yml: missing field', '/internal/path']}
    # Admins see the validator output...
    assert _strip_admin_fields(sentinel, is_admin=True) == sentinel
    # ...non-admins get an empty dict (callers drop empties).
    assert _strip_admin_fields(sentinel, is_admin=False) == {}


def test_strip_stopped_entry_is_inactive() -> None:
    entry = _sample_entry()
    entry['status'] = 'stopped'
    assert _strip_admin_fields(entry, is_admin=False)['status_label'] == 'inactive'
