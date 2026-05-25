"""Verifies the DB-based community-submit gate (PRD §9.4).

`mcp_community.config.can_submit` now consults
`billing.storage.has_entitlement(uid, 'community_submit')` first, then
the `OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK` env, then the original
`OH_MCP_COMMUNITY_SUBMITTERS` allowlist. Flipping a row in the billing
table must flip the gate.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from openhands.server.billing import storage
from openhands.server.billing.config import (
    COMMUNITY_FALLBACK_ENV,
    STRIPE_WEBHOOK_SECRET_ENV,
)
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_STRIPE,
)
from openhands.server.mcp_community.config import (
    SUBMITTERS_ENV,
    can_submit,
)


def test_db_grant_flips_can_submit_on(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Original env gate closed.
    monkeypatch.setenv(SUBMITTERS_ENV, '')
    monkeypatch.delenv(COMMUNITY_FALLBACK_ENV, raising=False)
    assert can_submit('alice') is False

    # Grant via DB.
    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
    assert can_submit('alice') is True


def test_db_revoke_flips_can_submit_off(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '')
    monkeypatch.delenv(COMMUNITY_FALLBACK_ENV, raising=False)

    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
    assert can_submit('alice') is True

    with factory() as s:
        storage.revoke_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    import time as _t
    _t.sleep(0.01)
    assert can_submit('alice') is False


def test_env_fallback_allowlist_grants_without_db(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '')
    monkeypatch.setenv(COMMUNITY_FALLBACK_ENV, 'joseph-lewis,iworkr')
    # No DB row for joseph-lewis, but fallback grants.
    assert can_submit('joseph-lewis') is True
    assert can_submit('iworkr') is True
    assert can_submit('alice') is False


def test_legacy_submitters_env_still_works_when_db_empty(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, 'alice,bob')
    monkeypatch.delenv(COMMUNITY_FALLBACK_ENV, raising=False)
    # No DB rows; the legacy env gate is the last-resort.
    assert can_submit('alice') is True
    assert can_submit('bob') is True
    assert can_submit('eve') is False


def test_wildcard_legacy_env_grants_anyone(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '*')
    monkeypatch.delenv(COMMUNITY_FALLBACK_ENV, raising=False)
    assert can_submit('alice') is True
    assert can_submit('') is False  # anonymous still blocked


def test_webhook_secret_env_does_not_affect_gate(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Sanity: an unrelated billing env var doesn't accidentally open the gate.
    monkeypatch.setenv(SUBMITTERS_ENV, '')
    monkeypatch.delenv(COMMUNITY_FALLBACK_ENV, raising=False)
    monkeypatch.setenv(STRIPE_WEBHOOK_SECRET_ENV, 'whsec_anything')
    assert can_submit('alice') is False
