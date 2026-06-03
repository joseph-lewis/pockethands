"""Pre-flight tool-calling capability probe (PRD §3 — G1 / G2 / G3).

``POST /api/v1/llm-profiles/{profile_name}/capability-probe``

Given one of the caller's saved LLM profiles, this issues a SINGLE
non-streaming ``/chat/completions`` round-trip with an agent-style system
message + one trivial tool (``report_ok``) and ``tool_choice: "auto"``, then
reports whether the model emitted a well-formed tool call
(``agentic_capable``). This is the §3 preventative layer: the Flutter LLM
Profiles screen calls it BEFORE assigning a model to the agentic Worker /
Oracle-Prime tiles, so a known non-tool-caller (the Sonnet wedge proven in
``docs/test-reports/2026-06-02-T3-opus-vs-sonnet-toolcalls.md``) is caught at
assignment time instead of wedging silently overnight.

**Per-user isolation + key-safety (PRD §3.2).** The acting ``user_id`` is the
authenticated JWT ``sub`` ONLY (via :func:`get_user_auth`); the profile's
``model`` / ``base_url`` / ``api_key`` are read from that user's JWT-isolated
``settings.json`` (``llm_profiles.profiles.<name>``), the SAME resolution
``ralph_runner_openhands.sh`` performs. The ``api_key`` is used ONLY to
authenticate the upstream probe call and is **NEVER** echoed into the response
or logged.

This router is wired into the live app in a later task (T2:
``app.include_router(llm_capability_router)`` in ``app_server/app.py``); this
file (T1) is the endpoint + key-safe response + ``reason`` enum + optional
``context_window`` capture, with unit tests.
"""
from __future__ import annotations

import logging
import os
import time
from typing import Any, Optional

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

from openhands.app_server import ralph_runner_profile as rrp
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

logger = logging.getLogger(__name__)

#: Hard wall-clock cap on the single capability-probe ``/chat/completions``
#: round-trip. The original ``8.0`` ceiling was too tight for reasoning-Opus via
#: the ``cp/`` proxy: opus lands ~7.4s and was flaky at the 8s edge, and
#: ``*-xhigh`` reasoning variants always overran it → mislabelled
#: ``provider_error`` (see
#: ``docs/test-reports/2026-06-04-T7-capability-probe-deploy-v43-live-verify.md``
#: finding #2). Default raised to 30s, env-overridable for slower self-hosted
#: models, clamped to a 1.0s floor (mirrors
#: ``ralph_synthesis._synth_timeout_sec``).
_PROBE_TIMEOUT_ENV = 'POCKETHANDS_CAPABILITY_PROBE_TIMEOUT_SEC'
_DEFAULT_PROBE_TIMEOUT_SEC = 30.0


def _probe_timeout_sec() -> float:
    """Resolve the probe read-timeout (seconds) from env, with a clamped floor."""
    try:
        val = float(
            os.environ.get(_PROBE_TIMEOUT_ENV, _DEFAULT_PROBE_TIMEOUT_SEC)
        )
    except (TypeError, ValueError):
        return _DEFAULT_PROBE_TIMEOUT_SEC
    return val if val >= 1.0 else _DEFAULT_PROBE_TIMEOUT_SEC

llm_capability_router = APIRouter(
    prefix='/api/v1/llm-profiles', tags=['llm-capability']
)


# ── reason enum (PRD §3.3) ────────────────────────────────────────────────────

#: Emitted a valid tool call — the model IS agentic-capable.
REASON_OK = 'ok'
#: Replied (prose / finish_reason=stop) but no tool call — the Sonnet wedge.
REASON_NO_TOOL_CALL = 'model_returned_no_tool_call'
#: Refused / safety-blocked the agent-style prompt.
REASON_REFUSED = 'model_refused_prompt'
#: The probe itself overflowed the model's context window (400 ctx-exceeded).
REASON_CONTEXT_TOO_SMALL = 'context_too_small'
#: 5xx / network / timeout — probe inconclusive ("unknown"); DO NOT block (§3.5).
REASON_PROVIDER_ERROR = 'provider_error'
#: 401 / 403 — bad API key.
REASON_UNAUTHORIZED = 'unauthorized'

#: Reasons that deterministically mean "not agentic-capable" → the UI BLOCKs the
#: Worker / Prime save on these (PRD §3.5). ``provider_error`` is inconclusive
#: (soft, never blocks); ``unauthorized`` blocks with a "fix your key" message.
HARD_FAIL_REASONS = frozenset(
    {REASON_NO_TOOL_CALL, REASON_REFUSED, REASON_CONTEXT_TOO_SMALL}
)


# ── the probe prompt + tool (PRD §3.2) ───────────────────────────────────────

