"""Unit tests for the SQLite storage layer (PRD §2.3, §7.1).

Covers the CRUD seams the user/admin routers depend on:

  * `create_submission`     — fresh row, status=pending, UUID id
  * `get_submission`        — caller-scoped read; isolation enforced
  * `list_submissions`      — submitter/status filters
  * `pending_names`         — set of in-flight names for collision check
  * `update_status`         — admin approve/reject transitions
  * `withdraw_submission`   — submitter cancels a pending row
  * `PendingLimitExceeded`  — per-user pending cap (§7.1)
"""
from __future__ import annotations

from pathlib import Path

import pytest

from openhands.server.mcp_community import storage
from openhands.server.mcp_community.models import (
    STATUS_APPROVED,
    STATUS_PENDING,
    STATUS_REJECTED,
    STATUS_WITHDRAWN,
)


def _factory(tmp_db_path: Path):
    return storage.get_session_factory(tmp_db_path)


def test_create_submission_persists_a_pending_row(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='my-mcp',
            yaml_body='name: my-mcp\n',
            max_pending=3,
        )
    assert row['submitter_safe_id'] == 'alice'
    assert row['name'] == 'my-mcp'
    assert row['status'] == STATUS_PENDING
    assert isinstance(row['id'], str) and len(str(row['id'])) == 32


def test_get_submission_filters_by_submitter(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        a = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='alice-mcp',
            yaml_body='name: alice-mcp\n',
            max_pending=3,
        )
        # Bob asking for Alice's row gets nothing back.
        assert storage.get_submission(
            session, str(a['id']), submitter_safe_id='bob',
        ) is None
        # Alice asking for her own row succeeds.
        seen = storage.get_submission(
            session, str(a['id']), submitter_safe_id='alice',
        )
        assert seen is not None and seen['id'] == a['id']
        # Unfiltered (admin-style) read also resolves.
        assert storage.get_submission(session, str(a['id'])) is not None


def test_list_submissions_filters_by_submitter_and_status(
    tmp_db_path: Path,
) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        a = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='one',
            yaml_body='name: one\n',
            max_pending=3,
        )
        storage.create_submission(
            session,
            submitter_safe_id='bob',
            name='two',
            yaml_body='name: two\n',
            max_pending=3,
        )
        storage.update_status(
            session,
            str(a['id']),
            new_status=STATUS_APPROVED,
            reviewer_safe_id='joseph-lewis',
            review_notes=None,
        )
        # Alice sees only her own row.
        alices = storage.list_submissions(session, submitter_safe_id='alice')
        assert [r['name'] for r in alices] == ['one']
        # Filter by status=pending excludes the approved row.
        pendings = storage.list_submissions(session, status=STATUS_PENDING)
        assert [r['name'] for r in pendings] == ['two']
        # Unknown status returns empty (no exception).
        assert storage.list_submissions(session, status='garbage') == []


def test_pending_names_returns_only_pending(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        a = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='alpha',
            yaml_body='name: alpha\n',
            max_pending=3,
        )
        storage.create_submission(
            session,
            submitter_safe_id='bob',
            name='beta',
            yaml_body='name: beta\n',
            max_pending=3,
        )
        storage.update_status(
            session,
            str(a['id']),
            new_status=STATUS_APPROVED,
            reviewer_safe_id='joseph-lewis',
            review_notes=None,
        )
        assert storage.pending_names(session) == {'beta'}


def test_pending_limit_enforced(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        for n in ('a', 'b', 'c'):
            storage.create_submission(
                session,
                submitter_safe_id='alice',
                name=n,
                yaml_body=f'name: {n}\n',
                max_pending=3,
            )
        with pytest.raises(storage.PendingLimitExceeded):
            storage.create_submission(
                session,
                submitter_safe_id='alice',
                name='d',
                yaml_body='name: d\n',
                max_pending=3,
            )


def test_update_status_rejects_unknown_status(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='thing',
            yaml_body='name: thing\n',
            max_pending=3,
        )
        with pytest.raises(ValueError):
            storage.update_status(
                session,
                str(row['id']),
                new_status='garbage',
                reviewer_safe_id='joseph-lewis',
                review_notes=None,
            )


def test_update_status_returns_none_for_missing_id(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        assert storage.update_status(
            session,
            'nope',
            new_status=STATUS_REJECTED,
            reviewer_safe_id='joseph-lewis',
            review_notes='gone',
        ) is None


def test_withdraw_submission_happy_path(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='thing',
            yaml_body='name: thing\n',
            max_pending=3,
        )
        new_row, err = storage.withdraw_submission(
            session, str(row['id']), submitter_safe_id='alice',
        )
        assert err is None
        assert new_row is not None
        assert new_row['status'] == STATUS_WITHDRAWN
        assert new_row['reviewer_safe_id'] is None


def test_withdraw_submission_404_for_other_user(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='thing',
            yaml_body='name: thing\n',
            max_pending=3,
        )
        new_row, err = storage.withdraw_submission(
            session, str(row['id']), submitter_safe_id='bob',
        )
        assert err == 'not_found'
        assert new_row is None


def test_withdraw_submission_409_when_not_pending(tmp_db_path: Path) -> None:
    factory = _factory(tmp_db_path)
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name='thing',
            yaml_body='name: thing\n',
            max_pending=3,
        )
        storage.update_status(
            session,
            str(row['id']),
            new_status=STATUS_APPROVED,
            reviewer_safe_id='joseph-lewis',
            review_notes=None,
        )
        new_row, err = storage.withdraw_submission(
            session, str(row['id']), submitter_safe_id='alice',
        )
        assert err == 'not_pending'
        assert new_row is not None and new_row['status'] == STATUS_APPROVED
