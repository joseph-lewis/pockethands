"""Tests for sentinel_sync.client.SentinelClient (PRD §5.4, §8.1 U2; task P1.4).

Acceptance U2 (verbatim from the tracker line):
    SentinelClient.upsert_me_provider raises on 4xx/5xx, returns parsed
    ProviderResponse on 200/201, sends ``Authorization: Bearer <jwt>``
    (test against a mocked transport).

The client builds an ``httpx.AsyncClient`` per call; the ctor's keyword-only
``transport`` seam lets each test inject an ``httpx.MockTransport`` that records
the outbound request (method, URL, bearer header, JSON body) and returns a
canned response — so the bearer header, target URL, request shape, and the
2xx-vs-4xx/5xx handling are all asserted without a live Sentinel.

``put_me_settings`` (the second §5.4 method) is covered alongside U2: it shares
the same auth + error-handling contract and is exercised by the U5 sync-order
test later, so a focused happy-path + error-path pair here keeps that seam
honest too.

httpx is required for MockTransport; pydantic backs the wire models the client
imports. On a bare host without either this module SKIPS cleanly at collection
instead of erroring — the client itself runs in the OpenHands container. Async
methods are driven with ``asyncio.run`` to avoid a pytest-asyncio dependency,
mirroring tests/oauth_hardening/test_gitlab_refresher.py.

    python3 -m pytest tests/sentinel_sync/test_client.py
"""

from __future__ import annotations

import asyncio
import json
from typing import Any, Optional

import pytest

httpx = pytest.importorskip("httpx")  # MockTransport + AsyncClient
pytest.importorskip("pydantic")  # backs the wire models the client imports

from openhands.server.sentinel_sync.client import (  # noqa: E402
    DEFAULT_TIMEOUT,
    SentinelClient,
)
from openhands.server.sentinel_sync.models import (  # noqa: E402
    CreateProviderBody,
    ProviderResponse,
    UpdateUserSettingsBody,
)

BASE_URL = "https://sentinel.test"
JWT = "header.payload.signature"  # opaque to the client — it only forwards it


class _Recorder:
    """An ``httpx.MockTransport`` that records the last request and replies.

    ``status``/``json_body`` configure the canned response; every intercepted
    request is captured on ``self.request`` so tests can assert the method,
    URL, ``Authorization`` header, and decoded JSON body the client sent.
    """

    def __init__(self, status: int = 200, json_body: Optional[Any] = None) -> None:
        self.status = status
        self.json_body = json_body if json_body is not None else {}
        self.request: Optional[httpx.Request] = None
        self.transport = httpx.MockTransport(self._handler)

    def _handler(self, request: httpx.Request) -> httpx.Response:
        self.request = request
        return httpx.Response(self.status, json=self.json_body)

    @property
    def sent_json(self) -> Any:
        """The decoded JSON body of the recorded request."""
        assert self.request is not None, "no request was sent"
        return json.loads(self.request.content)

    @property
    def bearer(self) -> Optional[str]:
        assert self.request is not None, "no request was sent"
        return self.request.headers.get("Authorization")


def _client(recorder: _Recorder) -> SentinelClient:
    return SentinelClient(BASE_URL, transport=recorder.transport)


def _provider_body() -> CreateProviderBody:
    return CreateProviderBody(
        name="pockethands:gpt-4o",
        base_url="https://api.openai.com/v1",
        api_token="sk-secret",
        models=[{"name": "gpt-4o"}],
        set_as_user_default=True,
    )


# ─── U2 — upsert_me_provider ─────────────────────────────────────────────────


def test_upsert_returns_parsed_provider_response_on_200():
    """200 → parsed ProviderResponse; bearer header + POST target are correct."""
    rec = _Recorder(200, {"id": "prov_123", "name": "pockethands:gpt-4o"})
    resp = asyncio.run(_client(rec).upsert_me_provider(JWT, _provider_body()))

    assert isinstance(resp, ProviderResponse)
    assert resp.id == "prov_123"
    # Bearer token forwarded verbatim (U2).
    assert rec.bearer == f"Bearer {JWT}"
    # Correct verb + route (PRD §3.1 step 3).
    assert rec.request.method == "POST"
    assert str(rec.request.url) == f"{BASE_URL}/v1/me/providers"
    # Body serialized by-alias → camelCase wire keys Sentinel expects.
    assert rec.sent_json == {
        "name": "pockethands:gpt-4o",
        "baseUrl": "https://api.openai.com/v1",
        "apiToken": "sk-secret",
        "kind": "openai_compatible",
        "models": [{"name": "gpt-4o"}],
        "setAsUserDefault": True,
    }


def test_upsert_returns_parsed_provider_response_on_201():
    """201 Created is also a success — returns the parsed body (U2)."""
    rec = _Recorder(201, {"id": "prov_201"})
    resp = asyncio.run(_client(rec).upsert_me_provider(JWT, _provider_body()))
    assert isinstance(resp, ProviderResponse)
    assert resp.id == "prov_201"


@pytest.mark.parametrize("status", [400, 401, 404, 422, 500, 503])
def test_upsert_raises_on_4xx_and_5xx(status: int):
    """Any non-2xx raises httpx.HTTPStatusError so the sync records failure."""
    rec = _Recorder(status, {"error": "boom"})
    with pytest.raises(httpx.HTTPStatusError):
        asyncio.run(_client(rec).upsert_me_provider(JWT, _provider_body()))


# ─── put_me_settings — same auth + error contract (§5.4) ─────────────────────


def test_put_me_settings_sends_bearer_and_body_on_200():
    """200 → returns None; PUT target, bearer, and snake_case body are correct."""
    rec = _Recorder(200, {})
    result = asyncio.run(
        _client(rec).put_me_settings(
            JWT, UpdateUserSettingsBody(default_model_name="gpt-4o")
        )
    )
    assert result is None
    assert rec.bearer == f"Bearer {JWT}"
    assert rec.request.method == "PUT"
    assert str(rec.request.url) == f"{BASE_URL}/v1/me/settings"
    assert rec.sent_json == {"default_model_name": "gpt-4o"}


@pytest.mark.parametrize("status", [400, 500])
def test_put_me_settings_raises_on_error(status: int):
    """4xx/5xx on the settings PUT raises just like the provider POST."""
    rec = _Recorder(status, {"error": "boom"})
    with pytest.raises(httpx.HTTPStatusError):
        asyncio.run(
            _client(rec).put_me_settings(
                JWT, UpdateUserSettingsBody(default_model_name="gpt-4o")
            )
        )


# ─── constructor seams ───────────────────────────────────────────────────────


def test_base_url_falls_back_to_env(monkeypatch):
    """base_url defaults to SENTINEL_BASE_URL when not passed (PRD §5.4/§6.2)."""
    monkeypatch.setenv("SENTINEL_BASE_URL", "https://env-sentinel.test/")
    client = SentinelClient()  # no explicit base_url
    # Trailing slash stripped so route joins never double up.
    assert client.base_url == "https://env-sentinel.test"
    assert client.timeout is DEFAULT_TIMEOUT


def test_trailing_slash_stripped_from_explicit_base_url():
    rec = _Recorder(200, {"id": "p"})
    client = SentinelClient(f"{BASE_URL}/", transport=rec.transport)
    asyncio.run(client.upsert_me_provider(JWT, _provider_body()))
    # No double slash before /v1.
    assert str(rec.request.url) == f"{BASE_URL}/v1/me/providers"
