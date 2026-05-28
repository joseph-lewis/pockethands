"""Unit tests for the submitter-tier env gate (PRD §2.4).

`OH_MCP_COMMUNITY_SUBMITTERS` controls who may POST a new submission.
Three modes:

  * empty (default) — closed beta, nobody can submit
  * `*`             — open beta, any signed-in user can submit
  * comma list      — strict allowlist
"""
from __future__ import annotations

import pytest

from openhands.server.mcp_community.config import (
    SUBMITTERS_ENV,
    can_submit,
    submitter_allowlist,
)


def test_empty_allowlist_blocks_everyone(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '')
    assert submitter_allowlist() == set()
    assert can_submit('alice') is False
    assert can_submit('joseph-lewis') is False


def test_strict_allowlist_membership(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, 'alice,bob')
    assert submitter_allowlist() == {'alice', 'bob'}
    assert can_submit('alice') is True
    assert can_submit('bob') is True
    assert can_submit('eve') is False


def test_wildcard_allows_any_signed_in_user(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '*')
    assert can_submit('alice') is True
    assert can_submit('joseph-lewis') is True
    # Empty user_safe_id is still rejected — open beta != anonymous.
    assert can_submit('') is False


def test_whitespace_is_stripped(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '  alice ,  bob  ')
    assert submitter_allowlist() == {'alice', 'bob'}
    assert can_submit('alice') is True


def test_non_string_user_id_rejected(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '*')
    # Non-strings would only arrive via a programmer bug; guarded anyway.
    assert can_submit(None) is False  # type: ignore[arg-type]
    assert can_submit(123) is False  # type: ignore[arg-type]
