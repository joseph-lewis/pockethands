"""Unit tests for `mcp_requests.storage` CRUD (PRD §6.2).

T10 acceptance criterion: insert + select round-trip. The extra cases below
exercise the rest of the §6.2 store contract (per-user isolation, status
filter, rate-limit counter, admin patch) the later endpoint tasks build on.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from openhands.server.mcp_requests import storage
from openhands.server.mcp_requests.models import (
    STATUS_ACCEPTED,
    STATUS_NEW,
    STATUS_REVIEWING,
    TRANSPORT_REMOTE,
)


def test_insert_then_get_round_trip(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.insert_request(
            s,
            user_safe_id='alice',
            mcp_name='Linear',
            source_info='https://linear.app — official MCP',
            transport_hint=TRANSPORT_REMOTE,
            reason='ticket sync',
            raw_entry_json='{"url":"https://mcp.linear.app"}',
        )
    # Insert returns the full materialised row.
    assert row['user_safe_id'] == 'alice'
    assert row['mcp_name'] == 'Linear'
    assert row['source_info'] == 'https://linear.app — official MCP'
    assert row['transport_hint'] == TRANSPORT_REMOTE
    assert row['reason'] == 'ticket sync'
    assert row['raw_entry_json'] == '{"url":"https://mcp.linear.app"}'
    assert row['status'] == STATUS_NEW
    assert row['reviewed_at'] is None
    assert row['admin_note'] is None
    assert isinstance(row['id'], str) and row['id']
    assert isinstance(row['created_at'], datetime)
    assert row['created_at'].tzinfo is not None

    # Select round-trips every column intact.
    with factory() as s:
        fetched = storage.get_request(s, request_id=row['id'])
    assert fetched is not None
    assert fetched == row


def test_get_missing_returns_none(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        assert storage.get_request(s, request_id='does-not-exist') is None


def test_minimal_required_fields_only(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.insert_request(
            s,
            user_safe_id='bob',
            mcp_name='Figma',
            source_info='npm i @figma/mcp',
        )
    assert row['transport_hint'] is None
    assert row['reason'] is None
    assert row['raw_entry_json'] is None
    assert row['status'] == STATUS_NEW


def test_insert_rejects_unknown_transport_hint(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        with pytest.raises(ValueError, match='unknown transport_hint'):
            storage.insert_request(
                s,
                user_safe_id='alice',
                mcp_name='X',
                source_info='somewhere',
                transport_hint='carrier-pigeon',
            )


def test_list_scopes_to_user(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        storage.insert_request(
            s, user_safe_id='alice', mcp_name='A', source_info='a',
        )
        storage.insert_request(
            s, user_safe_id='bob', mcp_name='B', source_info='b',
        )
    with factory() as s:
        alice_rows = storage.list_requests(s, user_safe_id='alice')
        bob_rows = storage.list_requests(s, user_safe_id='bob')
        all_rows = storage.list_requests(s)
    assert len(alice_rows) == 1 and alice_rows[0]['user_safe_id'] == 'alice'
    assert len(bob_rows) == 1 and bob_rows[0]['user_safe_id'] == 'bob'
    assert len(all_rows) == 2  # admin cross-user view


def test_list_filters_by_status(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        r1 = storage.insert_request(
            s, user_safe_id='alice', mcp_name='A', source_info='a',
        )
        storage.insert_request(
            s, user_safe_id='alice', mcp_name='B', source_info='b',
        )
        storage.update_request(
            s, request_id=r1['id'], status=STATUS_REVIEWING,
        )
    with factory() as s:
        reviewing = storage.list_requests(s, status=STATUS_REVIEWING)
        new = storage.list_requests(s, status=STATUS_NEW)
    assert len(reviewing) == 1 and reviewing[0]['id'] == r1['id']
    assert len(new) == 1


def test_count_requests_since_for_rate_limit(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        for _ in range(3):
            storage.insert_request(
                s, user_safe_id='alice', mcp_name='A', source_info='a',
            )
        storage.insert_request(
            s, user_safe_id='bob', mcp_name='B', source_info='b',
        )
    now = datetime.now(timezone.utc)
    with factory() as s:
        today = storage.count_requests_since(
            s, user_safe_id='alice', since=now - timedelta(days=1),
        )
        future = storage.count_requests_since(
            s, user_safe_id='alice', since=now + timedelta(days=1),
        )
    assert today == 3  # only alice's rows, not bob's
    assert future == 0


def test_update_sets_status_note_and_reviewed_at(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.insert_request(
            s, user_safe_id='alice', mcp_name='A', source_info='a',
        )
    with factory() as s:
        updated = storage.update_request(
            s,
            request_id=row['id'],
            status=STATUS_ACCEPTED,
            admin_note='added to catalog',
        )
    assert updated is not None
    assert updated['status'] == STATUS_ACCEPTED
    assert updated['admin_note'] == 'added to catalog'
    assert updated['reviewed_at'] is not None
    assert updated['reviewed_at'].tzinfo is not None


def test_update_missing_returns_none(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        assert storage.update_request(s, request_id='nope', status=STATUS_ACCEPTED) is None


def test_update_rejects_unknown_status(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.insert_request(
            s, user_safe_id='alice', mcp_name='A', source_info='a',
        )
        with pytest.raises(ValueError, match='unknown status'):
            storage.update_request(s, request_id=row['id'], status='banished')


def test_delete_for_user(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        storage.insert_request(
            s, user_safe_id='alice', mcp_name='A', source_info='a',
        )
        storage.insert_request(
            s, user_safe_id='alice', mcp_name='B', source_info='b',
        )
        storage.insert_request(
            s, user_safe_id='bob', mcp_name='C', source_info='c',
        )
    with factory() as s:
        removed = storage.delete_for_user(s, user_safe_id='alice')
    assert removed == 2
    with factory() as s:
        assert storage.list_requests(s, user_safe_id='alice') == []
        assert len(storage.list_requests(s, user_safe_id='bob')) == 1
