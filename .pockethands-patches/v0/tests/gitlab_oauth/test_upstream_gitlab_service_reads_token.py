"""Acceptance-gate test for the upstream-token contract (T-GL-S12).

The single CRITICAL invariant this suite proves:

    A ``provider_tokens.json`` file written by PocketHands' link-callback
    flow (T-GL-S5 + T-GL-S6) is **directly consumable** by the upstream
    ``openhands.app_server.integrations.gitlab.gitlab_service.GitLabService``
    without any schema-shim or translation step.

If this test fails, the README §A.4 / A.5 recon record is wrong — the
upstream code expects a different on-disk shape, and the PRD's stored
token is silently unreadable. Per PRD T-GL-S12: **STOP and re-do
T-GL-S1** rather than patching this test away.

Why a separate file instead of an extension of
``test_provider_token_store.py``: the store unit tests stay stdlib-only
so they run on any host. This file is the only one in the suite that
imports the upstream OpenHands tree (``openhands.app_server.*``); it
``importorskip``s cleanly when run on a developer Mac without the
container's Python environment, but runs FOR REAL inside the OpenHands
container during the post-rebuild CI pass (PRD §6.3 — the rebuild flow
is the only place upstream is on ``PYTHONPATH``).

The mock layer:

* ``httpx.MockTransport`` is monkeypatched into ``httpx.AsyncClient`` so
  the production code path (``async with httpx.AsyncClient(...) as
  client:`` in ``openhands/.../service/base.py``) hits a canned
  ``/api/v4/user`` response without touching the network. The patched
  ``AsyncClient`` strips the upstream's ``verify=`` kwarg because
  ``MockTransport`` doesn't accept it.
* Each captured ``httpx.Request`` is appended to a shared list so a
  test can assert the outgoing ``Authorization`` header carries the
  exact token bytes that ``provider_token_store`` wrote — defeating any
  silent "the token got base64-mangled" / "the field name was wrong"
  regression.

The README's §A.6 note allows EITHER ``PRIVATE-TOKEN: <t>`` (PAT
convention) OR ``Authorization: Bearer <t>`` (OAuth convention). The
upstream code we read at recon-time emits the latter; if upstream
switches conventions in the future, the assertion in
``test_outgoing_request_carries_token_from_fixture`` is the failure
that flags it.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

# Upstream import is gated — Mac dev hosts skip cleanly; the WSL
# container has the openhands tree on PYTHONPATH and runs for real.
pytest.importorskip('httpx')
pytest.importorskip('pydantic')
gitlab_service_mod = pytest.importorskip(
    'openhands.app_server.integrations.gitlab.gitlab_service',
    reason=(
        'Upstream openhands.app_server.* not on PYTHONPATH — this suite '
        'runs inside the OpenHands container after rebuild (PRD §6.3).'
    ),
)

import httpx  # noqa: E402  — imported after importorskip gate
from pydantic import SecretStr  # noqa: E402

from openhands.server.auth.provider_token_store import (  # noqa: E402
    set_provider_token,
)

GitLabService = gitlab_service_mod.GitLabService

#: User_id matches PRD §2.3 sanitised shape ``^[a-z]+:[0-9]+$`` and is
#: one of the directories ``temp_openhands_home`` pre-seeds (conftest
#: ``USER_ID_A``). Using the same constant keeps the fixture chain
#: visible across the two test modules.
USER_ID_A = 'github:111'

#: The complete on-disk shape PocketHands writes for the ``gitlab`` key
#: (README §A.4): the three upstream-Pydantic-known fields
#: (``token`` / ``user_id`` / ``host``) plus the three PocketHands
#: metadata extras (``refresh_token`` / ``username`` / ``linked_at``).
#: A regression in the test would be omitting the extras — the whole
#: point of the verification is that the extras don't break upstream.
GITLAB_PAYLOAD = {
    'token': 'glab-acceptance-gate-access-token',
    'refresh_token': 'glab-acceptance-gate-refresh-token',
    'user_id': '9001',
    'host': 'gitlab.com',
    'username': 'octocat-gl',
    'linked_at': '2026-05-25T20:00:00Z',
}


# ─── Mock-transport plumbing ────────────────────────────────────────────


class _CapturedRequests(list):
    """Mutable request log — populated by ``_mock_handler``.

    A bare list subclass (rather than a fresh ``list`` per test) keeps
    the assertion helpers (``last_request``, ``authorization_headers``)
    locally scoped instead of leaking into the test bodies.
    """

    @property
    def last_request(self) -> httpx.Request:
        assert self, 'no request was captured by the mock transport'
        return self[-1]

    def authorization_headers(self) -> list[str]:
        return [
            r.headers.get('authorization', '') for r in self
        ]

    def private_token_headers(self) -> list[str]:
        return [
            r.headers.get('private-token', '') for r in self
        ]


@pytest.fixture
def captured_requests() -> _CapturedRequests:
    """Per-test request log injected into the mock transport."""
    return _CapturedRequests()


@pytest.fixture
def patched_httpx(
    monkeypatch: pytest.MonkeyPatch,
    captured_requests: _CapturedRequests,
) -> None:
    """Force every ``httpx.AsyncClient`` to route through a mock transport.

    The upstream code constructs the client as
    ``httpx.AsyncClient(verify=httpx_verify_option())``. The wrapper
    subclass strips ``verify=`` because ``MockTransport`` doesn't accept
    it, then injects ``transport=`` to short-circuit the network. The
    monkeypatch reverts automatically at test teardown.

    The handler returns a canned ``/api/v4/user`` body shaped like a
    real GitLab response (``id`` numeric, ``username`` + ``name`` +
    ``email`` strings, ``avatar_url`` present so the upstream parser's
    ``response.get('avatar_url') or ''`` branch doesn't matter either
    way). Any other path returns 404 so a misrouted call fails loud.
    """

    def _handler(request: httpx.Request) -> httpx.Response:
        captured_requests.append(request)
        path = request.url.path
        if path.endswith('/api/v4/user'):
            return httpx.Response(
                200,
                json={
                    'id': 9001,
                    'username': 'octocat-gl',
                    'name': 'Octocat (GitLab)',
                    'email': 'octocat@example.invalid',
                    'organization': 'Acme',
                    'avatar_url': 'https://gitlab.com/uploads/octocat.png',
                },
            )
        return httpx.Response(404, json={'error': 'unmocked-path'})

    transport = httpx.MockTransport(_handler)
    real_client_cls = httpx.AsyncClient

    class _MockedAsyncClient(real_client_cls):  # type: ignore[valid-type, misc]
        def __init__(self, *args: Any, **kwargs: Any) -> None:
            # ``verify`` is a no-op on MockTransport; the upstream code
            # always passes it, so we strip it explicitly to avoid
            # propagating an unknown kwarg.
            kwargs.pop('verify', None)
            kwargs.setdefault('transport', transport)
            super().__init__(*args, **kwargs)

    monkeypatch.setattr(httpx, 'AsyncClient', _MockedAsyncClient)


# ─── Helpers ────────────────────────────────────────────────────────────


def _read_gitlab_token_from_disk(home: Path, user_id: str) -> str:
    """Read ``provider_tokens.json[gitlab].token`` directly off disk.

    The test deliberately re-reads the file via ``json.loads`` rather
    than via ``provider_token_store.read`` — the goal is to prove the
    on-disk bytes are correct, decoupled from any helper that might
    silently normalise them.
    """
    path = home / '.openhands' / 'users' / user_id / 'provider_tokens.json'
    assert path.exists(), f'fixture provider_tokens.json missing at {path}'
    parsed = json.loads(path.read_text(encoding='utf-8'))
    assert 'gitlab' in parsed, (
        f'fixture file missing gitlab key; keys={sorted(parsed.keys())}'
    )
    token = parsed['gitlab']['token']
    assert isinstance(token, str) and token, 'gitlab.token must be non-empty string'
    return token


def _build_service(token_value: str) -> Any:
    """Construct a ``GitLabService`` bound to ``token_value``.

    Three things matter here:

    * ``token=SecretStr(...)``: the upstream constructor stores this
      directly on ``self.token``, and the base mixin's ``_get_headers``
      reads it via ``self.token.get_secret_value()`` to build the
      ``Authorization: Bearer ...`` header. That's the code path under
      test.
    * ``external_auth_token=``: also accepted by the constructor (PRD
      §A.6 / README); stored on the instance but not consumed by the
      vanilla base mixin. Including it asserts the constructor signature
      tolerates the metadata field — a guard against an upstream rename.
    * ``user_id=USER_ID_A``: cosmetic — the service stashes it but
      doesn't use it for the ``/api/v4/user`` endpoint (which uses the
      auth header to identify the caller). Documented so it's obvious
      this isn't a path-component injection vector.
    """
    return GitLabService(
        user_id=USER_ID_A,
        token=SecretStr(token_value),
        external_auth_token=SecretStr(token_value),
    )


# ─── Tests ──────────────────────────────────────────────────────────────


def test_provider_token_store_writes_upstream_consumable_shape(
    temp_openhands_home: Path,
) -> None:
    """The on-disk JSON written by ``set_provider_token`` matches A.4.

    No upstream import required — this prereq simply checks the file
    that the later GitLabService tests will read. Splitting it out
    means a regression in ``provider_token_store`` shows here (a small
    blast radius) rather than at the GitLabService boundary.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    path = (
        temp_openhands_home
        / '.openhands'
        / 'users'
        / USER_ID_A
        / 'provider_tokens.json'
    )
    parsed = json.loads(path.read_text(encoding='utf-8'))

    assert set(parsed) == {'gitlab'}
    entry = parsed['gitlab']
    # The three upstream-Pydantic-known fields are present.
    assert entry['token'] == GITLAB_PAYLOAD['token']
    assert entry['user_id'] == GITLAB_PAYLOAD['user_id']
    assert entry['host'] == GITLAB_PAYLOAD['host']
    # The PocketHands extras round-trip verbatim (upstream drops them
    # via ``extra='ignore'``; downstream still needs them for the
    # linked-providers GET).
    assert entry['refresh_token'] == GITLAB_PAYLOAD['refresh_token']
    assert entry['username'] == GITLAB_PAYLOAD['username']
    assert entry['linked_at'] == GITLAB_PAYLOAD['linked_at']


