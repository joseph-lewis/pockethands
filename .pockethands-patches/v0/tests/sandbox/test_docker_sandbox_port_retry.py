"""Regression test for the WinNAT/Hyper-V port-bind retry in DockerSandboxService.

Background (PocketHands FOLLOW-UP, surfaced 2026-06-01 iter-005): on the Windows
host, ~1 in 4 new-chat sandbox starts failed at container-bind time with

    500 ... ports are not available to the host machine ... bind: An attempt was
    made to access a socket in a way forbidden by its access permissions

a WinNAT / Hyper-V excluded-port-range collision. `_find_unused_port` had
reported the port free, but the Docker daemon still rejected it; a freshly drawn
port retries clean.

These tests pin `DockerSandboxService.start_sandbox` so that a port-bind
`APIError` is retried with freshly-drawn host ports (up to
`_PORT_BIND_RETRY_ATTEMPTS`) before surfacing `SandboxError`, while a
NON-port-bind `APIError` still fails fast on the first attempt.

The suite avoids pytest-asyncio (matching the repo convention) by driving the
async `start_sandbox` through `asyncio.run`. openhands is not importable on the
Mac, so this runs inside the agent image:

    pytest tests/sandbox/test_docker_sandbox_port_retry.py -q
"""

import asyncio

import pytest

# Per the docstring above: the docker SDK + openhands' app_server sandbox
# stack are not importable on the Mac — skip cleanly during a local
# full-suite run instead of erroring collection; inside the agent image both
# imports succeed and the suite runs in full.
pytest.importorskip(
    "docker",
    reason="docker SDK absent; this suite runs inside the agent image",
)
pytest.importorskip(
    "openhands.app_server.errors",
    reason="upstream-only deps; this suite runs inside the agent image",
)

from docker.errors import APIError, NotFound  # noqa: E402

from openhands.app_server.errors import SandboxError  # noqa: E402
from openhands.app_server.sandbox.docker_sandbox_service import (  # noqa: E402
    _PORT_BIND_RETRY_ATTEMPTS,
    DockerSandboxService,
    ExposedPort,
    _is_port_bind_error,
)
from openhands.app_server.sandbox.sandbox_models import (  # noqa: E402
    AGENT_SERVER,
    SandboxStatus,
)

# The exact daemon message observed live on the Windows host.
_WINNAT_MESSAGE = (
    '500 Server Error: Failed to start container: ports are not available to '
    'the host machine: exposing port TCP 0.0.0.0:54231 -> 127.0.0.1:0: '
    'listen tcp 0.0.0.0:54231: bind: An attempt was made to access a socket '
    'in a way forbidden by its access permissions.'
)


class _FakeImage:
    tags = ['oh-agent-server:test']


class _FakeContainer:
    def __init__(self, name: str) -> None:
        self.name = name
        # 'created' maps to SandboxStatus.STARTING, so _container_to_sandbox_info
        # skips the RUNNING-only exposed-url plumbing (no real ports to read).
        self.status = 'created'
        self.image = _FakeImage()
        self.attrs = {'Created': '', 'Config': {'Env': []}}

    def remove(self, force: bool = False) -> None:  # pragma: no cover - trivial
        pass


class _FakeContainers:
    """Stand-in for docker_client.containers.

    `run` raises `error` for the first `fail_times` calls, then returns a fake
    container. Records the `ports` mapping passed on every call so the test can
    assert fresh host ports were drawn per attempt.
    """

    def __init__(self, fail_times: int, error: Exception) -> None:
        self._fail_times = fail_times
        self._error = error
        self.run_ports: list[dict | None] = []
        self.get_calls: list[str] = []

    def run(self, *args, **kwargs):
        self.run_ports.append(kwargs.get('ports'))
        if len(self.run_ports) <= self._fail_times:
            raise self._error
        return _FakeContainer(kwargs.get('name'))

    def get(self, name: str):
        # _remove_container_if_exists looks up the leftover; report none so it
        # is a clean no-op between retries.
        self.get_calls.append(name)
        raise NotFound('no such container')


