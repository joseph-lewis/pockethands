import asyncio
import logging
import os
import socket
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import AsyncGenerator

import base62
import docker
import httpx
from docker.errors import APIError, NotFound
from fastapi import Request
from pydantic import BaseModel, ConfigDict, Field

from openhands.agent_server.utils import utc_now
from openhands.app_server.errors import SandboxError
from openhands.app_server.sandbox.docker_sandbox_spec_service import get_docker_client
from openhands.app_server.sandbox.sandbox_models import (
    AGENT_SERVER,
    VSCODE,
    WORKER_1,
    WORKER_2,
    ExposedUrl,
    SandboxInfo,
    SandboxPage,
    SandboxStatus,
)
from openhands.app_server.sandbox.sandbox_service import (
    SESSION_API_KEY_VARIABLE,
    WEBHOOK_CALLBACK_VARIABLE,
    SandboxService,
    SandboxServiceInjector,
)
from openhands.app_server.sandbox.sandbox_spec_service import SandboxSpecService
from openhands.app_server.services.injector import InjectorState
from openhands.app_server.user.specifiy_user_context import USER_CONTEXT_ATTR
from openhands.app_server.user.user_context import UserContext
from openhands.app_server.utils.docker_utils import (
    replace_localhost_hostname_for_docker,
)

_logger = logging.getLogger(__name__)
# PocketHands cold-boot fix (2026-06-17): the agent-server container has to load
# the OpenHands SDK, start tmux, chromium, the VSCode server and the tool-preload
# service before uvicorn binds its port. On a cold boot (cold image-layer cache,
# host under load, first run after a deploy) that routinely takes >15s, so the
# previous 15s grace window let a perfectly-healthy-but-still-booting sandbox get
# marked ERROR -> surfaced to the app as "500: Sandbox entered error state". Bump
# to 90s to comfortably cover a cold boot. Genuinely-dead sandboxes are still
# caught immediately by the container-state check in
# `_container_to_checked_sandbox_info` (a `dead`/`exited` container is ERROR right
# away, no grace), and the idle reaper still cleans up zombies.
STARTUP_GRACE_SECONDS = 90

# PocketHands v5-fix2: env var carrying the sandbox creator's user_id into the
# container so `_container_to_sandbox_info` can populate `created_by_user_id`,
# which `valid_sandbox` then uses to set `request.state.user_context` for
# webhook callbacks. See openhands/server/auth/github_oauth_user_auth.py for
# the bearer-bypass that depends on this being set.
CREATED_BY_USER_ID_VARIABLE = 'OH_CREATED_BY_USER_ID_0'

# PocketHands FOLLOW-UP (2026-06-01): on the Windows host, Docker draws a random
# high host port for each bridge-mode sandbox port. Occasionally that port lands
# in a WinNAT/Hyper-V excluded range and the daemon rejects the bind even though
# `_find_unused_port` reported it free, e.g.
#   "ports are not available to the host machine ... bind: An attempt was made to
#    access a socket in a way forbidden by its access permissions".
# It is intermittent (~1 in 4 starts) and a freshly drawn port retries clean, so
# `start_sandbox` retries the run with new host ports before surfacing the error.
_PORT_BIND_RETRY_ATTEMPTS = 5

_PORT_BIND_ERROR_MARKERS = (
    'ports are not available',
    'port is already allocated',
    'forbidden by its access permissions',
    'address already in use',
    'bind for',
)


def _is_port_bind_error(exc: Exception) -> bool:
    """True if a Docker APIError looks like a host port-bind/allocation failure."""
    message = str(exc).lower()
    return any(marker in message for marker in _PORT_BIND_ERROR_MARKERS)


def _get_use_host_network_default() -> bool:
    """Get the default value for use_host_network from environment variables.

    This function is called at runtime (not at class definition time) to ensure
    that environment variable changes are picked up correctly.
    """
    value = os.getenv('AGENT_SERVER_USE_HOST_NETWORK', '')
    return value.lower() in ('true', '1', 'yes')


def _get_kvm_enabled_default() -> bool:
    """Get the default value for kvm_enabled from environment variables."""
    value = os.getenv('SANDBOX_KVM_ENABLED', '')
    return value.lower() in ('true', '1', 'yes')