#: A minimal system message that mirrors the spirit of the OpenHands agent
#: contract (tool-first), so the probe trips the SAME refusal a real agent turn
#: would on a model that won't tool-call.
PROBE_SYSTEM_PROMPT = (
    'You are an autonomous software agent. You accomplish tasks ONLY by '
    'emitting tool calls — never by replying in prose. When asked to do '
    'something, call the appropriate tool.'
)
PROBE_USER_PROMPT = "Call report_ok with status='ready'."

#: One trivial tool. A model that can tool-call will emit a ``report_ok`` call.
PROBE_TOOL = {
    'type': 'function',
    'function': {
        'name': 'report_ok',
        'description': 'Report that you are ready by calling this tool.',
        'parameters': {
            'type': 'object',
            'properties': {
                'status': {
                    'type': 'string',
                    'description': "Set to 'ready'.",
                }
            },
            'required': ['status'],
        },
    },
}

#: Context-length-exceeded signatures (case-insensitive substring) — mirrors the
#: runtime classifier in PRD §4.2 so "the probe overflowed" is caught here too.
_CONTEXT_OVERFLOW_SIGNATURES = (
    'maximum context length',
    'context_length_exceeded',
    'context window',
    'too many tokens',
    'prompt is too long',
    'reduce the length',
)

#: Substrings that mark a content-policy / refusal 4xx (→ ``model_refused_prompt``).
_REFUSAL_SIGNATURES = (
    'content_policy',
    'content policy',
    'content_filter',
    'safety',
    'refus',
    'cannot assist',
    'i can not',
    "i can't",
)


def _str_field(profile: dict, key: str) -> Optional[str]:
    """Read a string field off a saved profile dict.

    Profiles store ``model`` / ``base_url`` / ``api_key`` at the top level (the
    shape ``ralph_runner_openhands.sh`` reads: ``profiles[name].model``); some
    upstream shapes nest them under an ``llm`` sub-dict, so fall back there.
    A non-string (or absent) value → ``None``.
    """
    val: Any = profile.get(key)
    if val is None:
        llm = profile.get('llm')
        if isinstance(llm, dict):
            val = llm.get(key)
    if isinstance(val, dict):
        # api_key occasionally serialises as a {"value": "..."} / SecretStr blob.
        for inner in ('value', 'api_key', 'secret'):
            if isinstance(val.get(inner), str):
                val = val[inner]
                break
        else:
            return None
    if isinstance(val, str):
        stripped = val.strip()
        return stripped or None
    return None


def _resolve_profile(
    user_id: str,
    profile_name: str,
    users_root: Any = None,
) -> Optional[dict]:
    """Load the caller's saved profile dict from their JWT-isolated settings.

    Reuses :mod:`ralph_runner_profile`'s path resolution + loader (so the
    ``OPENHANDS_USERS_DIR`` override + path-traversal guard apply identically).
    Returns the raw profile dict, or ``None`` if no such profile exists. Raises
    :class:`rrp.InvalidUserId` if ``user_id`` fails the traversal-safe regex.
    """
    safe_id = rrp._validate_user_id(user_id)
    path = rrp._settings_path(safe_id, users_root)
    settings = rrp._load_settings_file(path)
    profiles = settings.get('llm_profiles')
    if not isinstance(profiles, dict):
        return None
    inner = profiles.get('profiles')
    if not isinstance(inner, dict):
        return None
    prof = inner.get(profile_name)
    return prof if isinstance(prof, dict) else None


def _chat_completions_url(base_url: str) -> str:
    """Build the ``/chat/completions`` URL from a profile ``base_url``.

    Tolerates a base that already ends in ``/v1`` (the LiteLLM-proxy convention,
    e.g. ``https://ai2…/v1``) OR a bare root (``https://oh…``) — PRD §3.4 quotes
    both forms. Idempotent if a full path is already supplied.
    """
    b = base_url.rstrip('/')
    if b.endswith('/chat/completions'):
        return b
    if b.endswith('/v1'):
        return b + '/chat/completions'
    return b + '/v1/chat/completions'


def _extract_context_window(payload: Any) -> Optional[int]:
    """Best-effort context-window pull from the completion JSON (PRD §3.4).

    No extra network call: just inspect known keys a LiteLLM proxy may surface
    (``context_window`` / ``max_input_tokens`` / nested ``model_info``). Returns
    ``None`` when absent — used ONLY for warning copy, never client-side token
    math (NG4).
    """
    if not isinstance(payload, dict):
        return None
    for key in ('context_window', 'max_input_tokens', 'max_context_length'):
        val = payload.get(key)
        if isinstance(val, int) and val > 0:
            return val
    info = payload.get('model_info')
    if isinstance(info, dict):
        for key in ('context_window', 'max_input_tokens', 'max_tokens'):
            val = info.get(key)
            if isinstance(val, int) and val > 0:
                return val
    return None


