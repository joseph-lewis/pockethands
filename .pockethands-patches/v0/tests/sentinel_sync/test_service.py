"""Tests for sentinel_sync.service.SentinelSyncService (PRD §5.5, §8.1; task P1.5).

Acceptance (verbatim from the tracker line P1.5):
    U3 (no profile → ok, no HTTP),
    U4 (missing profile → ``profile_not_found:<name>``),
    U5 (real profile → POST then PUT then writes ``sentinel_sync``; if PUT-step
        fails, status write still records the failure and order is preserved).

The service takes three injected dependencies (PRD §5.5): a settings repo
(``get``/``merge``), a profiles repo (``get``), and a ``SentinelClient``. These
tests inject lightweight fakes that RECORD what was called and in what order, so
the orchestration contract — call order, no-HTTP short-circuits, error capture,
and the unconditional status write — is asserted without a live Sentinel.

``mint_sentinel_jwt`` is monkeypatched to a constant: minting itself is covered
by U1 (test_jwt.py); here we only care that the service forwards *some* token to
the client and drives the steps in order, so we avoid generating an RS256
keypair. Async methods are driven with ``asyncio.run`` to avoid a
pytest-asyncio dependency, mirroring tests/sentinel_sync/test_client.py.

Importing the service transitively imports pydantic (``settings.schema`` +
``models``), httpx (``client``), and PyJWT (``jwt``); on a bare host without any
of them this module SKIPS cleanly at collection instead of erroring.

    python3 -m pytest tests/sentinel_sync/test_service.py
"""

from __future__ import annotations

import asyncio
import types
from typing import Any, Optional

import pytest

pytest.importorskip("pydantic")  # backs SentinelSyncStatus + the wire models
pytest.importorskip("httpx")  # imported by client.py at module load
pytest.importorskip("jwt")  # PyJWT, imported by jwt.py at module load

from openhands.server.sentinel_sync import service as service_mod  # noqa: E402
from openhands.server.sentinel_sync.models import (  # noqa: E402
    CreateProviderBody,
    ProviderResponse,
    UpdateUserSettingsBody,
)
from openhands.server.sentinel_sync.service import (  # noqa: E402
    PROVIDER_NAME_PREFIX,
    SentinelSyncService,
)
from openhands.server.settings.schema import SentinelSyncStatus  # noqa: E402

USER_ID = "github:1234567"
LOGIN = "octocat"
FAKE_JWT = "fake.jwt.token"


# ─── fakes ───────────────────────────────────────────────────────────────────


def _settings(profile_name: Optional[str]) -> Any:
    """A stand-in settings object exposing ``default_sentinel_review_profile``."""
    return types.SimpleNamespace(default_sentinel_review_profile=profile_name)


def _profile(name: str = "gpt-4o") -> Any:
    """A stand-in LlmProfile exposing name/base_url/api_key/model (PRD §5.5)."""
    return types.SimpleNamespace(
        name=name,
        base_url="https://api.openai.com/v1",
        api_key="sk-secret",
        model="gpt-4o",
    )


class _FakeSettingsRepo:
    def __init__(self, settings: Any) -> None:
        self._settings = settings
        self.merged: list[tuple[str, dict]] = []  # records every merge() call

    async def get(self, user_id: str) -> Any:
        return self._settings

    async def merge(self, user_id: str, patch: dict) -> None:
        self.merged.append((user_id, patch))


class _FakeProfilesRepo:
    def __init__(self, profiles: dict[str, Any]) -> None:
        self._profiles = profiles

    async def get(self, user_id: str, profile_name: str) -> Optional[Any]:
        return self._profiles.get(profile_name)


class _Boom(Exception):
    """Simulates a network failure raised by the client (e.g. an HTTP 5xx)."""


