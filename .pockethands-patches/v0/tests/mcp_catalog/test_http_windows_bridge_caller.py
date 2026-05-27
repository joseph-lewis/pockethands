"""Tests for `HttpWindowsBridgeCaller` (T-MP-30) — T-MP-32 deliverable.

The tracker asks for these tests "using `httpx_mock` or `respx`". Neither is
installed in the project venv (`.venv-ralph`) and the PRD forbids speculative
dependency bumps, so we drive the caller with httpx's OWN built-in
`httpx.MockTransport` instead — the httpx-native request-interception primitive
that respx/pytest_httpx are thin wrappers over. It needs no extra dependency and
runs identically on WSL.

`HttpWindowsBridgeCaller._post` constructs its `httpx.Client()` internally with
no `transport=` seam, so we monkeypatch `httpx.Client` to a factory that injects
a `MockTransport`. The handler records every request (method / path / Bearer
header / JSON body) and answers with a canned response, letting us assert both
what the caller SENDS to the windows-bridge and how it PARSES the reply.

Coverage:
  - clone_avd  → POST /avd/clone {user_safe_id}; parses {avd_name, adb_port}.
  - clone_avd fallbacks: server omits adb_port → deterministic derived port;
    server sends a bool adb_port (int subclass) → rejected, derived; server
    omits avd_name → derived `AVD_<uid>_Pixel6API34`.
  - delete_avd → POST /avd/delete {user_safe_id}; returns None.
  - start_emulator / snapshot → POST /emulator/{start,snapshot}
    {avd_name, adb_port} (the hibernation-path methods T-MP-30 also requires).
  - every call carries `Authorization: Bearer <token>`.
  - a non-2xx reply raises `httpx.HTTPStatusError` (`raise_for_status`).
  - an unset base_url (no arg, no env) raises RuntimeError before any HTTP call.
  - base_url / token default to WINDOWS_BRIDGE_URL / WINDOWS_BRIDGE_TOKEN env.
  - a trailing slash on base_url is stripped (no `//avd/clone`).
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field

import httpx
import pytest

from openhands.server.mcp_catalog.per_user_category_c_actions import (
    AvdInfo,
    HttpWindowsBridgeCaller,
    _avd_name_for,
    _derive_adb_port,
)


# ─── httpx.MockTransport recorder ─────────────────────────────────────────────


@dataclass
class _RecordedRequest:
    method: str
    path: str
    url: str
    authorization: str | None
    body: dict


@dataclass
class _BridgeRecorder:
    """Records each request and answers per-path with a canned (status, body).

    `responses` maps a request path to `(status_code, json_body)`; an unmapped
    path defaults to `(200, {})` (the empty-body case the caller's fallbacks
    must survive)."""

    responses: dict[str, tuple[int, dict]] = field(default_factory=dict)
    requests: list[_RecordedRequest] = field(default_factory=list)

    def handler(self, request: httpx.Request) -> httpx.Response:
        raw = request.content
        body = json.loads(raw) if raw else {}
        self.requests.append(
            _RecordedRequest(
                method=request.method,
                path=request.url.path,
                url=str(request.url),
                authorization=request.headers.get('authorization'),
                body=body,
            )
        )
        status, payload = self.responses.get(request.url.path, (200, {}))
        return httpx.Response(status, json=payload)

    def only(self) -> _RecordedRequest:
        assert len(self.requests) == 1, f'expected 1 request, got {self.requests}'
        return self.requests[0]


@pytest.fixture
def recorder(monkeypatch: pytest.MonkeyPatch) -> _BridgeRecorder:
    """Install a `_BridgeRecorder` behind a monkeypatched `httpx.Client`.

    The caller builds `httpx.Client(timeout=...)` itself, so we wrap the real
    constructor in a factory that injects our `MockTransport` — every client
    the caller opens for the duration of the test routes through the recorder.
    """
    rec = _BridgeRecorder()
    transport = httpx.MockTransport(rec.handler)
    real_client = httpx.Client

    def factory(*args: object, **kwargs: object) -> httpx.Client:
        kwargs['transport'] = transport
        return real_client(*args, **kwargs)

    monkeypatch.setattr(httpx, 'Client', factory)
    # A clean env so the default-from-env tests are deterministic; the cases
    # that exercise env defaults set the vars explicitly.
    monkeypatch.delenv('WINDOWS_BRIDGE_URL', raising=False)
    monkeypatch.delenv('WINDOWS_BRIDGE_TOKEN', raising=False)
    return rec


def _caller(token: str = 'tok-abc') -> HttpWindowsBridgeCaller:
    return HttpWindowsBridgeCaller(base_url='http://bridge.local:6100', token=token)


# ─── clone_avd ────────────────────────────────────────────────────────────────


def test_clone_avd_posts_and_parses_server_response(recorder: _BridgeRecorder) -> None:
    recorder.responses['/avd/clone'] = (
        200, {'avd_name': 'AVD_joseph-lewis_Pixel6API34', 'adb_port': 5560, 'cloned': True},
    )
    info = _caller().clone_avd('joseph-lewis')

    assert info == AvdInfo(avd_name='AVD_joseph-lewis_Pixel6API34', adb_port=5560)
    req = recorder.only()
    assert req.method == 'POST'
    assert req.path == '/avd/clone'
    assert req.body == {'user_safe_id': 'joseph-lewis'}
    assert req.authorization == 'Bearer tok-abc'


def test_clone_avd_derives_port_when_server_omits_it(recorder: _BridgeRecorder) -> None:
    """The live bridge returns only {avd_name, cloned} — no adb_port. The caller
    must fall back to its deterministic derived console port."""
    recorder.responses['/avd/clone'] = (
        200, {'avd_name': 'AVD_brother_Pixel6API34', 'cloned': False},
    )
    info = _caller().clone_avd('brother')

    assert info.avd_name == 'AVD_brother_Pixel6API34'
    assert info.adb_port == _derive_adb_port('brother')


def test_clone_avd_rejects_bool_adb_port(recorder: _BridgeRecorder) -> None:
    """`bool` is an `int` subclass — a stray `adb_port: true` must NOT be taken
    as a port; the caller derives one instead."""
    recorder.responses['/avd/clone'] = (200, {'avd_name': 'AVD_x_Pixel6API34', 'adb_port': True})
    info = _caller().clone_avd('joseph-lewis')

    assert info.adb_port == _derive_adb_port('joseph-lewis')
    assert info.adb_port is not True


def test_clone_avd_derives_avd_name_when_server_omits_it(recorder: _BridgeRecorder) -> None:
    """An empty reply body → both fields are derived from the user id."""
    recorder.responses['/avd/clone'] = (200, {})
    info = _caller().clone_avd('joseph-lewis')

    assert info.avd_name == _avd_name_for('joseph-lewis')
    assert info.adb_port == _derive_adb_port('joseph-lewis')


# ─── delete_avd ───────────────────────────────────────────────────────────────


def test_delete_avd_posts_to_delete_endpoint(recorder: _BridgeRecorder) -> None:
    recorder.responses['/avd/delete'] = (200, {'deleted': True})
    result = _caller().delete_avd('joseph-lewis')

    assert result is None
    req = recorder.only()
    assert req.path == '/avd/delete'
    assert req.body == {'user_safe_id': 'joseph-lewis'}
    assert req.authorization == 'Bearer tok-abc'


# ─── start_emulator / snapshot (hibernation path) ────────────────────────────


def test_start_emulator_posts_avd_name_and_adb_port(recorder: _BridgeRecorder) -> None:
    _caller().start_emulator('joseph-lewis')

    req = recorder.only()
    assert req.path == '/emulator/start'
    assert req.body == {
        'avd_name': _avd_name_for('joseph-lewis'),
        'adb_port': _derive_adb_port('joseph-lewis'),
    }
    assert req.authorization == 'Bearer tok-abc'


def test_snapshot_posts_avd_name_and_adb_port(recorder: _BridgeRecorder) -> None:
    _caller().snapshot('brother')

    req = recorder.only()
    assert req.path == '/emulator/snapshot'
    assert req.body == {
        'avd_name': _avd_name_for('brother'),
        'adb_port': _derive_adb_port('brother'),
    }


# ─── error / auth / config paths ─────────────────────────────────────────────


@pytest.mark.parametrize('status', [401, 403, 404, 500, 503])
def test_non_2xx_reply_raises_http_status_error(
    recorder: _BridgeRecorder, status: int,
) -> None:
    """`raise_for_status` surfaces a bad bridge reply as an exception — RC3c's
    create/remove paths catch it and record a `success=False` action."""
    recorder.responses['/avd/clone'] = (status, {'detail': 'nope'})
    with pytest.raises(httpx.HTTPStatusError):
        _caller().clone_avd('joseph-lewis')


def test_missing_base_url_raises_runtime_error_before_any_http(
    recorder: _BridgeRecorder,
) -> None:
    """No base_url (arg empty, env unset) → a clear RuntimeError, no HTTP call."""
    caller = HttpWindowsBridgeCaller(base_url='', token='tok')
    with pytest.raises(RuntimeError, match='WINDOWS_BRIDGE_URL'):
        caller.clone_avd('joseph-lewis')
    assert recorder.requests == []


def test_base_url_and_token_default_from_env(
    recorder: _BridgeRecorder, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Constructed with no args, the caller reads WINDOWS_BRIDGE_URL /
    WINDOWS_BRIDGE_TOKEN from the environment (so prod needs no explicit wiring).
    """
    monkeypatch.setenv('WINDOWS_BRIDGE_URL', 'http://env-bridge:6100')
    monkeypatch.setenv('WINDOWS_BRIDGE_TOKEN', 'env-token')
    recorder.responses['/avd/clone'] = (200, {'avd_name': 'AVD_u_Pixel6API34', 'adb_port': 5554})

    HttpWindowsBridgeCaller().clone_avd('u')

    req = recorder.only()
    assert req.url == 'http://env-bridge:6100/avd/clone'
    assert req.authorization == 'Bearer env-token'


def test_trailing_slash_on_base_url_is_stripped(recorder: _BridgeRecorder) -> None:
    """A trailing slash must not produce `http://host//avd/clone`."""
    HttpWindowsBridgeCaller(base_url='http://bridge.local:6100/', token='t').delete_avd('u')

    assert recorder.only().url == 'http://bridge.local:6100/avd/delete'