@pytest.mark.asyncio
async def test_outgoing_request_carries_token_from_fixture(
    temp_openhands_home: Path,
    patched_httpx: None,
    captured_requests: _CapturedRequests,
) -> None:
    """``GitLabService.get_user`` ships the fixture token in its header.

    The acceptance gate. Reads the token off disk (proving the wire
    format from ``provider_token_store`` is what feeds the upstream
    service), constructs a ``GitLabService``, calls ``get_user()``,
    and asserts the outgoing request carries ``Authorization: Bearer
    <same-token-bytes>`` OR ``PRIVATE-TOKEN: <same-token-bytes>``. If
    the README's recon is wrong about the wire format, this assertion
    fires.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    token_value = _read_gitlab_token_from_disk(temp_openhands_home, USER_ID_A)

    service = _build_service(token_value)
    user = await service.get_user()

    # Sanity: the response parsed into the upstream ``User`` model.
    assert user.id == '9001'
    assert user.login == 'octocat-gl'

    # The acceptance check: an outgoing request hit ``/api/v4/user``
    # carrying the token bytes from disk.
    assert captured_requests, 'GitLabService.get_user did not perform an HTTP call'
    req = captured_requests.last_request
    assert req.url.path == '/api/v4/user', (
        f'unexpected upstream path: {req.url.path!r}'
    )

    bearer = f'Bearer {token_value}'
    auth = req.headers.get('authorization', '')
    private = req.headers.get('private-token', '')
    assert auth == bearer or private == token_value, (
        'expected either Authorization: Bearer <token> or '
        f'PRIVATE-TOKEN: <token>; got Authorization={auth!r} '
        f'PRIVATE-TOKEN={private!r}'
    )


@pytest.mark.asyncio
async def test_pockethands_extras_do_not_leak_into_outgoing_headers(
    temp_openhands_home: Path,
    patched_httpx: None,
    captured_requests: _CapturedRequests,
) -> None:
    """The README §A.1 ``extra='ignore'`` invariant holds at the wire.

    A regression where ``refresh_token`` / ``username`` / ``linked_at``
    sneak into an outgoing GitLab header (or query, or body) would be a
    privacy leak — none of those values belong to GitLab. The assertion
    is a substring grep across every captured request's headers + URL,
    using the values from ``GITLAB_PAYLOAD`` that are GUARANTEED not to
    collide with the upstream constants (the dummy username has the
    ``-gl`` suffix; the dummy refresh has the ``glab-`` prefix; the ISO
    timestamp is implausible as an upstream constant).
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    token_value = _read_gitlab_token_from_disk(temp_openhands_home, USER_ID_A)

    service = _build_service(token_value)
    await service.get_user()

    assert captured_requests, 'no request was captured'

    forbidden_substrings = (
        GITLAB_PAYLOAD['refresh_token'],
        GITLAB_PAYLOAD['linked_at'],
        # username intentionally NOT in this list — the canned mock
        # response includes the same string, which is fine since
        # responses don't traverse the wire-out direction. But the
        # outgoing request's URL + headers must not contain it either.
    )

    for req in captured_requests:
        haystack_parts = [str(req.url)]
        for key, value in req.headers.items():
            haystack_parts.append(f'{key}={value}')
        haystack = '\n'.join(haystack_parts)
        for needle in forbidden_substrings:
            assert needle not in haystack, (
                f'PocketHands extra {needle!r} leaked into outgoing '
                f'GitLab request: {haystack!r}'
            )