class VolumeMount(BaseModel):
    """Mounted volume within the container."""

    host_path: str
    container_path: str
    mode: str = 'rw'

    model_config = ConfigDict(frozen=True)


class ExposedPort(BaseModel):
    """Exposed port within container to be matched to a free port on the host."""

    name: str
    description: str
    container_port: int = 8000

    model_config = ConfigDict(frozen=True)


@dataclass
class DockerSandboxService(SandboxService):
    """Sandbox service built on docker.

    The Docker API does not currently support async operations, so some of these operations will block.
    Given that the docker API is intended for local use on a single machine, this is probably acceptable.
    """

    sandbox_spec_service: SandboxSpecService
    container_name_prefix: str
    host_port: int
    container_url_pattern: str
    mounts: list[VolumeMount]
    exposed_ports: list[ExposedPort]
    health_check_path: str | None
    httpx_client: httpx.AsyncClient
    max_num_sandboxes: int
    web_url: str | None = None
    permitted_cors_origins: list[str] = field(default_factory=list)
    extra_hosts: dict[str, str] = field(default_factory=dict)
    docker_client: docker.DockerClient = field(default_factory=get_docker_client)
    startup_grace_seconds: int = STARTUP_GRACE_SECONDS
    use_host_network: bool = False
    kvm_enabled: bool = False
    # PocketHands v5-fix2: per-request user context. Injected by
    # DockerSandboxServiceInjector from `state.user_context` when present.
    # Optional so non-request-scoped construction (admin / tests) still works;
    # when None, OH_CREATED_BY_USER_ID_0 is simply not set on the container
    # and webhook callbacks for that sandbox will fail closed with 401.
    user_context: UserContext | None = None

    def _find_unused_port(self) -> int:
        """Find an unused port on the host machine."""
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind(('', 0))
            s.listen(1)
            port = s.getsockname()[1]
        return port

    def _build_bridge_port_mappings(self) -> dict[int, int]:
        """Draw a fresh host port for each exposed container port (bridge mode).

        Called once per `start_sandbox` attempt so a port-bind retry picks new
        host ports rather than re-trying the same rejected one.
        """
        return {
            exposed_port.container_port: self._find_unused_port()
            for exposed_port in self.exposed_ports
        }

    def _remove_container_if_exists(self, container_name: str) -> None:
        """Remove a leftover container by name, ignoring if absent.

        A port-bind failure can leave a created-but-not-started container holding
        the name; without this, the retry would fail with a name conflict instead
        of getting a clean shot at a fresh port.
        """
        try:
            existing = self.docker_client.containers.get(container_name)
        except (NotFound, APIError):
            return
        try:
            existing.remove(force=True)
        except (NotFound, APIError):
            pass

    def _docker_status_to_sandbox_status(self, docker_status: str) -> SandboxStatus:
        """Convert Docker container status to SandboxStatus."""
        status_mapping = {
            'running': SandboxStatus.RUNNING,
            'paused': SandboxStatus.PAUSED,
            # The stop button was pressed in the docker console
            'exited': SandboxStatus.PAUSED,
            'created': SandboxStatus.STARTING,
            'restarting': SandboxStatus.STARTING,
            'removing': SandboxStatus.MISSING,
            'dead': SandboxStatus.ERROR,
        }
        return status_mapping.get(docker_status.lower(), SandboxStatus.ERROR)

    def _get_container_env_vars(self, container) -> dict[str, str | None]:
        env_vars_list = container.attrs['Config']['Env']
        result = {}
        for env_var in env_vars_list:
            if '=' in env_var:
                key, value = env_var.split('=', 1)
                result[key] = value
            else:
                # Handle cases where an environment variable might not have a value
                result[env_var] = None
        return result

    async def _container_to_sandbox_info(self, container) -> SandboxInfo | None:
        """Convert Docker container to SandboxInfo."""
        # Convert Docker status to runtime status
        status = self._docker_status_to_sandbox_status(container.status)

        # Parse creation time
        created_str = container.attrs.get('Created', '')
        try:
            created_at = datetime.fromisoformat(created_str.replace('Z', '+00:00'))
        except (ValueError, AttributeError):
            created_at = utc_now()

        # PocketHands v5-fix2: read env unconditionally — created_by_user_id
        # is stamped at container-creation time and must be returned for
        # paused/stopped sandboxes too, otherwise webhook auth fails closed
        # the moment a sandbox briefly drops out of RUNNING.
        env = self._get_container_env_vars(container)
        created_by_user_id = env.get(CREATED_BY_USER_ID_VARIABLE)

        # Get URL and session key for running containers
        exposed_urls = None
        session_api_key = None

        if status == SandboxStatus.RUNNING:
            # Get session API key first
            session_api_key = env.get(SESSION_API_KEY_VARIABLE)

            # Get the exposed port mappings
            exposed_urls = []

            # Check if container is using host network mode
            network_mode = container.attrs.get('HostConfig', {}).get('NetworkMode', '')
            is_host_network = network_mode == 'host'

            if is_host_network:
                # Host network mode: container ports are directly accessible on host
                for exposed_port in self.exposed_ports:
                    host_port = exposed_port.container_port
                    url = self.container_url_pattern.format(port=host_port)

                    # VSCode URLs require the api_key and working dir
                    if exposed_port.name == VSCODE:
                        url += f'/?tkn={session_api_key}&folder={container.attrs["Config"]["WorkingDir"]}'

                    exposed_urls.append(
                        ExposedUrl(
                            name=exposed_port.name,
                            url=url,
                            port=exposed_port.container_port,
                        )
                    )
            else:
                # Bridge network mode: use port bindings
                port_bindings = container.attrs.get('NetworkSettings', {}).get(
                    'Ports', {}
                )
                if port_bindings:
                    for container_port, host_bindings in port_bindings.items():
                        if host_bindings:
                            host_port = int(host_bindings[0]['HostPort'])
                            matching_port = next(
                                (
                                    ep
                                    for ep in self.exposed_ports
                                    if container_port == f'{ep.container_port}/tcp'
                                ),
                                None,
                            )
                            if matching_port:
                                url = self.container_url_pattern.format(port=host_port)

                                # VSCode URLs require the api_key and working dir
                                if matching_port.name == VSCODE:
                                    url += f'/?tkn={session_api_key}&folder={container.attrs["Config"]["WorkingDir"]}'

                                exposed_urls.append(
                                    ExposedUrl(
                                        name=matching_port.name,
                                        url=url,
                                        port=matching_port.container_port,
                                    )
                                )

        if not container.image.tags:
            _logger.debug(
                f'Skipping container {container.name!r}: image has no tags (image id: {container.image.id})'
            )
            return None

        return SandboxInfo(
            id=container.name,
            created_by_user_id=created_by_user_id,
            sandbox_spec_id=container.image.tags[0],
            status=status,
            session_api_key=session_api_key,
            exposed_urls=exposed_urls,
            created_at=created_at,
        )

    async def _container_to_checked_sandbox_info(self, container) -> SandboxInfo | None:
        sandbox_info = await self._container_to_sandbox_info(container)
        if (
            sandbox_info
            and self.health_check_path is not None
            and sandbox_info.exposed_urls
        ):
            app_server_url = next(
                exposed_url.url
                for exposed_url in sandbox_info.exposed_urls
                if exposed_url.name == AGENT_SERVER
            )
            try:
                # When running in Docker, replace localhost hostname with host.docker.internal for internal requests
                app_server_url = replace_localhost_hostname_for_docker(app_server_url)

                response = await self.httpx_client.get(
                    f'{app_server_url}{self.health_check_path}'
                )
                response.raise_for_status()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                # Get the started_at from the docker container info and fallback to sandbox created_at
                try:
                    state = container.attrs['State']
                    started_at = datetime.fromisoformat(state['StartedAt'])
                except Exception:
                    _logger.debug('Error getting container start time')
                    state = {}
                    started_at = sandbox_info.created_at

                # PocketHands cold-boot fix (2026-06-17): a health-probe failure
                # is NOT proof the sandbox is dead. "Server disconnected without
                # sending a response" / connection-refused just means uvicorn
                # hasn't bound its port yet. The ONLY authoritative "this sandbox
                # is dead" signal is the docker container itself having stopped.
                # So before escalating to a terminal ERROR (which surfaces to the
                # app as a 500 and kills the new-chat flow), require BOTH:
                #   (a) we're past the startup grace window, AND
                #   (b) the container is no longer actually running.
                # A slow-but-still-running container stays STARTING and the
                # caller keeps polling, which is what fixes the cold-boot race.
                grace_expired = started_at < utc_now() - timedelta(
                    seconds=self.startup_grace_seconds
                )
                container_alive = str(state.get('Status', '')).lower() == 'running'

                if grace_expired and not container_alive:
                    _logger.info(
                        f'Sandbox server not running and container is not alive '
                        f'(status={state.get("Status")!r}): {app_server_url} : {exc}'
                    )
                    sandbox_info.status = SandboxStatus.ERROR
                else:
                    _logger.debug(
                        f'Sandbox server not yet available (still starting; '
                        f'grace_expired={grace_expired}, '
                        f'container_alive={container_alive}): '
                        f'{app_server_url} : {exc}'
                    )
                    sandbox_info.status = SandboxStatus.STARTING
                sandbox_info.exposed_urls = None
                sandbox_info.session_api_key = None
        return sandbox_info

    async def search_sandboxes(
        self,
        page_id: str | None = None,
        limit: int = 100,
    ) -> SandboxPage:
        """Search for sandboxes."""
        try:
            # Get all containers with our prefix
            all_containers = self.docker_client.containers.list(all=True)
            sandboxes = []

            for container in all_containers:
                if container.name and container.name.startswith(
                    self.container_name_prefix
                ):
                    sandbox_info = await self._container_to_checked_sandbox_info(
                        container
                    )
                    if sandbox_info:
                        sandboxes.append(sandbox_info)

            # Sort by creation time (newest first)
            sandboxes.sort(key=lambda x: x.created_at, reverse=True)

            # Apply pagination
            start_idx = 0
            if page_id:
                try:
                    start_idx = int(page_id)
                except ValueError:
                    start_idx = 0

            end_idx = start_idx + limit
            paginated_containers = sandboxes[start_idx:end_idx]

            # Determine next page ID
            next_page_id = None
            if end_idx < len(sandboxes):
                next_page_id = str(end_idx)

            return SandboxPage(items=paginated_containers, next_page_id=next_page_id)

        except APIError:
            return SandboxPage(items=[], next_page_id=None)

    async def get_sandbox(self, sandbox_id: str) -> SandboxInfo | None:
        """Get a single sandbox info."""
        try:
            if not sandbox_id.startswith(self.container_name_prefix):
                return None
            container = self.docker_client.containers.get(sandbox_id)
            return await self._container_to_checked_sandbox_info(container)
        except (NotFound, APIError):
            return None

    async def get_sandbox_by_session_api_key(
        self, session_api_key: str
    ) -> SandboxInfo | None:
        """Get a single sandbox by session API key."""
        try:
            # Get all containers with our prefix
            all_containers = self.docker_client.containers.list(all=True)

            for container in all_containers:
                if container.name and container.name.startswith(
                    self.container_name_prefix
                ):
                    # Check if this container has the matching session API key
                    env_vars = self._get_container_env_vars(container)
                    container_session_key = env_vars.get(SESSION_API_KEY_VARIABLE)

                    if container_session_key == session_api_key:
                        return await self._container_to_checked_sandbox_info(container)

            return None
        except (NotFound, APIError):
            return None

    async def start_sandbox(
        self, sandbox_spec_id: str | None = None, sandbox_id: str | None = None
    ) -> SandboxInfo:
        """Start a new sandbox."""
        # Warn about port collision risk when using host network mode with multiple sandboxes
        if self.use_host_network and self.max_num_sandboxes > 1:
            _logger.warning(
                'Host network mode is enabled with max_num_sandboxes > 1. '
                'Multiple sandboxes will attempt to bind to the same ports, '
                'which may cause port collision errors. Consider setting '
                'max_num_sandboxes=1 when using host network mode.'
            )

        # Enforce sandbox limits by cleaning up old sandboxes
        await self.pause_old_sandboxes(self.max_num_sandboxes - 1)

        if sandbox_spec_id is None:
            sandbox_spec = await self.sandbox_spec_service.get_default_sandbox_spec()
        else:
            sandbox_spec_maybe = await self.sandbox_spec_service.get_sandbox_spec(
                sandbox_spec_id
            )
            if sandbox_spec_maybe is None:
                raise ValueError('Sandbox Spec not found')
            sandbox_spec = sandbox_spec_maybe

        # Generate a sandbox id if none was provided
        if sandbox_id is None:
            sandbox_id = base62.encodebytes(os.urandom(16))

        # Generate container name and session api key
        container_name = f'{self.container_name_prefix}{sandbox_id}'
        session_api_key = base62.encodebytes(os.urandom(32))

        # Prepare environment variables
        env_vars = sandbox_spec.initial_env.copy()
        env_vars[SESSION_API_KEY_VARIABLE] = session_api_key
        env_vars[WEBHOOK_CALLBACK_VARIABLE] = (
            f'http://host.docker.internal:{self.host_port}/api/v1/webhooks'
        )

        # PocketHands v5-fix2: stamp the creator's user_id on the container so
        # _container_to_sandbox_info can later return a real
        # `sandbox_info.created_by_user_id`, which `valid_sandbox` then uses to
        # populate `request.state.user_context` for webhook callbacks. If
        # user_context is missing (admin/test path), the env var is omitted and
        # webhook auth fails closed — see github_oauth_user_auth.get_instance.
        if self.user_context is not None:
            creator_user_id = await self.user_context.get_user_id()
            if creator_user_id:
                env_vars[CREATED_BY_USER_ID_VARIABLE] = creator_user_id

        # Set CORS origins for remote browser access when web_url is configured.
        # This allows the agent-server container to accept requests from the
        # frontend when running OpenHands on a remote machine.
        # Each origin gets its own indexed env var (OH_ALLOW_CORS_ORIGINS_0, _1, etc.)
        cors_origins: list[str] = []
        if self.web_url:
            cors_origins.append(self.web_url)
        cors_origins.extend(self.permitted_cors_origins)
        # Deduplicate while preserving order
        seen: set[str] = set()
        for origin in cors_origins:
            if origin not in seen:
                seen.add(origin)
                idx = len(seen) - 1
                env_vars[f'OH_ALLOW_CORS_ORIGINS_{idx}'] = origin

        # Prepare port mappings and add port environment variables.
        # When using host network, container ports are directly accessible on the
        # host so we use the container ports directly instead of mapping to random
        # host ports. In bridge mode the host ports are drawn per attempt inside
        # the retry loop below (so a port-bind retry picks fresh ports), but the
        # container-port env vars are constant and set here.
        for exposed_port in self.exposed_ports:
            env_vars[exposed_port.name] = str(exposed_port.container_port)

        # Prepare labels
        labels = {
            'sandbox_spec_id': sandbox_spec.id,
        }

        # Prepare volumes
        volumes = {
            mount.host_path: {
                'bind': mount.container_path,
                'mode': mount.mode,
            }
            for mount in self.mounts
        }

        # Determine network mode
        network_mode = 'host' if self.use_host_network else None

        if self.use_host_network:
            _logger.info(f'Starting sandbox {container_name} with host network mode')

        # Determine devices to pass through (e.g., /dev/kvm for hardware virtualization)
        devices = ['/dev/kvm:/dev/kvm:rwm'] if self.kvm_enabled else None

        if self.kvm_enabled:
            _logger.info(
                f'Starting sandbox {container_name} with KVM device passthrough'
            )

        # Bridge mode can hit an intermittent host port-bind rejection (WinNAT /
        # Hyper-V excluded ranges); a freshly drawn port usually succeeds, so
        # retry the run with new host ports before giving up. Host-network mode
        # has no host-port mapping to redraw, so it makes a single attempt.
        port_mappings: dict[int, int] | None = None
        attempts = 1 if self.use_host_network else _PORT_BIND_RETRY_ATTEMPTS
        for attempt in range(1, attempts + 1):
            if not self.use_host_network:
                port_mappings = self._build_bridge_port_mappings()
            try:
                # Create and start the container
                container = self.docker_client.containers.run(  # type: ignore[call-overload,misc]
                    image=sandbox_spec.id,
                    command=sandbox_spec.command,  # Use default command from image
                    remove=False,
                    name=container_name,
                    environment=env_vars,
                    ports=port_mappings,
                    volumes=volumes,
                    working_dir=sandbox_spec.working_dir,
                    labels=labels,
                    detach=True,
                    # Use Docker's tini init process to ensure proper signal handling and reaping of
                    # zombie child processes.
                    init=True,
                    # Allow agent-server containers to resolve host.docker.internal
                    # and other custom hostnames for LAN deployments
                    # Note: extra_hosts is not needed with host network mode
                    extra_hosts=self.extra_hosts
                    if self.extra_hosts and not self.use_host_network
                    else None,
                    # Network mode: 'host' for host networking, None for default bridge
                    network_mode=network_mode,
                    # Device passthrough for KVM hardware virtualization
                    devices=devices,
                )

                sandbox_info = await self._container_to_sandbox_info(container)
                assert sandbox_info is not None
                return sandbox_info

            except APIError as e:
                is_port_bind = not self.use_host_network and _is_port_bind_error(e)
                last_ports = sorted((port_mappings or {}).values())
                if is_port_bind and attempt < attempts:
                    # Drop any half-created container holding the name, then retry
                    # with fresh host ports.
                    self._remove_container_if_exists(container_name)
                    _logger.warning(
                        'Sandbox %s failed to bind host port(s) %s on attempt '
                        '%d/%d (%s); retrying with fresh ports',
                        container_name,
                        last_ports,
                        attempt,
                        attempts,
                        e,
                    )
                    continue
                if is_port_bind:
                    # Exhausted every retry on port-bind failures — surface the
                    # attempt count and the final host ports so the WinNAT
                    # excluded-range case is diagnosable from the terminal error.
                    _logger.error(
                        'Sandbox %s exhausted all %d host port-bind attempt(s) '
                        '(last ports %s): %s',
                        container_name,
                        attempts,
                        last_ports,
                        e,
                    )
                    raise SandboxError(
                        f'Failed to start container {container_name} after '
                        f'{attempts} host port-bind attempt(s) '
                        f'(last ports {last_ports}): {e}'
                    )
                raise SandboxError(f'Failed to start container: {e}')

        # Unreachable: the loop always returns on success or raises on the final
        # attempt. Present so the function has no implicit `None` return path.
        raise SandboxError(
            f'Failed to start container {container_name} after {attempts} attempt(s)'
        )

    async def resume_sandbox(self, sandbox_id: str) -> bool:
        """Resume a paused sandbox."""
        # Enforce sandbox limits by cleaning up old sandboxes
        await self.pause_old_sandboxes(self.max_num_sandboxes - 1)

        try:
            if not sandbox_id.startswith(self.container_name_prefix):
                return False
            container = self.docker_client.containers.get(sandbox_id)

            if container.status == 'paused':
                container.unpause()
            elif container.status == 'exited':
                container.start()

            return True
        except (NotFound, APIError):
            return False

    async def pause_sandbox(self, sandbox_id: str) -> bool:
        """Pause a running sandbox."""
        try:
            if not sandbox_id.startswith(self.container_name_prefix):
                return False
            container = self.docker_client.containers.get(sandbox_id)

            if container.status == 'running':
                container.pause()

            return True
        except (NotFound, APIError):
            return False

    async def delete_sandbox(self, sandbox_id: str) -> bool:
        """Delete a sandbox."""
        try:
            if not sandbox_id.startswith(self.container_name_prefix):
                return False
            container = self.docker_client.containers.get(sandbox_id)

            # Stop the container if it's running
            if container.status in ['running', 'paused']:
                container.stop(timeout=10)

            # Remove the container
            container.remove()

            # Remove associated volume
            try:
                volume_name = f'openhands-workspace-{sandbox_id}'
                volume = self.docker_client.volumes.get(volume_name)
                volume.remove()
            except (NotFound, APIError):
                # Volume might not exist or already removed
                pass

            return True
        except (NotFound, APIError):
            return False


