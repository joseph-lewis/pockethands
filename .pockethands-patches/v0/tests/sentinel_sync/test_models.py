"""Tests for the sentinel_sync wire models (PRD §3.1/§5.4/§5.5, P1.2).

Exit criterion from tracker line P1.2:
- ``model_dump(by_alias=True)`` emits the EXACT JSON keys Sentinel expects.
- A unit test asserts the wire shape.

pydantic is required (the models under test are pydantic models). On a bare
host without pydantic this whole module SKIPS cleanly instead of erroring at
collection — the models themselves run in the OpenHands container.

    python3 -m pytest tests/sentinel_sync/test_models.py
"""

from __future__ import annotations

import pytest

pytest.importorskip("pydantic")

from openhands.server.sentinel_sync.models import (  # noqa: E402
    CreateProviderBody,
    ProviderModel,
    ProviderResponse,
    UpdateUserSettingsBody,
)


# ─── CreateProviderBody — POST /v1/me/providers (PRD §3.1 step 3) ────────────


def test_create_provider_body_wire_shape():
    """Constructed snake_case → serialized camelCase, exact key set (PRD §3.1)."""
    body = CreateProviderBody(
        name="pockethands:gpt-4o",
        base_url="https://api.openai.com/v1",
        api_token="sk-secret",
        kind="openai_compatible",
        models=[{"name": "gpt-4o"}],
        set_as_user_default=True,
    )
    wire = body.model_dump(by_alias=True)
    assert wire == {
        "name": "pockethands:gpt-4o",
        "baseUrl": "https://api.openai.com/v1",
        "apiToken": "sk-secret",
        "kind": "openai_compatible",
        "models": [{"name": "gpt-4o"}],
        "setAsUserDefault": True,
    }


def test_create_provider_body_defaults():
    """kind + setAsUserDefault carry the PRD §5.5 defaults when omitted."""
    body = CreateProviderBody(
        name="pockethands:opus",
        base_url="https://x/v1",
        api_token="t",
        models=[{"name": "opus"}],
    )
    assert body.kind == "openai_compatible"
    assert body.set_as_user_default is True
    wire = body.model_dump(by_alias=True)
    assert wire["kind"] == "openai_compatible"
    assert wire["setAsUserDefault"] is True


def test_create_provider_body_accepts_camelcase_input():
    """populate_by_name=True: camelCase (Sentinel-shaped) input also validates."""
    body = CreateProviderBody.model_validate(
        {
            "name": "p",
            "baseUrl": "https://x/v1",
            "apiToken": "t",
            "models": [{"name": "m"}],
            "setAsUserDefault": False,
        }
    )
    assert body.base_url == "https://x/v1"
    assert body.api_token == "t"
    assert body.set_as_user_default is False


def test_provider_model_tolerates_extra():
    """Per-model metadata beyond `name` round-trips (PRD §3.1 `[{name, ...}]`)."""
    m = ProviderModel.model_validate({"name": "gpt-4o", "maxTokens": 4096})
    assert m.name == "gpt-4o"
    assert m.model_dump()["name"] == "gpt-4o"


# ─── UpdateUserSettingsBody — PUT /v1/me/settings (PRD §3.1 step 4) ──────────


def test_update_user_settings_body_wire_shape():
    """Wire key is snake_case `default_model_name` (PRD §3.1 step 4)."""
    body = UpdateUserSettingsBody(default_model_name="gpt-4o")
    assert body.model_dump(by_alias=True) == {"default_model_name": "gpt-4o"}


# ─── ProviderResponse — inbound provider object (PRD §5.5 reads `.id`) ───────


def test_provider_response_parses_id_and_tolerates_extra():
    """`.id` is read by service.py; extra Sentinel fields never break parsing."""
    resp = ProviderResponse.model_validate(
        {
            "id": "prov_123",
            "name": "pockethands:gpt-4o",
            "baseUrl": "https://x/v1",
            "kind": "openai_compatible",
            "createdAt": "2026-05-28T00:00:00Z",  # unexpected extra — tolerated
        }
    )
    assert resp.id == "prov_123"
    assert resp.name == "pockethands:gpt-4o"
    assert resp.base_url == "https://x/v1"
    assert resp.kind == "openai_compatible"


def test_provider_response_requires_id():
    """`id` is the one field service.py depends on — it is required."""
    with pytest.raises(Exception):
        ProviderResponse.model_validate({"name": "no-id"})