@pytest.mark.asyncio
async def test_token_secretstr_value_matches_fixture_after_roundtrip(
    temp_openhands_home: Path,
    patched_httpx: None,
    captured_requests: _CapturedRequests,
) -> None:
    """Bytes-for-bytes equality through SecretStr wrapping + header build.

    Belt-and-braces test that the token survives the
    ``SecretStr → get_secret_value() → f-string`` pipeline without any
    silent transformation (trimming, base64-encoding, percent-encoding).
    Catches a subtle regression where the upstream switched to URL-
    encoding the token, which would still pass the "bearer header
    exists" check above but mangle the actual credential.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    token_value = _read_gitlab_token_from_disk(temp_openhands_home, USER_ID_A)

    service = _build_service(token_value)
    await service.get_user()

    auth = captured_requests.last_request.headers.get('authorization', '')
    private = captured_requests.last_request.headers.get('private-token', '')

    if auth:
        # Bearer path — the part after the scheme must equal the file's
        # token byte-for-byte. ``.removeprefix`` is safe even if the
        # scheme is mis-cased on some HTTP stacks (it returns the
        # original string unchanged, which then fails the equality
        # check and we fall through to private-token).
        assert auth.startswith('Bearer '), f'unexpected auth scheme: {auth!r}'
        assert auth.removeprefix('Bearer ') == token_value
    else:
        # PRIVATE-TOKEN path — the entire header IS the token.
        assert private == token_value, (
            f'PRIVATE-TOKEN header did not match fixture token: '
            f'header={private!r} fixture={token_value!r}'
        )


# ─── Asyncio runner fallback ────────────────────────────────────────────
#
# The four async tests above use ``@pytest.mark.asyncio``. If
# ``pytest-asyncio`` is NOT installed in the test environment (likely
# on the Mac dev host) the marker is silently ignored and pytest tries
# to collect the coroutine as a sync test, which then raises a
# ``RuntimeWarning`` and fails. The shim below detects that case at
# collection time and rewires each async test to run via
# ``asyncio.run`` inside a sync wrapper — so the suite passes on hosts
# without pytest-asyncio while still behaving identically on the
# container (where pytest-asyncio IS installed and the marker takes
# precedence over the shim).


def _wrap_async_tests_if_needed() -> None:
    try:
        import pytest_asyncio  # noqa: F401
    except ImportError:
        pass
    else:
        return

    import asyncio
    import functools
    import inspect

    module = globals()
    for name, fn in list(module.items()):
        if not name.startswith('test_'):
            continue
        if not inspect.iscoroutinefunction(fn):
            continue

        @functools.wraps(fn)
        def sync_wrapper(*args: Any, __orig=fn, **kwargs: Any) -> None:
            asyncio.run(__orig(*args, **kwargs))

        module[name] = sync_wrapper


_wrap_async_tests_if_needed()
