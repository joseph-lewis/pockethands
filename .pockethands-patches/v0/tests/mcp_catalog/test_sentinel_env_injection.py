"""P2.1 — per-user Sentinel env injection at container/sandbox start (PRD §6.2).

Acceptance I3 / AC6 (verbatim intent from the tracker line):
    the per-user env builder includes a fresh SENTINEL_JWT + SENTINEL_BASE_URL
    when SENTINEL_BASE_URL is configured, and the JWT decodes with the user
    identity baked in; it excludes them gracefully when unset (the legacy
    SENTINEL_API_TOKEN fallback path).

The as-built "per-user sandbox env builder" is the category-C reconciler's
container-create path (confirmed PF4 / iter-004): ``build_sentinel_user_env``
is the per-user contributor wired onto the Sentinel config via the new
``CategoryCMcpConfig.per_user_env`` seam, and the minted JWT lands on the
user's ``docker run`` as ``-e SENTINEL_JWT=...``. ``env_passthrough`` cannot
satisfy AC6 because it copies ONE global host value to every user — the JWT
must be minted PER USER so ``sub`` names that user. These tests exercise both
the builder in isolation AND end-to-end through ``apply_category_c_actions``.

Needs PyJWT + cryptography (RS256 mint + decode) and pydantic (the reconciler's
import chain); on a bare host without them this module SKIPS at collection.

    python3 -m pytest tests/mcp_catalog/test_sentinel_env_injection.py
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

jwt = pytest.importorskip('jwt')          # PyJWT
pytest.importorskip('cryptography')        # RS256 backend + keypair generation
pytest.importorskip('pydantic')            # the reconciler module's import chain

from cryptography.hazmat.primitives import serialization  # noqa: E402
from cryptography.hazmat.primitives.asymmetric import rsa  # noqa: E402

from openhands.server.mcp_catalog.per_user_category_c_actions import (  # noqa: E402
    SENTINEL_BASE_URL_ENV,
    SENTINEL_JWT_ENV,
    CategoryCExistingState,
    CategoryCRuntime,
    apply_category_c_actions,
    build_sentinel_user_env,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.per_user_desired_state import (  # noqa: E402
    PerUserContainerEntry,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun  # noqa: E402
from openhands.server.sentinel_sync.jwt import (  # noqa: E402
    PRIVATE_KEY_ENV,
    SENTINEL_AUDIENCE,
)

pytestmark = pytest.mark.integration

_BASE_URL = 'https://sentinel.example.com'


# ─── Fakes / helpers ─────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """A recording docker shim; every shell-out succeeds (rc=0)."""

    calls: list[list[str]] = field(default_factory=list)

    def __call__(
        self, argv: list[str], *, cwd: Path | None = None, timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']


def _argv_value(argv: list[str], flag: str) -> str | None:
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


def _env_value(argv: list[str], name: str) -> str | None:
    """Return the value of the `-e NAME=VALUE` payload for `name`, or None."""
    prefix = f'{name}='
    for i, tok in enumerate(argv):
        if tok == '-e' and i + 1 < len(argv) and argv[i + 1].startswith(prefix):
            return argv[i + 1][len(prefix):]
    return None


@pytest.fixture
def rsa_keypair() -> tuple[str, str]:
    """A fresh RS256 keypair as (private_pem, public_pem) strings."""
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    private_pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()
    public_pem = key.public_key().public_bytes(
        serialization.Encoding.PEM,
        serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode()
    return private_pem, public_pem


def _sentinel_runtime(tmp_path: Path, docker: FakeDocker) -> CategoryCRuntime:
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
    )


def _decode(token: str, public_pem: str) -> dict:
    return jwt.decode(
        token, public_pem, algorithms=['RS256'], audience=SENTINEL_AUDIENCE,
    )


# ─── Unit: build_sentinel_user_env ───────────────────────────────────────────


def test_builder_injects_base_url_and_per_user_jwt_when_configured(
    rsa_keypair: tuple[str, str], monkeypatch: pytest.MonkeyPatch,
) -> None:
    """AC6: both keys present + the JWT carries the user identity (sub/login)."""
    private_pem, public_pem = rsa_keypair
    monkeypatch.setenv(SENTINEL_BASE_URL_ENV, _BASE_URL)
    monkeypatch.setenv(PRIVATE_KEY_ENV, private_pem)

    env = build_sentinel_user_env('joseph-lewis')

    assert env[SENTINEL_BASE_URL_ENV] == _BASE_URL
    decoded = _decode(env[SENTINEL_JWT_ENV], public_pem)
    assert decoded['sub'] == 'joseph-lewis'
    assert decoded['login'] == 'joseph-lewis'
    assert decoded['aud'] == 'sentinel'
    assert decoded['token_use'] == 'sentinel_mcp'


def test_builder_mints_distinct_jwts_per_user(
    rsa_keypair: tuple[str, str], monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Per-user identity: two users get two DIFFERENT tokens, each its own sub."""
    private_pem, public_pem = rsa_keypair
    monkeypatch.setenv(SENTINEL_BASE_URL_ENV, _BASE_URL)
    monkeypatch.setenv(PRIVATE_KEY_ENV, private_pem)

    a = build_sentinel_user_env('alice')[SENTINEL_JWT_ENV]
    b = build_sentinel_user_env('bob')[SENTINEL_JWT_ENV]

    assert a != b
    assert _decode(a, public_pem)['sub'] == 'alice'
    assert _decode(b, public_pem)['sub'] == 'bob'