class DockerSandboxServiceInjector(SandboxServiceInjector):
    """Dependency injector for docker sandbox services."""

    container_url_pattern: str = Field(
        default='http://localhost:{port}',
        description=(
            'URL pattern for exposed sandbox ports. Use {port} as placeholder. '
            'For remote access, set to your server IP (e.g., http://192.168.1.100:{port}). '
            'Configure via OH_SANDBOX_CONTAINER_URL_PATTERN environment variable.'
        ),
    )
    host_port: int = Field(
        default=3000,
        description=(
            'The port on which the main OpenHands app server is running. '
            'Used for webhook callbacks from agent-server containers. '
            'If running OpenHands on a non-default port, set this to match. '
            'Configure via OH_SANDBOX_HOST_PORT environment variable.'
        ),
    )
    container_name_prefix: str = 'oh-agent-server-'
    max_num_sandboxes: int = Field(
        default=5,
        description='Maximum number of sandboxes allowed to run simultaneously',
    )
    mounts: list[VolumeMount] = Field(default_factory=list)
    exposed_ports: list[ExposedPort] = Field(
        default_factory=lambda: [
            ExposedPort(
                name=AGENT_SERVER,
                description=(
                    'The port on which the agent server runs within the container'
                ),
                container_port=8000,
            ),
            ExposedPort(
                name=VSCODE,
                description=(
                    'The port on which the VSCode server runs within the container'
                ),
                container_port=8001,
            ),
            ExposedPort(
                name=WORKER_1,
                description=(
                    'The first port on which the agent should start application servers.'
                ),
                container_port=8011,
            ),
            ExposedPort(
                name=WORKER_2,
                description=(
                    'The second port on which the agent should start application servers.'
                ),
                container_port=8012,
            ),
        ]
    )
    health_check_path: str | None = Field(
        default='/health',
        description=(
            'The url path in the sandbox agent server to check to '
            'determine whether the server is running'
        ),
    )
    extra_hosts: dict[str, str] = Field(
        default_factory=lambda: {'host.docker.internal': 'host-gateway'},
        description=(
            'Extra hostname mappings to add to agent-server containers. '
            'This allows containers to resolve hostnames like host.docker.internal '
            'for LAN deployments and MCP connections. '
            'Format: {"hostname": "ip_or_gateway"}'
        ),
    )
    startup_grace_seconds: int = Field(
        default=STARTUP_GRACE_SECONDS,
        description=(
            'Number of seconds were no response from the agent server is acceptable'
            'before it is considered an error'
        ),
    )
    use_host_network: bool = Field(
        default_factory=_get_use_host_network_default,
        description=(
            'Whether to use host networking mode for agent-server containers. '
            'When enabled, containers share the host network namespace, '
            'making all container ports directly accessible on the host. '
            'This is useful for reverse proxy setups where dynamic port mapping '
            'is problematic. Configure via AGENT_SERVER_USE_HOST_NETWORK environment variable.'
        ),
    )
    kvm_enabled: bool = Field(
        default_factory=_get_kvm_enabled_default,
        description=(
            'Whether to pass through /dev/kvm to sandbox containers for hardware '
            'virtualization support. When enabled, sandboxes can run KVM-accelerated '
            'virtual machines instead of using slower emulation. Requires the host '
            'to have KVM available (/dev/kvm must exist and be accessible). '
            'Configure via SANDBOX_KVM_ENABLED environment variable.'
        ),
    )

    async def inject(
        self, state: InjectorState, request: Request | None = None
    ) -> AsyncGenerator[SandboxService, None]:
        # Define inline to prevent circular lookup
        from openhands.app_server.config import (
            get_global_config,
            get_httpx_client,
            get_sandbox_spec_service,
        )

        # Get web_url and permitted_cors_origins from global config
        config = get_global_config()
        web_url = config.web_url

        # PocketHands v5-fix2: pull the per-request user_context off the state
        # set by FastAPI middleware / user-auth dependencies. May be None for
        # admin/internal paths (e.g. session_auth's local InjectorState lookup
        # of `get_sandbox_service` uses ADMIN there); in that case the service
        # simply won't stamp OH_CREATED_BY_USER_ID_0 on new containers.
        user_context = getattr(state, USER_CONTEXT_ATTR, None)

        async with (
            get_httpx_client(state) as httpx_client,
            get_sandbox_spec_service(state) as sandbox_spec_service,
        ):
            yield DockerSandboxService(
                sandbox_spec_service=sandbox_spec_service,
                container_name_prefix=self.container_name_prefix,
                host_port=self.host_port,
                container_url_pattern=self.container_url_pattern,
                mounts=self.mounts,
                exposed_ports=self.exposed_ports,
                health_check_path=self.health_check_path,
                httpx_client=httpx_client,
                max_num_sandboxes=self.max_num_sandboxes,
                web_url=web_url,
                permitted_cors_origins=config.permitted_cors_origins,
                extra_hosts=self.extra_hosts,
                startup_grace_seconds=self.startup_grace_seconds,
                use_host_network=self.use_host_network,
                kvm_enabled=self.kvm_enabled,
                user_context=user_context,
            )
