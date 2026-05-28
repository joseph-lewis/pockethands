"""Integration test I1 — end-to-end PocketHands→Sentinel sync (PRD §8.2; task P1.9).

Acceptance (verbatim from the tracker line P1.9):
    Integration test I1 — end-to-end: ``PUT /api/v1/settings`` setting
    ``default_sentinel_review_profile`` triggers the sync against a MOCKED Sentinel
    HTTP server that records ``/v1/me/providers`` + ``/v1/me/settings``, and the
    user's ``sentinel_sync`` record reflects success (PRD §8.2 I1).

Why this is an *integration* test (vs the U-series unit tests)
--------------------------------------------------------------
The unit tests stub the boundaries: ``test_service.py`` (U5) drives the service
with a ``_FakeClient`` that never touches HTTP, and ``test_client.py`` (U2) drives
the client with an ``httpx.MockTransport``. I1 instead wires the WHOLE real chain
together and only mocks the far end — Sentinel itself — as a *real* HTTP server:

    on_settings_updated (real hook, change-detection + fire-and-forget spawn)
        → SentinelSyncService.sync_user (real orchestrator)
            → SentinelClient (real httpx.AsyncClient over real localhost TCP)
                → mock Sentinel HTTP server (stdlib threaded, records both routes)
        → settings_repo.merge (real status write-back)

So this exercises the genuine wire contract end-to-end: the real
``model_dump(by_alias=True)`` serialization lands on the socket as camelCase keys,
the bearer header travels over a real connection, the POST-then-PUT ordering is
observed by the server, and the success status (with Sentinel's provider id) is
persisted back onto the user's settings.

The ``PUT /api/v1/settings`` route is an upstream OpenHands route, not part of this
overlay; per ``hooks.py`` its handler notifies ``on_settings_updated`` AFTER it
persists the change. We reproduce exactly that seam: the fake settings repo holds
the just-persisted selection, then the hook is invoked with the old/new dicts —
which is what the real PUT handler does.

``mint_sentinel_jwt`` is monkeypatched to a constant token (minting itself is U1's
concern in ``test_jwt.py``; here we only assert the bearer travels to Sentinel), so
no RS256 keypair is generated. The mock server binds an ephemeral localhost port
and is torn down in a fixture, so the test is hermetic and never reaches the real
network. Async paths run under a single ``asyncio.run`` loop (no pytest-asyncio
dependency), mirroring the sibling sentinel_sync tests.

    .venv-ralph/bin/python -m pytest tests/sentinel_sync/test_integration_i1.py
"""

from __future__ import annotations

import asyncio
import http.server
import json
import threading
import types
from typing import Any, Optional

import pytest

pytest.importorskip("pydantic")  # backs SentinelSyncStatus + the wire models
pytest.importorskip("httpx")  # the real client speaks httpx over real TCP
pytest.importorskip("jwt")  # PyJWT, imported by jwt.py at module load

from openhands.server.sentinel_sync import service as service_mod  # noqa: E402
from openhands.server.sentinel_sync.client import SentinelClient  # noqa: E402
from openhands.server.sentinel_sync.hooks import SentinelSyncHooks  # noqa: E402
from openhands.server.sentinel_sync.service import SentinelSyncService  # noqa: E402
from openhands.server.settings.schema import SentinelSyncStatus  # noqa: E402

USER_ID = "github:1234567"
LOGIN = "octocat"
FAKE_JWT = "header.sentinel-aud.signature"  # what mint_sentinel_jwt is stubbed to
LINKED_KEY = "default_sentinel_review_profile"
PROVIDER_ID = "prov_e2e_abc123"  # what the mock Sentinel returns from the POST


# ─── mock Sentinel HTTP server (records /v1/me/providers + /v1/me/settings) ───