def test_builder_noop_when_base_url_unset(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """AC6 fallback: gracefully empty when SENTINEL_BASE_URL is unset."""
    monkeypatch.delenv(SENTINEL_BASE_URL_ENV, raising=False)
    monkeypatch.delenv(PRIVATE_KEY_ENV, raising=False)
    assert build_sentinel_user_env('joseph-lewis') == {}


def test_builder_noop_and_no_raise_when_signing_key_unavailable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Base URL set but no resolvable RS256 key → no-raise, returns {} so the
    container still launches on the legacy bearer (reconciler no-raise contract).
    """
    monkeypatch.setenv(SENTINEL_BASE_URL_ENV, _BASE_URL)
    monkeypatch.delenv(PRIVATE_KEY_ENV, raising=False)
    # openhands.core.config is absent on the test host → mint_sentinel_jwt
    # raises SentinelJwtKeyUnavailable, which the builder swallows.
    assert build_sentinel_user_env('joseph-lewis') == {}


# ─── End-to-end through the reconciler create path (I3) ───────────────────────


def test_sentinel_container_gets_per_user_jwt_and_base_url_on_docker_run(
    rsa_keypair: tuple[str, str], tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """I3: two opted-in users each get their OWN SENTINEL_JWT + the shared
    SENTINEL_BASE_URL on their `docker run`, alongside the legacy bearer."""
    private_pem, public_pem = rsa_keypair
    monkeypatch.setenv(SENTINEL_BASE_URL_ENV, _BASE_URL)
    monkeypatch.setenv(PRIVATE_KEY_ENV, private_pem)
    monkeypatch.setenv('SENTINEL_API_TOKEN', 'legacy-bearer')

    docker = FakeDocker()
    runtime = _sentinel_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [
            PerUserContainerEntry('sentinel', 'joseph-lewis', 'container_per_user'),
            PerUserContainerEntry('sentinel', 'brother', 'container_per_user'),
        ],
        state, runtime,
    )
    assert all(a.success for a in actions), [a for a in actions if not a.success]

    runs = {_argv_value(r, '--name'): r for r in docker.runs()}
    tokens: dict[str, str] = {}
    for user in ('joseph-lewis', 'brother'):
        argv = runs[f'oh-mcp-sentinel-{user}']
        assert _env_value(argv, SENTINEL_BASE_URL_ENV) == _BASE_URL
        token = _env_value(argv, SENTINEL_JWT_ENV)
        assert token is not None
        assert _decode(token, public_pem)['sub'] == user
        # The legacy global bearer is still threaded for the fallback path.
        assert _env_value(argv, 'SENTINEL_API_TOKEN') == 'legacy-bearer'
        tokens[user] = token

    # Per-user isolation: the two containers carry DIFFERENT tokens.
    assert tokens['joseph-lewis'] != tokens['brother']


def test_sentinel_container_legacy_only_when_base_url_unset(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """AC6 fallback e2e: with SENTINEL_BASE_URL unset, no JWT/base-url is
    injected — only the legacy SENTINEL_API_TOKEN bearer is threaded."""
    monkeypatch.delenv(SENTINEL_BASE_URL_ENV, raising=False)
    monkeypatch.delenv(PRIVATE_KEY_ENV, raising=False)
    monkeypatch.setenv('SENTINEL_API_TOKEN', 'legacy-bearer')

    docker = FakeDocker()
    runtime = _sentinel_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('sentinel', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success
    argv = docker.runs()[0]
    assert _env_value(argv, 'SENTINEL_API_TOKEN') == 'legacy-bearer'
    assert _env_value(argv, SENTINEL_JWT_ENV) is None
    assert _env_value(argv, SENTINEL_BASE_URL_ENV) is None


def test_sentinel_container_still_launches_when_jwt_mint_fails(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """No-raise contract: base URL set but no signing key → the JWT is skipped
    but the container is STILL created (success), on the legacy bearer."""
    monkeypatch.setenv(SENTINEL_BASE_URL_ENV, _BASE_URL)
    monkeypatch.delenv(PRIVATE_KEY_ENV, raising=False)
    monkeypatch.setenv('SENTINEL_API_TOKEN', 'legacy-bearer')

    docker = FakeDocker()
    runtime = _sentinel_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('sentinel', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success     # no-raise: still created
    argv = docker.runs()[0]
    assert _env_value(argv, SENTINEL_JWT_ENV) is None
    assert _env_value(argv, SENTINEL_BASE_URL_ENV) is None
    assert _env_value(argv, 'SENTINEL_API_TOKEN') == 'legacy-bearer'
