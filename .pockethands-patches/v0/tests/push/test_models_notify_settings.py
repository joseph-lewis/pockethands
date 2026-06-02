"""Schema tests for the Notify settings store tables (gocode-notify PRD §3.2).

Task T-S1 only adds the ORM models + the `init_db` glue — the validator/merge
logic (T-S3) and the HTTP routes (T-S4) land in later tasks. So these tests pin
the *model contract* directly against a temp SQLite DB:

- `init_db` creates BOTH new tables (and the existing tables stay untouched).
- `NotifySettings` round-trips a global blob, keyed one-row-per-user (PK).
- Re-saving a user's global row is an UPSERT (one row per user, not two).
- `NotifyProjectSettings` round-trips a per-repo override under a composite
  `(user_id, repo_key)` PK; the same repo_key under a different user is a
  distinct row (per-user isolation, PRD §0.4).
- Two users' rows never collide; a lookup scoped by user_id yields only that
  user's data.

We stay narrowly scoped to the schema — validation, merge, auth, and the HTTP
surface are all separate tracker tasks.
"""
from __future__ import annotations

import json
from datetime import datetime, timezone
from pathlib import Path

import pytest

pytest.importorskip('sqlalchemy')

from sqlalchemy import inspect, select  # noqa: E402
from sqlalchemy.exc import IntegrityError  # noqa: E402

from openhands.server.push.models import (  # noqa: E402
    DeviceToken,
    NotifyProjectSettings,
    NotifySettings,
    init_db,
    make_engine,
    make_session_factory,
)


def _session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'push-notify-settings.db'))
    init_db(engine)
    return engine, make_session_factory(engine)


# --------------------------------------------------------------------------
# init_db creates the new tables (alongside the existing ones)
# --------------------------------------------------------------------------


def test_init_db_creates_notify_settings_tables(tmp_path):
    engine, _ = _session_factory(tmp_path)
    tables = set(inspect(engine).get_table_names())
    assert {
        'device_tokens',
        'pairing_codes',
        'agent_api_keys',
        'notify_settings',
        'notify_project_settings',
    } <= tables


def test_notify_project_settings_user_id_index_exists(tmp_path):
    """The explicit (user_id) index backs per-user list queries (PRD §3.2)."""
    engine, _ = _session_factory(tmp_path)
    idx_names = {
        ix['name']
        for ix in inspect(engine).get_indexes('notify_project_settings')
    }
    assert 'ix_notify_project_settings_user_id' in idx_names


# --------------------------------------------------------------------------
# NotifySettings — global blob, one row per user, upsert
# --------------------------------------------------------------------------


def test_notify_settings_round_trip(tmp_path):
    _, factory = _session_factory(tmp_path)
    blob = json.dumps({'version': 1, 'auto_push': {'enabled': False}})
    with factory() as s:
        s.add(
            NotifySettings(
                user_id='github:123',
                settings_json=blob,
                updated_by='cli:MacBook',
            )
        )
        s.commit()

    with factory() as s:
        row = s.get(NotifySettings, 'github:123')
        assert row is not None
        assert json.loads(row.settings_json) == {
            'version': 1,
            'auto_push': {'enabled': False},
        }
        assert row.updated_by == 'cli:MacBook'
        assert row.updated_at is not None


def test_notify_settings_is_one_row_per_user(tmp_path):
    """user_id is the PK — a second insert for the same user is rejected."""
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(NotifySettings(user_id='github:1', settings_json='{}'))
        s.commit()
    with factory() as s:
        s.add(NotifySettings(user_id='github:1', settings_json='{"v":2}'))
        with pytest.raises(IntegrityError):
            s.commit()


