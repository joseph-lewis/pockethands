"""Schema tests for the gocode-notify pairing tables (PRD §3.1).

The Milestone-E task "Add `pairing_codes` + `agent_api_keys` tables to
`push/models.py` (hash-only key storage)" only adds the ORM models + the
`init_db` glue — the routes that use them land in a later task. So these
tests pin the *model contract* directly against a temp SQLite DB:

- `init_db` creates all three tables (device_tokens stays untouched).
- A `PairingCode` round-trips with its 10-min TTL + single-use `claimed_at`.
- An `AgentApiKey` stores ONLY a SHA-256 hash, never the plaintext `gck_…`.
- `key_hash` is unique (a forged duplicate is rejected at the DB level).
- `user_id` is the binding column for per-user isolation (PRD §0.4).

We stay narrowly scoped to the schema — auth, rate-limiting, dedupe, and the
HTTP surface are all separate tracker tasks.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

pytest.importorskip('sqlalchemy')

from sqlalchemy import inspect, select  # noqa: E402
from sqlalchemy.exc import IntegrityError  # noqa: E402

from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    DeviceToken,
    PairingCode,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


def _session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'push-pairing.db'))
    init_db(engine)
    return engine, make_session_factory(engine)


# --------------------------------------------------------------------------
# init_db creates every push table
# --------------------------------------------------------------------------


def test_init_db_creates_all_three_tables(tmp_path):
    engine, _ = _session_factory(tmp_path)
    tables = set(inspect(engine).get_table_names())
    assert {'device_tokens', 'pairing_codes', 'agent_api_keys'} <= tables


# --------------------------------------------------------------------------
# PairingCode round-trip + single-use
# --------------------------------------------------------------------------


def test_pairing_code_round_trip(tmp_path):
    _, factory = _session_factory(tmp_path)
    now = datetime.now(timezone.utc)
    with factory() as s:
        s.add(
            PairingCode(
                code='123456',
                user_id='github:123',
                created_at=now,
                expires_at=now + timedelta(minutes=10),
            )
        )
        s.commit()

    with factory() as s:
        row = s.get(PairingCode, '123456')
        assert row is not None
        assert row.user_id == 'github:123'
        assert row.claimed_at is None  # open until claimed
        assert (row.expires_at - row.created_at) == timedelta(minutes=10)


def test_pairing_code_marks_claimed(tmp_path):
    _, factory = _session_factory(tmp_path)
    now = datetime.now(timezone.utc)
    with factory() as s:
        s.add(
            PairingCode(
                code='654321',
                user_id='github:7',
                created_at=now,
                expires_at=now + timedelta(minutes=10),
            )
        )
        s.commit()

    # Claim it (single-use): set claimed_at.
    with factory() as s:
        row = s.get(PairingCode, '654321')
        row.claimed_at = datetime.now(timezone.utc)
        s.commit()

    with factory() as s:
        assert s.get(PairingCode, '654321').claimed_at is not None


def test_pairing_code_is_primary_key(tmp_path):
    """A duplicate code is rejected — the code is globally unique (PK)."""
    _, factory = _session_factory(tmp_path)
    now = datetime.now(timezone.utc)
    with factory() as s:
        s.add(
            PairingCode(
                code='111111',
                user_id='github:1',
                created_at=now,
                expires_at=now + timedelta(minutes=10),
            )
        )
        s.commit()
    with factory() as s:
        s.add(
            PairingCode(
                code='111111',
                user_id='github:2',
                created_at=now,
                expires_at=now + timedelta(minutes=10),
            )
        )
        with pytest.raises(IntegrityError):
            s.commit()


# --------------------------------------------------------------------------
# AgentApiKey — hash-only storage + uniqueness + binding
# --------------------------------------------------------------------------


def test_agent_api_key_stores_only_hash(tmp_path):
    """The plaintext key never lands in any column — only its SHA-256."""
    _, factory = _session_factory(tmp_path)
    plaintext = 'gck_super_secret_value_do_not_store'
    digest = hash_api_key(plaintext)
    assert digest == __import__('hashlib').sha256(
        plaintext.encode('utf-8')
    ).hexdigest()

    with factory() as s:
        s.add(
            AgentApiKey(
                id='key-uuid-1',
                key_hash=digest,
                user_id='github:123',
                label='MacBook Pro — Cursor',
            )
        )
        s.commit()

    with factory() as s:
        row = s.get(AgentApiKey, 'key-uuid-1')
        assert row.key_hash == digest
        assert row.user_id == 'github:123'
        assert row.label == 'MacBook Pro — Cursor'
        assert row.last_used_at is None
        assert row.revoked_at is None
        # No column anywhere holds the plaintext.
        for col in AgentApiKey.__table__.columns:
            assert getattr(row, col.name) != plaintext


def test_agent_api_key_hash_is_unique(tmp_path):
    _, factory = _session_factory(tmp_path)
    digest = hash_api_key('gck_collision')
    with factory() as s:
        s.add(AgentApiKey(id='a', key_hash=digest, user_id='github:1'))
        s.commit()
    with factory() as s:
        s.add(AgentApiKey(id='b', key_hash=digest, user_id='github:2'))
        with pytest.raises(IntegrityError):
            s.commit()


def test_agent_api_key_lookup_resolves_user_binding(tmp_path):
    """A key_hash lookup yields exactly the bound user_id (PRD §0.4 isolation)."""
    _, factory = _session_factory(tmp_path)
    digest_a = hash_api_key('gck_user_a')
    digest_b = hash_api_key('gck_user_b')
    with factory() as s:
        s.add(AgentApiKey(id='a', key_hash=digest_a, user_id='github:A'))
        s.add(AgentApiKey(id='b', key_hash=digest_b, user_id='github:B'))
        s.commit()

    with factory() as s:
        row = s.scalar(
            select(AgentApiKey).where(AgentApiKey.key_hash == digest_a)
        )
        assert row.user_id == 'github:A'  # A's key never resolves to B


def test_agent_api_key_revocation_field(tmp_path):
    _, factory = _session_factory(tmp_path)
    with factory() as s:
        s.add(AgentApiKey(id='r', key_hash=hash_api_key('gck_r'), user_id='u'))
        s.commit()
    with factory() as s:
        s.get(AgentApiKey, 'r').revoked_at = datetime.now(timezone.utc)
        s.commit()
    with factory() as s:
        assert s.get(AgentApiKey, 'r').revoked_at is not None


# --------------------------------------------------------------------------
# device_tokens stays intact (no regression)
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