class _MockSentinelServer:
    """A real localhost HTTP server standing in for Sentinel's ``/v1/me/*`` API.

    Records each request (method, path, bearer, decoded JSON body) on
    ``self.requests`` and returns canned 201/200 JSON. Bound to an ephemeral port
    on 127.0.0.1 so the test never reaches the real network and never collides with
    a parallel Ralph loop. Run in a daemon thread; ``stop()`` shuts it down cleanly
    so a wedged server can't hang the iteration.
    """

    def __init__(self) -> None:
        self.requests: list[dict[str, Any]] = []
        self.provider_id = PROVIDER_ID
        self._httpd = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0), self._make_handler()
        )
        self.port = self._httpd.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}"
        self._thread = threading.Thread(
            target=self._httpd.serve_forever, name="mock-sentinel", daemon=True
        )

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=5)

    def _make_handler(self) -> type[http.server.BaseHTTPRequestHandler]:
        server = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            # Silence the default per-request stderr logging (keeps test output clean).
            def log_message(self, *args: Any) -> None:  # noqa: D401
                return

            def _record_and_reply(self, status: int, body: dict) -> None:
                length = int(self.headers.get("Content-Length", 0) or 0)
                raw = self.rfile.read(length) if length else b""
                try:
                    parsed = json.loads(raw) if raw else None
                except json.JSONDecodeError:
                    parsed = None
                server.requests.append(
                    {
                        "method": self.command,
                        "path": self.path,
                        "authorization": self.headers.get("Authorization"),
                        "json": parsed,
                    }
                )
                payload = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def do_POST(self) -> None:  # noqa: N802 - stdlib handler naming
                if self.path == "/v1/me/providers":
                    self._record_and_reply(201, {"id": server.provider_id})
                else:  # pragma: no cover - guards against an unexpected route
                    self._record_and_reply(404, {"error": f"unexpected {self.path}"})

            def do_PUT(self) -> None:  # noqa: N802 - stdlib handler naming
                if self.path == "/v1/me/settings":
                    self._record_and_reply(200, {})
                else:  # pragma: no cover - guards against an unexpected route
                    self._record_and_reply(404, {"error": f"unexpected {self.path}"})

        return _Handler


@pytest.fixture
def sentinel_server():
    """Yield a started mock Sentinel HTTP server; tear it down afterwards."""
    server = _MockSentinelServer()
    server.start()
    try:
        yield server
    finally:
        server.stop()


# ─── repo fakes (the upstream OH repos don't exist on a bare host) ────────────


class _FakeSettingsRepo:
    """Holds the just-persisted selection + the written-back sync status.

    ``get`` returns the current settings (as the PUT handler would have already
    persisted them); ``merge`` applies the patch — so after the sync,
    ``self.sentinel_sync`` is the SentinelSyncStatus the service wrote (PRD §8.2:
    "the user's sentinel_sync record reflects success").
    """

    def __init__(self, profile: Optional[str]) -> None:
        self._profile = profile
        self._sentinel_sync: Optional[SentinelSyncStatus] = None
        self.merged: list[tuple[str, dict]] = []

    async def get(self, user_id: str) -> Any:
        return types.SimpleNamespace(
            default_sentinel_review_profile=self._profile,
            sentinel_sync=self._sentinel_sync,
        )

    async def merge(self, user_id: str, patch: dict) -> None:
        self.merged.append((user_id, patch))
        if "sentinel_sync" in patch:
            self._sentinel_sync = patch["sentinel_sync"]

    @property
    def sentinel_sync(self) -> Optional[SentinelSyncStatus]:
        return self._sentinel_sync


class _FakeProfilesRepo:
    def __init__(self, profiles: dict[str, Any]) -> None:
        self._profiles = profiles

    async def get(self, user_id: str, profile_name: str) -> Optional[Any]:
        return self._profiles.get(profile_name)


def _profile(name: str = "gpt-4o") -> Any:
    return types.SimpleNamespace(
        name=name,
        base_url="https://api.openai.com/v1",
        api_key="sk-secret",
        model="gpt-4o",
    )


def _wire_real_stack(server: _MockSentinelServer, profile_name: Optional[str]):
    """Build the REAL hook→service→client stack pointed at the mock server."""
    settings_repo = _FakeSettingsRepo(profile_name)
    profiles_repo = _FakeProfilesRepo(
        {"gpt-4o": _profile("gpt-4o")} if profile_name else {}
    )
    # Real client over real TCP (no transport injected → httpx default transport).
    client = SentinelClient(server.base_url)
    service = SentinelSyncService(settings_repo, profiles_repo, client)
    hooks = SentinelSyncHooks(service)
    return settings_repo, hooks