class _FakeClient:
    """Records call order; optionally fails on the provider POST or settings PUT."""

    def __init__(
        self,
        provider_id: str = "prov_123",
        fail_on_post: bool = False,
        fail_on_put: bool = False,
    ) -> None:
        self.provider_id = provider_id
        self.fail_on_post = fail_on_post
        self.fail_on_put = fail_on_put
        self.calls: list[str] = []
        self.post_body: Optional[CreateProviderBody] = None
        self.put_body: Optional[UpdateUserSettingsBody] = None
        self.seen_jwt: Optional[str] = None

    async def upsert_me_provider(
        self, jwt: str, body: CreateProviderBody
    ) -> ProviderResponse:
        self.calls.append("post")
        self.seen_jwt = jwt
        self.post_body = body
        if self.fail_on_post:
            raise _Boom("provider upsert exploded")
        return ProviderResponse(id=self.provider_id)

    async def put_me_settings(self, jwt: str, body: UpdateUserSettingsBody) -> None:
        self.calls.append("put")
        self.put_body = body
        if self.fail_on_put:
            raise _Boom("settings put exploded")


def _service(
    settings_repo: _FakeSettingsRepo,
    profiles_repo: _FakeProfilesRepo,
    client: _FakeClient,
    monkeypatch,
) -> SentinelSyncService:
    # Minting is U1's concern; here we just need a stable token forwarded.
    monkeypatch.setattr(service_mod, "mint_sentinel_jwt", lambda *a, **k: FAKE_JWT)
    return SentinelSyncService(settings_repo, profiles_repo, client)


# ─── U3 — no profile selected → ok, no HTTP ──────────────────────────────────


def test_u3_no_profile_returns_ok_and_makes_no_http_calls(monkeypatch):
    settings_repo = _FakeSettingsRepo(_settings(None))
    profiles_repo = _FakeProfilesRepo({})
    client = _FakeClient()
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert isinstance(status, SentinelSyncStatus)
    assert status.ok is True
    assert status.error is None
    assert status.sentinel_provider_id is None
    # No network at all (U3).
    assert client.calls == []
    # Status still persisted (PRD §5.5 merges unconditionally).
    assert settings_repo.merged == [(USER_ID, {"sentinel_sync": status})]


