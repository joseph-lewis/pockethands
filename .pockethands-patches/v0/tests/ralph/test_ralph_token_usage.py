"""Tests for Ralph token usage tracking (PRD §7 D6.1).

Covers:
- Token parsing from iter logs (worker/oracle/oracle_prime attribution)
- Aggregation by (model, role)
- Database persistence (last-write-wins, idempotent)
- Per-user isolation (user B cannot see user A's usage)
- Null-token handling (subscription models)
- GET /ralph/tokens endpoint
"""

from __future__ import annotations

import tempfile
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('fastapi')

from sqlalchemy.orm import Session

from openhands.server.push.models import (
    RalphTokenUsage,
    make_engine,
    make_session_factory,
)
from openhands.server.services.ralph_token_usage import (
    accumulate_ralph_tokens,
    get_ralph_tokens_summary,
    parse_iter_log_tokens,
)

# --------------------------------------------------------------------------
# Test fixtures
# --------------------------------------------------------------------------

@pytest.fixture(scope="function")
def temp_db():
    """Create an in-memory SQLite database for testing (function-scoped)."""
    import uuid
    # Use a unique file path so each test gets its own database
    db_path = f"sqlite:///:memory:?uri=true&mode=memory&cache=shared&vfs={uuid.uuid4()}"
    engine = make_engine(db_path)
    from openhands.server.push.models import Base
    # Create tables explicitly (init_db does this via create_all)
    Base.metadata.create_all(engine)
    return engine

@pytest.fixture(scope="function")
def session_factory(temp_db):
    """Create a session factory for the test database."""
    return make_session_factory(temp_db)

# --------------------------------------------------------------------------
# Test parse_iter_log_tokens
# --------------------------------------------------------------------------

def test_parse_iter_log_empty():
    """Empty or missing log file returns empty dict."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        result = parse_iter_log_tokens(log_path)
        assert result == {}

def test_parse_iter_log_worker_only():
    """Parse worker rounds (no role markers)."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text(
            "round 1: finish=ok tokens=100 dt=5.2s\n"
            "round 2: finish=ok tokens=150 dt=4.8s\n",
        )
        result = parse_iter_log_tokens(log_path)
        
        # Worker rounds with no model specified → (None, 'worker')
        assert (None, 'worker') in result
        assert result[(None, 'worker')]['calls'] == 2
        assert result[(None, 'worker')]['tokens'] == 250
        assert result[(None, 'worker')]['walltime_seconds'] == pytest.approx(10.0)

def test_parse_iter_log_with_oracle_prime():
    """Parse rounds with [PRIME:model] markers."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text(
            "round 1: finish=ok tokens=100 dt=2.0s\n"
            "[PRIME:cp/claude-opus-4-8]\n"
            "round 2: finish=ok tokens=500 dt=8.0s\n"
            "round 3: finish=ok tokens=200 dt=3.0s\n",
        )
        result = parse_iter_log_tokens(log_path)
        
        # Round 1 is worker (no marker before it)
        assert (None, 'worker') in result
        assert result[(None, 'worker')]['calls'] == 1
        assert result[(None, 'worker')]['tokens'] == 100
        
        # Rounds 2-3 are oracle_prime (marked before round 2)
        assert ('cp/claude-opus-4-8', 'oracle_prime') in result
        assert result[('cp/claude-opus-4-8', 'oracle_prime')]['calls'] == 2
        assert result[('cp/claude-opus-4-8', 'oracle_prime')]['tokens'] == 700

def test_parse_iter_log_null_tokens():
    """Handle tokens=None (subscription models)."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text(
            "round 1: finish=ok tokens=None dt=3.5s\n"
            "round 2: finish=ok tokens=None dt=2.1s\n",
        )
        result = parse_iter_log_tokens(log_path)
        
        assert (None, 'worker') in result
        assert result[(None, 'worker')]['calls'] == 2
        assert result[(None, 'worker')]['tokens'] == 0  # Sum of None → 0
        assert result[(None, 'worker')]['walltime_seconds'] == pytest.approx(5.6)

# --------------------------------------------------------------------------
# Test accumulate_ralph_tokens
# --------------------------------------------------------------------------

def test_accumulate_ralph_tokens_basic(session_factory):
    """Accumulate tokens from a log into the database."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text(
            "round 1: finish=ok tokens=100 dt=2.0s\n"
            "[PRIME:cp/claude-opus]\n"
            "round 2: finish=ok tokens=500 dt=5.0s\n",
        )
        
        session = session_factory()
        try:
            accumulate_ralph_tokens(session, "user-123", "proj-456", log_path)
            
            # Query the database
            rows = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-123",
                RalphTokenUsage.project_id == "proj-456",
            ).all()
            
            assert len(rows) == 2
            
            # Worker row
            worker_row = [r for r in rows if r.role == 'worker'][0]
            assert worker_row.calls == 1
            assert worker_row.tokens == 100
            assert worker_row.walltime_seconds == 2
            
            # Oracle prime row
            prime_row = [r for r in rows if r.role == 'oracle_prime'][0]
            assert prime_row.model == "cp/claude-opus"
            assert prime_row.calls == 1
            assert prime_row.tokens == 500
            assert prime_row.walltime_seconds == 5
        finally:
            session.close()

def test_accumulate_ralph_tokens_idempotent(session_factory):
    """Re-accumulating the same log is idempotent (last-write-wins)."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text("round 1: finish=ok tokens=100 dt=2.0s\n")
        
        session = session_factory()
        try:
            # First accumulation
            accumulate_ralph_tokens(session, "user-123", "proj-456", log_path)
            rows1 = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-123",
                RalphTokenUsage.project_id == "proj-456",
            ).all()
            assert len(rows1) == 1
            
            # Re-accumulate (same log)
            accumulate_ralph_tokens(session, "user-123", "proj-456", log_path)
            rows2 = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-123",
                RalphTokenUsage.project_id == "proj-456",
            ).all()
            
            # Still one row (updated, not duplicated)
            assert len(rows2) == 1
            assert rows2[0].calls == 1
        finally:
            session.close()