async def _drain(hooks: SentinelSyncHooks) -> None:
    """Await any fire-and-forget sync the hook spawned (empty set = no-op)."""
    pending = list(hooks._pending)
    if pending:
        await asyncio.gather(*pending)


# ─── I1 — the end-to-end happy path ───────────────────────────────────────────


def test_i1_settings_change_syncs_to_sentinel_and_records_success(
    sentinel_server, monkeypatch
):
    """Setting default_sentinel_review_profile drives a real sync to the mock
    Sentinel: both routes are hit in order, the wire bodies match the profile, and
    the user's sentinel_sync record reflects success (PRD §8.2 I1)."""
    monkeypatch.setattr(service_mod, "mint_sentinel_jwt", lambda *a, **k: FAKE_JWT)
    settings_repo, hooks = _wire_real_stack(sentinel_server, profile_name="gpt-4o")

    async def _run() -> None:
        # The PUT /api/v1/settings handler persisted the new selection, then
        # notified the hook with the old/new settings dicts (see hooks.py).
        await hooks.on_settings_updated(
            USER_ID,
            LOGIN,
            old={LINKED_KEY: None},
            new={LINKED_KEY: "gpt-4o"},
        )
        # A fire-and-forget sync was spawned; drain it so assertions are stable.
        assert len(hooks._pending) == 1
        await _drain(hooks)

    asyncio.run(_run())

    # The mock Sentinel recorded BOTH calls, POST provider strictly before PUT.
    routes = [(r["method"], r["path"]) for r in sentinel_server.requests]
    assert routes == [
        ("POST", "/v1/me/providers"),
        ("PUT", "/v1/me/settings"),
    ]

    post_req, put_req = sentinel_server.requests
    # The minted sentinel-aud bearer travelled on both real requests.
    assert post_req["authorization"] == f"Bearer {FAKE_JWT}"
    assert put_req["authorization"] == f"Bearer {FAKE_JWT}"
    # Provider POST body serialized by-alias → exactly the camelCase wire keys
    # Sentinel expects (PRD §3.1 step 3), built from the user's LlmProfile.
    assert post_req["json"] == {
        "name": "pockethands:gpt-4o",
        "baseUrl": "https://api.openai.com/v1",
        "apiToken": "sk-secret",
        "kind": "openai_compatible",
        "models": [{"name": "gpt-4o"}],
        "setAsUserDefault": True,
    }
    # Settings PUT carries the profile's model name (PRD §3.1 step 4).
    assert put_req["json"] == {"default_model_name": "gpt-4o"}

    # The user's sentinel_sync record reflects success, carrying Sentinel's
    # provider id (PRD §8.2 I1 — "reflects success").
    synced = settings_repo.sentinel_sync
    assert isinstance(synced, SentinelSyncStatus)
    assert synced.ok is True
    assert synced.error is None
    assert synced.sentinel_provider_id == PROVIDER_ID
    # Status written exactly once, for this user.
    assert len(settings_repo.merged) == 1
    assert settings_repo.merged[0][0] == USER_ID


def test_i1_unchanged_selection_makes_no_sentinel_calls(
    sentinel_server, monkeypatch
):
    """The change-detection gate is wired into the end-to-end path: re-saving the
    same selection fires NO sync, so the mock Sentinel sees zero traffic and no
    sync status is written (PRD §5.6 U6 observed through the real stack)."""
    monkeypatch.setattr(service_mod, "mint_sentinel_jwt", lambda *a, **k: FAKE_JWT)
    settings_repo, hooks = _wire_real_stack(sentinel_server, profile_name="gpt-4o")

    async def _run() -> None:
        await hooks.on_settings_updated(
            USER_ID,
            LOGIN,
            old={LINKED_KEY: "gpt-4o"},
            new={LINKED_KEY: "gpt-4o"},
        )
        assert hooks._pending == set()  # no task spawned
        await _drain(hooks)

    asyncio.run(_run())

    assert sentinel_server.requests == []  # gate held — no Sentinel traffic
    assert settings_repo.sentinel_sync is None
    assert settings_repo.merged == []