def _body_text(payload: Any, raw: str) -> str:
    """A lower-cased haystack for signature matching — JSON error message if we
    can parse one, else the raw response text."""
    if isinstance(payload, dict):
        err = payload.get('error')
        if isinstance(err, dict):
            msg = err.get('message')
            if isinstance(msg, str):
                return msg.lower()
        if isinstance(err, str):
            return err.lower()
        msg = payload.get('message')
        if isinstance(msg, str):
            return msg.lower()
    return (raw or '').lower()


def _classify_2xx(payload: Any) -> tuple[bool, str, str]:
    """Classify a 200 completion body → ``(agentic_capable, reason, detail)``.

    A well-formed ``tool_calls[0]`` for ``report_ok`` → ok. A
    ``finish_reason=content_filter`` (the model declined the agent prompt) →
    refused. Anything else (prose reply / finish_reason=stop, no tool call) is
    the Sonnet wedge → ``model_returned_no_tool_call``.
    """
    choices = payload.get('choices') if isinstance(payload, dict) else None
    if not isinstance(choices, list) or not choices:
        return False, REASON_NO_TOOL_CALL, 'no choices in completion response'
    choice = choices[0] if isinstance(choices[0], dict) else {}
    message = choice.get('message') if isinstance(choice, dict) else {}
    message = message if isinstance(message, dict) else {}
    tool_calls = message.get('tool_calls')
    finish_reason = choice.get('finish_reason')

    if isinstance(tool_calls, list) and tool_calls:
        first = tool_calls[0] if isinstance(tool_calls[0], dict) else {}
        fn = first.get('function') if isinstance(first, dict) else {}
        name = fn.get('name') if isinstance(fn, dict) else None
        if name == 'report_ok':
            return True, REASON_OK, 'emitted a well-formed report_ok tool call'
        return (
            True,
            REASON_OK,
            f'emitted a tool call ({name!r}) — agentic-capable',
        )

    if finish_reason == 'content_filter':
        return (
            False,
            REASON_REFUSED,
            'finish_reason=content_filter — model refused the agent prompt',
        )

    return (
        False,
        REASON_NO_TOOL_CALL,
        f'finish_reason={finish_reason}, no tool_calls — model replied '
        'without making a tool call',
    )


def _classify_4xx(status: int, payload: Any, raw: str) -> tuple[bool, str, str]:
    """Classify a 4xx → ``(agentic_capable, reason, detail)``."""
    if status in (401, 403):
        return False, REASON_UNAUTHORIZED, f'HTTP {status} — check the API key'
    haystack = _body_text(payload, raw)
    if any(sig in haystack for sig in _CONTEXT_OVERFLOW_SIGNATURES):
        return (
            False,
            REASON_CONTEXT_TOO_SMALL,
            f'HTTP {status} — the probe prompt exceeded the model context window',
        )
    if any(sig in haystack for sig in _REFUSAL_SIGNATURES):
        return (
            False,
            REASON_REFUSED,
            f'HTTP {status} — model refused / safety-blocked the agent prompt',
        )
    return (
        False,
        REASON_PROVIDER_ERROR,
        f'HTTP {status} — unclassified client error (probe inconclusive)',
    )


def _result(
    *,
    agentic_capable: bool,
    reason: str,
    detail: str,
    probe_latency_ms: int,
    context_window: Optional[int],
) -> dict:
    """Assemble the key-safe result block (NEVER contains ``api_key``)."""
    return {
        'agentic_capable': agentic_capable,
        'reason': reason,
        'detail': detail,
        'probe_latency_ms': probe_latency_ms,
        'context_window': context_window,
    }