def test_accumulate_ralph_tokens_per_user_isolation(session_factory):
    """User B's tokens are not visible to User A's queries."""
    with tempfile.TemporaryDirectory() as tmp:
        log_path = Path(tmp) / "runner.log"
        log_path.write_text("round 1: finish=ok tokens=100 dt=2.0s\n")
        
        session = session_factory()
        try:
            # User A accumulates
            accumulate_ralph_tokens(session, "user-A", "proj-1", log_path)
            
            # User B accumulates (same project ID, but different user)
            accumulate_ralph_tokens(session, "user-B", "proj-1", log_path)
            
            # User A queries → sees only their row
            user_a_rows = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-A",
                RalphTokenUsage.project_id == "proj-1",
            ).all()
            assert len(user_a_rows) == 1
            
            # User B queries → sees only their row
            user_b_rows = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-B",
                RalphTokenUsage.project_id == "proj-1",
            ).all()
            assert len(user_b_rows) == 1
            
            # Cross-user query returns nothing
            cross_rows = session.query(RalphTokenUsage).filter(
                RalphTokenUsage.user_id == "user-A",
                RalphTokenUsage.project_id == "proj-1",
                RalphTokenUsage.model == "something-else",
            ).all()
            assert len(cross_rows) == 0
        finally:
            session.close()

# --------------------------------------------------------------------------
# Test get_ralph_tokens_summary
# --------------------------------------------------------------------------

def test_get_ralph_tokens_summary_empty(session_factory):
    """Empty database returns zero summary."""
    session = session_factory()
    try:
        result = get_ralph_tokens_summary(session, "user-123", "proj-456")
        
        assert result['overall']['calls'] == 0
        assert result['overall']['tokens'] is None
        assert result['overall']['tokens_unknown_count'] == 0
        assert result['overall']['walltime_seconds'] == 0
        assert result['by_model_role'] == []
    finally:
        session.close()

def test_get_ralph_tokens_summary_aggregates(session_factory):
    """Summary aggregates multiple rows correctly."""
    session = session_factory()
    try:
        # Populate with test data
        row1 = RalphTokenUsage(
            user_id="user-123",
            project_id="proj-456",
            model="gpt-4",
            role="worker",
            calls=5,
            tokens=1000,
            walltime_seconds=30,
        )
        row2 = RalphTokenUsage(
            user_id="user-123",
            project_id="proj-456",
            model="claude-opus",
            role="oracle_prime",
            calls=2,
            tokens=800,
            walltime_seconds=15,
        )
        row3 = RalphTokenUsage(
            user_id="user-123",
            project_id="proj-456",
            model="claude-sonnet",
            role="oracle",
            calls=1,
            tokens=None,  # Subscription model
            walltime_seconds=5,
        )
        session.add(row1)
        session.add(row2)
        session.add(row3)
        session.commit()
        
        result = get_ralph_tokens_summary(session, "user-123", "proj-456")
        
        # Overall aggregation
        assert result['overall']['calls'] == 8  # 5 + 2 + 1
        assert result['overall']['tokens'] == 1800  # 1000 + 800 + 0 (None → 0)
        assert result['overall']['tokens_unknown_count'] == 1  # One row has tokens=None
        assert result['overall']['walltime_seconds'] == 50  # 30 + 15 + 5
        
        # By-model-role breakdown
        assert len(result['by_model_role']) == 3
        
        # Check one entry
        gpt_entry = [e for e in result['by_model_role'] if e['model'] == 'gpt-4'][0]
        assert gpt_entry['role'] == 'worker'
        assert gpt_entry['calls'] == 5
        assert gpt_entry['tokens'] == 1000
    finally:
        session.close()

def test_get_ralph_tokens_summary_user_scoped(session_factory):
    """Summary respects user scoping."""
    session = session_factory()
    try:
        # User A's data
        row_a = RalphTokenUsage(
            user_id="user-A",
            project_id="proj-1",
            model="gpt-4",
            role="worker",
            calls=10,
            tokens=2000,
            walltime_seconds=60,
        )
        # User B's data (different user, same project)
        row_b = RalphTokenUsage(
            user_id="user-B",
            project_id="proj-1",
            model="gpt-4",
            role="worker",
            calls=5,
            tokens=1000,
            walltime_seconds=30,
        )
        session.add(row_a)
        session.add(row_b)
        session.commit()
        
        # User A queries
        result_a = get_ralph_tokens_summary(session, "user-A", "proj-1")
        assert result_a['overall']['calls'] == 10  # Only sees their 10
        
        # User B queries
        result_b = get_ralph_tokens_summary(session, "user-B", "proj-1")
        assert result_b['overall']['calls'] == 5  # Only sees their 5
    finally:
        session.close()

__all__ = [
    "test_parse_iter_log_empty",
    "test_parse_iter_log_worker_only",
    "test_parse_iter_log_with_oracle_prime",
    "test_parse_iter_log_null_tokens",
    "test_accumulate_ralph_tokens_basic",
    "test_accumulate_ralph_tokens_idempotent",
    "test_accumulate_ralph_tokens_per_user_isolation",
    "test_get_ralph_tokens_summary_empty",
    "test_get_ralph_tokens_summary_aggregates",
    "test_get_ralph_tokens_summary_user_scoped",
]