class _FakeDockerClient:
    def __init__(self, containers: _FakeContainers) -> None:
        self.containers = containers


class _FakeSpec:
    id = 'oh-agent-server:test'
    command = None
    working_dir = '/workspace'
    initial_env: dict = {}


class _FakeSpecService:
    async def get_default_sandbox_spec(self):
        return _FakeSpec()

    async def get_sandbox_spec(self, sandbox_spec_id):
        return _FakeSpec()


def _make_service(fake_containers: _FakeContainers) -> DockerSandboxService:
    svc = DockerSandboxService(
        sandbox_spec_service=_FakeSpecService(),
        container_name_prefix='oh-agent-server-',
        host_port=3000,
        container_url_pattern='http://localhost:{port}',
        mounts=[],
        exposed_ports=[
            ExposedPort(name=AGENT_SERVER, description='', container_port=8000),
        ],
        health_check_path=None,
        httpx_client=None,  # unused: health_check_path is None
        max_num_sandboxes=5,
        docker_client=_FakeDockerClient(fake_containers),
    )

    # pause_old_sandboxes hits the docker API (containers.list); stub it out.
    async def _noop(*args, **kwargs):
        return None

    svc.pause_old_sandboxes = _noop  # type: ignore[method-assign]

    # Deterministic, ever-incrementing host ports so each attempt is distinct.
    counter = {'n': 20000}

    def _fake_port() -> int:
        counter['n'] += 1
        return counter['n']

    svc._find_unused_port = _fake_port  # type: ignore[method-assign]
    return svc


def test_is_port_bind_error_matches_winnat_and_skips_unrelated():
    assert _is_port_bind_error(APIError(_WINNAT_MESSAGE)) is True
    assert _is_port_bind_error(APIError('Bind for 0.0.0.0:8000 failed: port is already allocated')) is True
    assert _is_port_bind_error(APIError('No such image: oh-agent-server:test')) is False


def test_port_bind_error_is_retried_with_fresh_ports():
    fake = _FakeContainers(fail_times=2, error=APIError(_WINNAT_MESSAGE))
    svc = _make_service(fake)

    info = asyncio.run(svc.start_sandbox())

    # Succeeded after the two failing attempts (third call returns a container).
    assert info is not None
    assert info.status == SandboxStatus.STARTING
    assert len(fake.run_ports) == 3
    # A leftover container was reaped before each of the two retries.
    assert len(fake.get_calls) == 2
    # Each attempt drew a *distinct* host port (the whole point of the retry).
    drawn = [tuple(sorted((p or {}).values())) for p in fake.run_ports]
    assert len(set(drawn)) == 3


def test_exhausting_retries_raises_sandbox_error():
    fake = _FakeContainers(
        fail_times=_PORT_BIND_RETRY_ATTEMPTS + 1, error=APIError(_WINNAT_MESSAGE)
    )
    svc = _make_service(fake)

    raised = False
    try:
        asyncio.run(svc.start_sandbox())
    except SandboxError:
        raised = True
    assert raised, 'expected SandboxError after exhausting port-bind retries'
    # Exactly the bounded number of attempts were made — no infinite retry.
    assert len(fake.run_ports) == _PORT_BIND_RETRY_ATTEMPTS


def test_non_port_bind_error_fails_fast_without_retry():
    fake = _FakeContainers(fail_times=99, error=APIError('No such image: x'))
    svc = _make_service(fake)

    raised = False
    try:
        asyncio.run(svc.start_sandbox())
    except SandboxError:
        raised = True
    assert raised, 'expected SandboxError for a non-port-bind failure'
    # Failed fast: a single attempt, no retry, no container cleanup.
    assert len(fake.run_ports) == 1
    assert fake.get_calls == []
