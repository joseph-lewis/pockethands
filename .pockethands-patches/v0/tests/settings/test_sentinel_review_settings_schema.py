"""Tests for the Sentinel-review settings schema additions (PRD §5.1, P1.1).

Exit criterion from the tracker line P1.1:
- The new fields ``default_sentinel_review_profile`` and ``sentinel_sync``
  default to ``None``.
- They round-trip through serialize/deserialize (pydantic
  ``model_dump`` ⇄ ``model_validate`` and the JSON wire path).
- ``SentinelSyncStatus`` exists and round-trips its own fields.

pydantic is required (the schema under test is a pydantic model, per PRD §5.1).
On a bare host without pydantic this whole module SKIPS cleanly instead of
erroring at collection — the model itself runs in the OpenHands container.

    python3 -m pytest tests/settings/test_sentinel_review_settings_schema.py
"""

from __future__ import annotations

from datetime import datetime, timezone

import pytest

pytest.importorskip("pydantic")

from openhands.server.settings.schema import (  # noqa: E402
    SentinelSyncStatus,
    UserSettings,
)


# ─── 1. Defaults — both new fields default to None ───────────────────────────


def test_new_fields_default_to_none():
    s = UserSettings()
    assert s.default_sentinel_review_profile is None
    assert s.sentinel_sync is None
    # The sibling Ralph field is also optional/None by default.
    assert s.default_ralph_runner_profile is None


# ─── 2. Round-trip — serialize/deserialize preserves the new fields ──────────


def test_round_trip_empty_settings():
    s = UserSettings()
    again = UserSettings.model_validate(s.model_dump())
    assert again.default_sentinel_review_profile is None
    assert again.sentinel_sync is None


def test_round_trip_with_values_dict():
    now = datetime(2026, 5, 28, 8, 0, 0, tzinfo=timezone.utc)
    s = UserSettings(
        default_sentinel_review_profile="gpt-4o",
        sentinel_sync=SentinelSyncStatus(
            ok=True, last_at=now, sentinel_provider_id="prov_123"
        ),
    )
    again = UserSettings.model_validate(s.model_dump())
    assert again.default_sentinel_review_profile == "gpt-4o"
    assert again.sentinel_sync is not None
    assert again.sentinel_sync.ok is True
    assert again.sentinel_sync.last_at == now
    assert again.sentinel_sync.sentinel_provider_id == "prov_123"
    assert again.sentinel_sync.error is None


def test_round_trip_json_wire_path():
    now = datetime(2026, 5, 28, 8, 0, 0, tzinfo=timezone.utc)
    s = UserSettings(
        default_sentinel_review_profile="opus",
        sentinel_sync=SentinelSyncStatus(ok=False, last_at=now, error="boom"),
    )
    again = UserSettings.model_validate_json(s.model_dump_json())
    assert again.default_sentinel_review_profile == "opus"
    assert again.sentinel_sync is not None
    assert again.sentinel_sync.ok is False
    assert again.sentinel_sync.error == "boom"
    assert again.sentinel_sync.last_at == now


# ─── 3. extra="allow" — sibling upstream fields are never dropped ─────────────


def test_extra_fields_round_trip_untouched():
    raw = {
        "model": "claude-opus-4-7",
        "global_system_prompt": "be concise",
        "mcp_config": {"servers": [{"name": "sentinel"}]},
        "default_sentinel_review_profile": "gpt-4o",
    }
    s = UserSettings.model_validate(raw)
    dumped = s.model_dump()
    # New field surfaced...
    assert dumped["default_sentinel_review_profile"] == "gpt-4o"
    # ...and every upstream sibling field survived the round-trip.
    assert dumped["model"] == "claude-opus-4-7"
    assert dumped["global_system_prompt"] == "be concise"
    assert dumped["mcp_config"]["servers"][0]["name"] == "sentinel"


# ─── 4. SentinelSyncStatus shape (PRD §5.1) ──────────────────────────────────


def test_sentinel_sync_status_optional_fields_default_none():
    now = datetime(2026, 5, 28, 8, 0, 0, tzinfo=timezone.utc)
    status = SentinelSyncStatus(ok=True, last_at=now)
    assert status.error is None
    assert status.sentinel_provider_id is None
    # Round-trips on its own too.
    again = SentinelSyncStatus.model_validate(status.model_dump())
    assert again.ok is True
    assert again.last_at == now
