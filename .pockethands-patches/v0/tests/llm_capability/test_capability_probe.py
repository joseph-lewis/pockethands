"""Unit tests for the §3 tool-calling capability probe (PRD GATE 1).

Two layers, both offline:

1. :func:`probe_model` — the pure probe core. The upstream ``/chat/completions``
   is mocked with an ``httpx.MockTransport`` so each ``reason`` enum value is
   asserted from a canned completion response, and the api_key is asserted to
   leak into NEITHER the response body NOR the outbound request payload (it is
   sent only as the bearer header, never echoed back).
2. The ``POST /{profile_name}/capability-probe`` route — profile resolution
   from a JWT-isolated ``settings.json`` on disk, 404 / 401 / 400 paths, and the
   key-safe response shape (``probe_model`` is stubbed so the route layer needs
   no network).

Async cores are driven via ``asyncio.run`` (the repo convention — see
``tests/ralph/test_ralph_routes.py``) so no ``pytest-asyncio`` is required. If
httpx / fastapi are absent (e.g. when collected on the Mac shell during a local
Ralph iter) the relevant layer skips cleanly — the deployed OpenHands image
always provides both.
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path

import pytest

# The route module imports both httpx (probe core) and fastapi (router); skip the
# whole suite cleanly when either is absent (e.g. the Mac shell during a local
# Ralph iter). The deployed OpenHands image always provides both.
httpx = pytest.importorskip('httpx')
pytest.importorskip('fastapi')

from openhands.server.routes import llm_capability as cap  # noqa: E402

# A sentinel API key we assert never appears in any response body.
_SECRET_KEY = 'sk-SUPER-SECRET-do-not-leak-1234567890'
_BASE = 'https://litellm.example.com/v1'


# --------------------------------------------------------------------------
# helpers — build an httpx.MockTransport that returns a canned completion
# --------------------------------------------------------------------------


def _transport(*, status: int, body: dict | str, capture: dict | None = None):
    """A MockTransport returning ``body`` at ``status``; records the request."""

    def handler(request: httpx.Request) -> httpx.Response:
        if capture is not None:
            capture['url'] = str(request.url)
            capture['headers'] = dict(request.headers)
            capture['content'] = request.content.decode('utf-8')
        if isinstance(body, str):
            return httpx.Response(status, text=body)
        return httpx.Response(status, json=body)

    return httpx.MockTransport(handler)


def _tool_call_completion(name: str = 'report_ok') -> dict:
    return {
        'choices': [
            {
                'finish_reason': 'tool_calls',
                'message': {
                    'role': 'assistant',
                    'content': None,
                    'tool_calls': [
                        {
                            'id': 'call_1',
                            'type': 'function',
                            'function': {
                                'name': name,
                                'arguments': '{"status": "ready"}',
                            },
                        }
                    ],
                },
            }
        ]
    }


def _prose_completion() -> dict:
    return {
        'choices': [
            {
                'finish_reason': 'stop',
                'message': {
                    'role': 'assistant',
                    'content': "Sure! I'm ready to help.",
                },
            }
        ]
    }


def _probe(transport, *, model='cp/claude-opus-4-8', api_key=_SECRET_KEY):
    return asyncio.run(
        cap.probe_model(model, _BASE, api_key, transport=transport)
    )


# --------------------------------------------------------------------------
# probe_model — reason enum classification
# --------------------------------------------------------------------------


def test_ok_when_model_emits_tool_call():
    res = _probe(_transport(status=200, body=_tool_call_completion()))
    assert res['agentic_capable'] is True
    assert res['reason'] == cap.REASON_OK
    assert res['probe_latency_ms'] >= 0


def test_no_tool_call_is_the_sonnet_wedge():
    res = _probe(_transport(status=200, body=_prose_completion()))
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_NO_TOOL_CALL
    assert res['reason'] in cap.HARD_FAIL_REASONS


def test_content_filter_finish_reason_is_refused():
    body = {'choices': [{'finish_reason': 'content_filter', 'message': {}}]}
    res = _probe(_transport(status=200, body=body))
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_REFUSED


def test_context_overflow_400_is_context_too_small():
    body = {'error': {'message': 'This model maximum context length is 8192 tokens'}}
    res = _probe(_transport(status=400, body=body))
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_CONTEXT_TOO_SMALL


def test_refusal_400_is_model_refused_prompt():
    body = {'error': {'message': 'Request blocked by content_policy'}}
    res = _probe(_transport(status=400, body=body))
    assert res['reason'] == cap.REASON_REFUSED


def test_401_is_unauthorized():
    body = {'error': {'message': 'invalid api key'}}
    res = _probe(_transport(status=401, body=body))
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_UNAUTHORIZED


def test_5xx_is_provider_error_and_does_not_block():
    res = _probe(_transport(status=503, body='upstream down'))
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_PROVIDER_ERROR
    # provider_error is inconclusive — NOT a hard-fail that blocks the save.
    assert res['reason'] not in cap.HARD_FAIL_REASONS


def test_network_error_is_provider_error():
    def boom(request):
        raise httpx.ConnectError('connection refused')

    res = _probe(httpx.MockTransport(boom))
    assert res['reason'] == cap.REASON_PROVIDER_ERROR
    assert res['agentic_capable'] is False


def test_missing_model_or_base_url_is_provider_error():
    res = asyncio.run(cap.probe_model('', _BASE, _SECRET_KEY, transport=None))
    assert res['reason'] == cap.REASON_PROVIDER_ERROR
    res2 = asyncio.run(cap.probe_model('m', None, _SECRET_KEY, transport=None))
    assert res2['reason'] == cap.REASON_PROVIDER_ERROR


def test_context_window_captured_when_present():
    body = _tool_call_completion()
    body['context_window'] = 200000
    res = _probe(_transport(status=200, body=body))
    assert res['context_window'] == 200000


def test_context_window_none_when_absent():
    res = _probe(_transport(status=200, body=_tool_call_completion()))
    assert res['context_window'] is None


# --------------------------------------------------------------------------
# PER_ROLE_CASCADE — role-aware probing. The ADVISOR (oracle) role passes on a
# non-empty prose completion and does NOT require a tool call; the AGENTIC
# (worker / oracle_prime / default) role is unchanged.
# --------------------------------------------------------------------------

def _probe_role(transport, role, *, model='cp/claude-opus-4-8'):
    return asyncio.run(
        cap.probe_model(
            model, _BASE, _SECRET_KEY, role=role, transport=transport
        )
    )

def test_oracle_passes_on_prose_without_tool_call():
    # The Sonnet "wedge" (prose, no tool call) is a HARD FAIL for the worker,
    # but a PASS for the oracle — the overseer only needs to reason.
    res = _probe_role(
        _transport(status=200, body=_prose_completion()), 'oracle'
    )
    assert res['agentic_capable'] is True
    assert res['reason'] == cap.REASON_OK

def test_oracle_fails_on_empty_completion():
    body = {'choices': [{'finish_reason': 'stop',
                         'message': {'role': 'assistant', 'content': '   '}}]}
    res = _probe_role(_transport(status=200, body=body), 'oracle')
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_EMPTY_COMPLETION

def test_oracle_passes_when_model_tool_calls_anyway():
    # Agentic is a superset of advisor-capable → still a pass.
    res = _probe_role(
        _transport(status=200, body=_tool_call_completion()), 'oracle'
    )
    assert res['agentic_capable'] is True
    assert res['reason'] == cap.REASON_OK

def test_oracle_probe_sends_no_tools_in_body():
    cap_capture: dict = {}
    _probe_role(
        _transport(status=200, body=_prose_completion(), capture=cap_capture),
        'oracle',
    )
    sent = json.loads(cap_capture['content'])
    assert 'tools' not in sent
    assert 'tool_choice' not in sent

def test_worker_role_still_requires_tool_call():
    # Explicit worker role keeps the strict agentic gate (the prose wedge fails).
    res = _probe_role(
        _transport(status=200, body=_prose_completion()), 'worker'
    )
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_NO_TOOL_CALL

def test_unknown_role_defaults_to_agentic():
    res = _probe_role(
        _transport(status=200, body=_prose_completion()), 'totally-unknown'
    )
    assert res['agentic_capable'] is False
    assert res['reason'] == cap.REASON_NO_TOOL_CALL

def test_none_role_is_byte_for_byte_agentic():
    # The legacy client sends no role → strict agentic probe, tools present.
    cap_capture: dict = {}
    asyncio.run(
        cap.probe_model(
            'cp/x', _BASE, _SECRET_KEY, role=None,
            transport=_transport(
                status=200, body=_tool_call_completion(), capture=cap_capture
            ),
        )
    )
    sent = json.loads(cap_capture['content'])
    assert sent['tools'][0]['function']['name'] == 'report_ok'
    assert sent['tool_choice'] == 'auto'


# --------------------------------------------------------------------------
# read-timeout resolution (FOLLOW-UP T1: configurable, default raised to 30s)
# --------------------------------------------------------------------------


def test_probe_timeout_default_is_30s():
    # The old 8.0s ceiling was too tight for reasoning-Opus via the cp/ proxy.
    assert cap._DEFAULT_PROBE_TIMEOUT_SEC == 30.0


def test_probe_timeout_reads_env_override(monkeypatch):
    monkeypatch.setenv(cap._PROBE_TIMEOUT_ENV, '45')
    assert cap._probe_timeout_sec() == 45.0


def test_probe_timeout_falls_back_on_garbage_env(monkeypatch):
    monkeypatch.setenv(cap._PROBE_TIMEOUT_ENV, 'not-a-number')
    assert cap._probe_timeout_sec() == cap._DEFAULT_PROBE_TIMEOUT_SEC


def test_probe_timeout_clamps_below_floor(monkeypatch):
    # Sub-1s values are clamped back to the default to avoid spurious timeouts.
    monkeypatch.setenv(cap._PROBE_TIMEOUT_ENV, '0.1')
    assert cap._probe_timeout_sec() == cap._DEFAULT_PROBE_TIMEOUT_SEC


def test_probe_timeout_unset_uses_default(monkeypatch):
    monkeypatch.delenv(cap._PROBE_TIMEOUT_ENV, raising=False)
    assert cap._probe_timeout_sec() == 30.0


# --------------------------------------------------------------------------
# key-safety (GATE 1: api_key never in response; sent only as bearer header)
# --------------------------------------------------------------------------


def test_api_key_never_in_response_body():
    res = _probe(_transport(status=200, body=_tool_call_completion()))
    assert _SECRET_KEY not in json.dumps(res)
    assert 'api_key' not in res


def test_api_key_sent_as_bearer_but_not_in_payload():
    cap_box: dict = {}
    _probe(_transport(status=200, body=_tool_call_completion(), capture=cap_box))
    # The key authenticates the upstream call (bearer header)...
    assert cap_box['headers'].get('authorization') == f'Bearer {_SECRET_KEY}'
    # ...but is NEVER placed in the request body we control.
    assert _SECRET_KEY not in cap_box['content']


def test_provider_error_detail_has_no_key():
    def boom(request):
        raise httpx.ConnectError('connection refused')

    res = _probe(httpx.MockTransport(boom))
    assert _SECRET_KEY not in res['detail']


# --------------------------------------------------------------------------
# URL building + field reading (pure helpers)
# --------------------------------------------------------------------------


def test_chat_completions_url_handles_v1_and_bare_root():
    assert (
        cap._chat_completions_url('https://x/v1')
        == 'https://x/v1/chat/completions'
    )
    assert (
        cap._chat_completions_url('https://x/v1/')
        == 'https://x/v1/chat/completions'
    )
    assert cap._chat_completions_url('https://x') == 'https://x/v1/chat/completions'
    # idempotent if a full path is given
    assert (
        cap._chat_completions_url('https://x/v1/chat/completions')
        == 'https://x/v1/chat/completions'
    )


def test_str_field_reads_top_level_and_nested_llm():
    assert cap._str_field({'model': ' m '}, 'model') == 'm'
    assert cap._str_field({'llm': {'base_url': 'b'}}, 'base_url') == 'b'
    assert cap._str_field({'api_key': {'value': 'k'}}, 'api_key') == 'k'
    assert cap._str_field({}, 'model') is None


# --------------------------------------------------------------------------
# route layer — profile resolution + key-safe shape + 404/401/400
# --------------------------------------------------------------------------

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id):
        self._uid = user_id

    async def get_user_id(self):
        return self._uid


def _write_settings(users_root: Path, user_id: str, profiles: dict) -> None:
    d = users_root / user_id
    d.mkdir(parents=True, exist_ok=True)
    (d / 'settings.json').write_text(
        json.dumps({'llm_profiles': {'profiles': profiles}}), encoding='utf-8'
    )


def _client(monkeypatch, *, user_id='joseph:1', probe_result=None):
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(cap, 'get_user_auth', _fake_get_user_auth)

    fake = None
    if probe_result is not None:
        async def _fake_probe(model, base_url, api_key, **kw):
            _fake_probe.calls.append((model, base_url, api_key))
            return dict(probe_result)

        _fake_probe.calls = []
        monkeypatch.setattr(cap, 'probe_model', _fake_probe)
        fake = _fake_probe

    app = FastAPI()
    app.include_router(cap.llm_capability_router)
    return TestClient(app), fake


_OK_RESULT = {
    'agentic_capable': True,
    'reason': cap.REASON_OK,
    'detail': 'ok',
    'probe_latency_ms': 12,
    'context_window': 200000,
}


def test_route_resolves_profile_and_returns_key_safe_shape(tmp_path, monkeypatch):
    users_root = tmp_path / 'users'
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(users_root))
    _write_settings(
        users_root,
        'joseph:1',
        {
            'opus': {
                'model': 'cp/claude-opus-4-8',
                'base_url': _BASE,
                'api_key': _SECRET_KEY,
            }
        },
    )
    client, fake = _client(monkeypatch, probe_result=_OK_RESULT)

    resp = client.post('/api/v1/llm-profiles/opus/capability-probe')
    assert resp.status_code == 200
    data = resp.json()
    assert data['profile_name'] == 'opus'
    assert data['model'] == 'cp/claude-opus-4-8'
    assert data['agentic_capable'] is True
    assert data['reason'] == cap.REASON_OK
    # GATE 1: the key never reaches the client.
    assert _SECRET_KEY not in resp.text
    assert 'api_key' not in data
    # The resolved key WAS handed to the probe core (as the bearer source).
    assert fake.calls == [('cp/claude-opus-4-8', _BASE, _SECRET_KEY)]


def test_route_404_for_unknown_profile(tmp_path, monkeypatch):
    users_root = tmp_path / 'users'
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(users_root))
    _write_settings(users_root, 'joseph:1', {})
    client, _ = _client(monkeypatch, probe_result=_OK_RESULT)
    resp = client.post('/api/v1/llm-profiles/nope/capability-probe')
    assert resp.status_code == 404


def test_route_401_when_unauthenticated(tmp_path, monkeypatch):
    users_root = tmp_path / 'users'
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(users_root))
    client, _ = _client(monkeypatch, user_id=None, probe_result=_OK_RESULT)
    resp = client.post('/api/v1/llm-profiles/opus/capability-probe')
    assert resp.status_code == 401


def test_route_400_for_malformed_user_id(tmp_path, monkeypatch):
    users_root = tmp_path / 'users'
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(users_root))
    # '../evil' fails the traversal-safe regex in ralph_runner_profile.
    client, _ = _client(monkeypatch, user_id='../evil', probe_result=_OK_RESULT)
    resp = client.post('/api/v1/llm-profiles/opus/capability-probe')
    assert resp.status_code == 400