def test_notify_settings_upsert_overwrites_in_place(tmp_path):
    """Editing a user's global settings updates the SAME row (not a new one)."""
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(
            NotifySettings(
                user_id='github:1',
                settings_json=json.dumps({'auto_push': {'enabled': False}}),
                updated_by='app',
            )
        )
        s.commit()

    with factory() as s:
        row = s.get(NotifySettings, 'github:1')
        row.settings_json = json.dumps({'auto_push': {'enabled': True}})
        row.updated_by = 'cli:MacBook'
        s.commit()

    with factory() as s:
        rows = list(s.scalars(select(NotifySettings)))
        assert len(rows) == 1
        assert json.loads(rows[0].settings_json) == {
            'auto_push': {'enabled': True}
        }
        assert rows[0].updated_by == 'cli:MacBook'


# --------------------------------------------------------------------------
# NotifyProjectSettings — composite PK, per-repo overrides, isolation
# --------------------------------------------------------------------------


def test_project_settings_round_trip(tmp_path):
    _, factory = _session_factory(tmp_path)
    overrides = json.dumps({'auto_push': {'enabled': True, 'branch': 'dev'}})
    with factory() as s:
        s.add(
            NotifyProjectSettings(
                user_id='github:123',
                repo_key='abc123def4567890',
                repo_label='octocat/hello-world',
                overrides_json=overrides,
                updated_by='cli:MacBook',
            )
        )
        s.commit()

    with factory() as s:
        row = s.get(NotifyProjectSettings, ('github:123', 'abc123def4567890'))
        assert row is not None
        assert row.repo_label == 'octocat/hello-world'
        assert json.loads(row.overrides_json) == {
            'auto_push': {'enabled': True, 'branch': 'dev'}
        }
        assert row.updated_at is not None


def test_project_settings_composite_pk_rejects_duplicate(tmp_path):
    """(user_id, repo_key) is the PK — the same pair twice is rejected."""
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(
            NotifyProjectSettings(
                user_id='github:1', repo_key='k', overrides_json='{}'
            )
        )
        s.commit()
    with factory() as s:
        s.add(
            NotifyProjectSettings(
                user_id='github:1', repo_key='k', overrides_json='{"x":1}'
            )
        )
        with pytest.raises(IntegrityError):
            s.commit()


def test_project_settings_same_repo_key_distinct_users(tmp_path):
    """The SAME repo_key under two users are two independent rows (isolation)."""
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(
            NotifyProjectSettings(
                user_id='github:A',
                repo_key='shared-key',
                repo_label='a/repo',
                overrides_json=json.dumps({'auto_push': {'branch': 'a-dev'}}),
            )
        )
        s.add(
            NotifyProjectSettings(
                user_id='github:B',
                repo_key='shared-key',
                repo_label='b/repo',
                overrides_json=json.dumps({'auto_push': {'branch': 'b-dev'}}),
            )
        )
        s.commit()

    with factory() as s:
        row_a = s.get(NotifyProjectSettings, ('github:A', 'shared-key'))
        row_b = s.get(NotifyProjectSettings, ('github:B', 'shared-key'))
        assert json.loads(row_a.overrides_json)['auto_push']['branch'] == 'a-dev'
        assert json.loads(row_b.overrides_json)['auto_push']['branch'] == 'b-dev'


def test_project_settings_user_scoped_listing(tmp_path):
    """A per-user query never returns another user's override rows."""
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(NotifyProjectSettings(user_id='github:A', repo_key='k1'))
        s.add(NotifyProjectSettings(user_id='github:A', repo_key='k2'))
        s.add(NotifyProjectSettings(user_id='github:B', repo_key='k3'))
        s.commit()

    with factory() as s:
        a_rows = list(
            s.scalars(
                select(NotifyProjectSettings).where(
                    NotifyProjectSettings.user_id == 'github:A'
                )
            )
        )
        assert {r.repo_key for r in a_rows} == {'k1', 'k2'}  # never k3


# --------------------------------------------------------------------------
# No regression on existing tables
# --------------------------------------------------------------------------


def test_device_tokens_table_unaffected(tmp_path):
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(
            DeviceToken(
                user_id='github:1', fcm_token='tok', platform='android'
            )
        )
        s.commit()
    with factory() as s:
        rows = list(s.scalars(select(DeviceToken)))
        assert len(rows) == 1 and rows[0].fcm_token == 'tok'