def test_u3_blank_profile_string_is_also_treated_as_unset(monkeypatch):
    """An empty-string selection short-circuits exactly like None (truthiness)."""
    settings_repo = _FakeSettingsRepo(_settings(""))
    client = _FakeClient()
    svc = _service(settings_repo, _FakeProfilesRepo({}), client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert status.ok is True
    assert client.calls == []


# ─── U4 — selected profile missing → profile_not_found, no HTTP ──────────────


def test_u4_missing_profile_returns_not_found_error_and_no_http(monkeypatch):
    settings_repo = _FakeSettingsRepo(_settings("ghost-profile"))
    profiles_repo = _FakeProfilesRepo({})  # profile doesn't exist
    client = _FakeClient()
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert status.ok is False
    assert status.error == "profile_not_found:ghost-profile"
    assert status.sentinel_provider_id is None
    assert client.calls == []  # no HTTP — we bail before minting/posting
    # Failure recorded on the chip (U4 surfaces as 🔴).
    assert settings_repo.merged == [(USER_ID, {"sentinel_sync": status})]


# ─── U5 — real profile → POST then PUT then write; order preserved ───────────


def test_u5_happy_path_posts_then_puts_then_writes_status(monkeypatch):
    settings_repo = _FakeSettingsRepo(_settings("gpt-4o"))
    profiles_repo = _FakeProfilesRepo({"gpt-4o": _profile("gpt-4o")})
    client = _FakeClient(provider_id="prov_abc")
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    # Order: provider POST strictly before settings PUT (U5).
    assert client.calls == ["post", "put"]
    # Bearer token forwarded to the client.
    assert client.seen_jwt == FAKE_JWT
    # Provider body built from the profile (PRD §5.5 — prefixed name, by-field).
    assert client.post_body.name == f"{PROVIDER_NAME_PREFIX}gpt-4o"
    assert client.post_body.base_url == "https://api.openai.com/v1"
    assert client.post_body.api_token == "sk-secret"
    assert client.post_body.kind == "openai_compatible"
    assert client.post_body.set_as_user_default is True
    assert [m.name for m in client.post_body.models] == ["gpt-4o"]
    # Settings PUT carries the profile's model name.
    assert client.put_body.default_model_name == "gpt-4o"
    # Success status carries the Sentinel provider id and is persisted.
    assert status.ok is True
    assert status.error is None
    assert status.sentinel_provider_id == "prov_abc"
    assert settings_repo.merged == [(USER_ID, {"sentinel_sync": status})]


def test_u5_put_failure_still_records_failure_and_preserves_order(monkeypatch):
    """If the PUT raises: POST already ran, success status is never built, and
    the failure is STILL written to settings (U5)."""
    settings_repo = _FakeSettingsRepo(_settings("gpt-4o"))
    profiles_repo = _FakeProfilesRepo({"gpt-4o": _profile("gpt-4o")})
    client = _FakeClient(fail_on_put=True)
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    # POST happened before the PUT blew up — order preserved.
    assert client.calls == ["post", "put"]
    # Exception captured into the status, not raised.
    assert status.ok is False
    assert "settings put exploded" in (status.error or "")
    assert status.sentinel_provider_id is None  # success status never built
    # Status write STILL happened (the U5 invariant).
    assert settings_repo.merged == [(USER_ID, {"sentinel_sync": status})]


def test_u5_post_failure_does_not_attempt_put_but_records_failure(monkeypatch):
    """A failing provider POST short-circuits the PUT yet still records 🔴."""
    settings_repo = _FakeSettingsRepo(_settings("gpt-4o"))
    profiles_repo = _FakeProfilesRepo({"gpt-4o": _profile("gpt-4o")})
    client = _FakeClient(fail_on_post=True)
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert client.calls == ["post"]  # PUT never attempted
    assert status.ok is False
    assert "provider upsert exploded" in (status.error or "")
    assert settings_repo.merged == [(USER_ID, {"sentinel_sync": status})]


def test_error_message_is_truncated_to_500_chars(monkeypatch):
    """str(exc)[:500] guards the chip from a pathologically long error body."""
    settings_repo = _FakeSettingsRepo(_settings("gpt-4o"))
    profiles_repo = _FakeProfilesRepo({"gpt-4o": _profile("gpt-4o")})

    long_msg = "x" * 2000

    class _LongBoomClient(_FakeClient):
        async def upsert_me_provider(self, jwt, body):  # type: ignore[override]
            self.calls.append("post")
            raise _Boom(long_msg)

    client = _LongBoomClient()
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    status = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert status.ok is False
    assert status.error is not None
    assert len(status.error) == 500


# ─── idempotency sanity — re-running yields the same end state (PRD G2) ──────


def test_idempotent_resync_pushes_again_with_same_result(monkeypatch):
    """Re-syncing the same profile re-POSTs (Sentinel upserts) and yields the
    same ok=True / provider id — the orchestrator carries no local dedupe state."""
    settings_repo = _FakeSettingsRepo(_settings("gpt-4o"))
    profiles_repo = _FakeProfilesRepo({"gpt-4o": _profile("gpt-4o")})
    client = _FakeClient(provider_id="prov_same")
    svc = _service(settings_repo, profiles_repo, client, monkeypatch)

    first = asyncio.run(svc.sync_user(USER_ID, LOGIN))
    second = asyncio.run(svc.sync_user(USER_ID, LOGIN))

    assert first.ok is True and second.ok is True
    assert first.sentinel_provider_id == second.sentinel_provider_id == "prov_same"
    # Two full POST→PUT cycles; no state leaked between calls.
    assert client.calls == ["post", "put", "post", "put"]
    assert len(settings_repo.merged) == 2
