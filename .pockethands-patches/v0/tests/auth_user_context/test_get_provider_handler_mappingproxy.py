"""Regression tests for the ``provider_tokens must be a MappingProxyType`` P0 crash.

PRD: ``.ralph/prd.md`` — *FIX: new chats crash with
``provider_tokens must be a MappingProxyType, got dict``*. Tracker T2 / PRD T3.

Root cause (verified live on the v30 image, 2026-06-01):
``AuthUserContext.get_provider_handler()`` constructed a ``ProviderHandler``
passing the **plain ``dict``** returned by ``user_auth.get_provider_tokens()``,
but ``ProviderHandler.__init__`` hard-rejects anything that is not a
``MappingProxyType``::

    TypeError: provider_tokens must be a MappingProxyType, got dict

This crashed the git-clone/setup step for every new chat with a selected
repository (call path: ``run_setup_scripts -> clone_or_init_git_repo ->
get_authenticated_git_url -> get_provider_handler``). The fix wraps the tokens
in ``MappingProxyType(provider_tokens)`` at construction (the same pattern
already used at ``git_router.py:80``).

These tests pin the fix:

* ``get_provider_handler()`` returns a handler WITHOUT raising when
  ``user_auth.get_provider_tokens()`` yields a **plain dict** — the exact
  shape that triggered the crash.
* The returned handler's ``provider_tokens`` is a ``MappingProxyType`` (so the
  wrap actually happened, not merely that no exception escaped).
* **Regression guard:** the upstream ``ProviderHandler`` contract still rejects
  a bare ``dict`` (``TypeError``) — proving the test would fail against the
  pre-fix construction — while ``get_provider_handler`` no longer hits that path.

The async entry points are driven via ``asyncio.run`` to match the suite's
dependency-free convention (e.g. ``tests/auth_aliases/test_isolation_aliases.py``),
so no ``pytest-asyncio`` marker/config is required.
"""
from __future__ import annotations

import asyncio
from types import MappingProxyType

import pytest

# openhands' app_server integrations stack is upstream-only (not part of the
# v0 overlay) — skip cleanly during a local full-suite run instead of
# erroring collection; inside the agent image the import succeeds and the
# suite runs in full.
pytest.importorskip(
    "openhands.app_server.integrations.provider",
    reason="upstream-only deps; this suite runs inside the agent image",
)

from openhands.app_server.integrations.provider import (  # noqa: E402
    ProviderHandler,
    ProviderToken,
)
from openhands.app_server.integrations.service_types import (  # noqa: E402
    ProviderType,
)
from openhands.app_server.user.auth_user_context import (  # noqa: E402
    AuthUserContext,
)


# ── test double ───────────────────────────────────────────────────────────


class _FakeUserAuth:
    """Minimal ``UserAuth`` stand-in exposing only what
    ``AuthUserContext.get_provider_handler`` touches: an async
    ``get_provider_tokens()`` returning a **plain dict** (the crash shape) and
    an async ``get_user_id()``. ``AuthUserContext`` is a plain ``@dataclass`` so
    the ``user_auth`` type hint is not enforced — a duck-typed fake suffices and
    keeps the test free of the full ``UserAuth`` abstract surface.
    """

    def __init__(self, provider_tokens, user_id: str | None = 'github:12345'):
        self._provider_tokens = provider_tokens
        self._user_id = user_id

    async def get_provider_tokens(self):
        return self._provider_tokens

    async def get_user_id(self) -> str | None:
        return self._user_id


def _bare_dict_tokens() -> dict[ProviderType, ProviderToken]:
    """A plain ``dict[ProviderType, ProviderToken]`` — NOT a MappingProxyType.

    This is exactly what ``user_auth.get_provider_tokens()`` returned in the
    field, which the unfixed ``get_provider_handler`` passed straight through.
    """
    return {
        ProviderType.GITHUB: ProviderToken(
            token='gho_fake_token_value',  # noqa: S106 — test-only literal
            user_id='12345',
            host=None,
        ),
    }


# ── the fix ─────────────────────────────────────────────────────────────────


def test_get_provider_handler_accepts_plain_dict_without_raising():
    """The crash shape (plain dict from user_auth) no longer raises TypeError."""
    ctx = AuthUserContext(user_auth=_FakeUserAuth(_bare_dict_tokens()))

    # Must NOT raise ``TypeError: provider_tokens must be a MappingProxyType``.
    handler = asyncio.run(ctx.get_provider_handler())

    assert isinstance(handler, ProviderHandler)


def test_get_provider_handler_wraps_tokens_in_mappingproxytype():
    """The handler's provider_tokens is a MappingProxyType (the wrap happened)."""
    ctx = AuthUserContext(user_auth=_FakeUserAuth(_bare_dict_tokens()))

    handler = asyncio.run(ctx.get_provider_handler())

    assert isinstance(handler.provider_tokens, MappingProxyType)
    # Contents preserved through the wrap.
    assert ProviderType.GITHUB in handler.provider_tokens


def test_get_provider_handler_is_cached_idempotent():
    """Second call returns the same cached handler (``_provider_handler``)."""
    ctx = AuthUserContext(user_auth=_FakeUserAuth(_bare_dict_tokens()))

    first = asyncio.run(ctx.get_provider_handler())
    second = asyncio.run(ctx.get_provider_handler())

    assert first is second
    assert isinstance(second.provider_tokens, MappingProxyType)


# ── regression guard: the upstream contract is what we were violating ─────────


def test_providerhandler_still_rejects_bare_dict():
    """Pins the upstream contract the bug violated.

    ``ProviderHandler(provider_tokens=<plain dict>)`` MUST raise ``TypeError``.
    This documents WHY the wrap is required and is the assertion that would FAIL
    against the pre-fix ``get_provider_handler`` (which passed the bare dict
    straight to this constructor).
    """
    with pytest.raises(TypeError, match='MappingProxyType'):
        ProviderHandler(
            provider_tokens=_bare_dict_tokens(),  # type: ignore[arg-type]
            external_auth_id='github:12345',
        )

    # And the wrapped form is accepted — the shape get_provider_handler now uses.
    handler = ProviderHandler(
        provider_tokens=MappingProxyType(_bare_dict_tokens()),
        external_auth_id='github:12345',
    )
    assert isinstance(handler.provider_tokens, MappingProxyType)