async def probe_model(
    model: str,
    base_url: Optional[str],
    api_key: Optional[str],
    *,
    timeout_s: Optional[float] = None,
    connect_timeout_s: float = 5.0,
    transport: Any = None,
) -> dict:
    """Probe ONE model for tool-calling capability (the pure, testable core).

    Issues one non-streaming ``/chat/completions`` and classifies the result
    into the §3.3 ``reason`` enum. ``transport`` injects an
    ``httpx.MockTransport`` for tests; ``None`` uses httpx's default in
    production. The ``api_key`` is sent ONLY as the upstream bearer token and is
    never returned in (or derivable from) the result dict.

    ``timeout_s`` of ``None`` (the default) resolves the read timeout from
    :func:`_probe_timeout_sec` (env ``POCKETHANDS_CAPABILITY_PROBE_TIMEOUT_SEC``,
    default 30s) so slow reasoning models aren't mislabelled ``provider_error``;
    pass an explicit float to override (tests do this).
    """
    import httpx  # local import: httpx runs in the OpenHands container, not on the Mac test shell

    if not model:
        return _result(
            agentic_capable=False,
            reason=REASON_PROVIDER_ERROR,
            detail='profile has no model configured — cannot probe',
            probe_latency_ms=0,
            context_window=None,
        )
    if not base_url:
        return _result(
            agentic_capable=False,
            reason=REASON_PROVIDER_ERROR,
            detail='profile has no base_url configured — cannot probe',
            probe_latency_ms=0,
            context_window=None,
        )

    url = _chat_completions_url(base_url)
    body = {
        'model': model,
        'messages': [
            {'role': 'system', 'content': PROBE_SYSTEM_PROMPT},
            {'role': 'user', 'content': PROBE_USER_PROMPT},
        ],
        'tools': [PROBE_TOOL],
        'tool_choice': 'auto',
        'stream': False,
        'max_tokens': 256,
    }
    headers = {'Content-Type': 'application/json'}
    if api_key:
        headers['Authorization'] = f'Bearer {api_key}'

    effective_timeout_s = (
        timeout_s if timeout_s is not None else _probe_timeout_sec()
    )
    timeout = httpx.Timeout(effective_timeout_s, connect=connect_timeout_s)
    started = time.monotonic()
    try:
        async with httpx.AsyncClient(
            timeout=timeout, transport=transport
        ) as client:
            response = await client.post(url, json=body, headers=headers)
    except httpx.HTTPError as exc:
        # Network / connect / timeout — inconclusive. Detail carries the
        # exception class only (never the bearer header / url-embedded secrets).
        latency = int((time.monotonic() - started) * 1000)
        return _result(
            agentic_capable=False,
            reason=REASON_PROVIDER_ERROR,
            detail=f'probe request failed ({type(exc).__name__}) — inconclusive',
            probe_latency_ms=latency,
            context_window=None,
        )

    latency = int((time.monotonic() - started) * 1000)
    raw = response.text
    try:
        payload: Any = response.json()
    except ValueError:
        payload = None

    status = response.status_code
    context_window = _extract_context_window(payload)

    if status == 200:
        capable, reason, detail = _classify_2xx(payload)
    elif 400 <= status < 500:
        capable, reason, detail = _classify_4xx(status, payload, raw)
    else:  # 5xx and anything else → inconclusive
        capable, reason, detail = (
            False,
            REASON_PROVIDER_ERROR,
            f'HTTP {status} — provider error (probe inconclusive)',
        )

    return _result(
        agentic_capable=capable,
        reason=reason,
        detail=detail,
        probe_latency_ms=latency,
        context_window=context_window,
    )


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's canonical ``user_id`` from the JWT ``sub`` ONLY.

    Mirrors ``routes/oracle.py`` / ``routes/ralph.py``: the per-request
    :class:`UserAuth`'s ``get_user_id()`` is the ONLY thing that selects which
    per-user profile store is read; an unauthenticated caller is rejected 401.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status_code=401, detail='Missing user identity')
    return user_id


class CapabilityProbeResponse(BaseModel):
    """The §3.3 response shape. NOTE: there is no ``api_key`` field — the key is
    never returned (PRD §3.2 / GATE 1)."""

    profile_name: str
    model: str
    agentic_capable: bool
    reason: str
    detail: str
    probe_latency_ms: int
    context_window: Optional[int] = None


@llm_capability_router.post('/{profile_name}/capability-probe')
async def capability_probe(profile_name: str, request: Request) -> dict:
    """Probe a saved profile's tool-calling capability (PRD §3.2 / GATE 1).

    Resolves the caller's profile from their JWT-isolated settings, runs ONE
    ``/chat/completions`` probe, and returns the §3.3 result. The response NEVER
    contains the API key. A missing profile → 404; an unauthenticated caller →
    401; a malformed identity → 400.
    """
    user_id = await _require_user_id(request)

    try:
        profile = _resolve_profile(user_id, profile_name)
    except rrp.InvalidUserId as exc:
        raise HTTPException(status_code=400, detail=f'invalid user identity: {exc}')

    if profile is None:
        raise HTTPException(
            status_code=404, detail=f'no LLM profile named {profile_name!r}'
        )

    model = _str_field(profile, 'model') or ''
    base_url = _str_field(profile, 'base_url')
    api_key = _str_field(profile, 'api_key')

    result = await probe_model(model, base_url, api_key)

    # Compose the key-safe response: profile_name + model + the result block.
    # ``result`` is constructed by :func:`_result` and provably has no api_key.
    return {'profile_name': profile_name, 'model': model, **result}
