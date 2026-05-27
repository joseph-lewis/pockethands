"""Category-C per-user container actions (T-AP2-RC3c + T-MP-29).

RC1 (`per_user_desired_state.py`) builds the READ-ONLY desired-state list.
RC3a (`per_user_category_a_actions.py`) wired the legacy category-A
(knowledge-state) actions; RC3b (`per_user_category_b_actions.py`) the legacy
category-B (DBMCP per-project) layer. Both are DEPRECATED after the 2026-05-27
A/B → C promotion (every MCP is now one-container-per-opt-in-user). This module
is the category-C layer and, after T-MP-29, the ONLY action layer the
background reconciler calls: it consumes the `PerUserContainerEntry` items,
diffs them against the containers that already exist, and applies
create/remove actions in deterministic order.

Scope after T-MP-29 is ALL SIX catalog MCPs — Playwright + Marionette (the
original stateful-session tools) plus Sentinel, Obsidian, MemPalace and DBMCP
(promoted from cat-A/B). Each is one container per opt-in user:
`oh-mcp-${mcp}-${user_safe_id}`.

  create
    Allocate a host port from the MCP's pool (see `default_category_c_configs`
    / each catalog YAML's `port_allocation.range`), provision the MCP's
    per-user storage, then `docker run -d` publishing the allocated port on
    loopback only. The storage differs per MCP and is declared on the config:
      - BIND  (playwright/marionette/sentinel): a per-user host dir
        `${data_root}/${user_safe_id}` bind-mounted at `/data` — `mkdir`'d here.
      - NAMED (mempalace): a per-user docker named volume
        `oh-mcp-mempalace-${user_safe_id}-data` mounted at `/data` —
        auto-created by `docker run -v`, no host `mkdir` needed.
      - NONE  (obsidian/dbmcp): no per-user data volume. Obsidian talks to the
        user's Obsidian.app vault on the Windows host over the REST bridge;
        DBMCP mounts a per-user `--env-file` holding its connection strings.
    For Marionette the per-user resource ALSO includes a dedicated Android AVD
    on the Windows host; RC3c clones it via the `WindowsBridgeCaller` seam
    BEFORE launching the container, and rolls it back if a later step fails.
    DBMCP is NEVER launched without its secrets `.env` (it would crash-loop) —
    a missing file lands a `SKIP_MISSING_SECRETS_FILE` action instead.

  remove (opt-out) — dispatched on the YAML's `cleanup_on_optout.strategy`:
      - hard_delete_immediate (playwright/marionette/sentinel): `docker rm -f`
        then delete the per-user bind dir, delete the Marionette AVD, release
        the port. No archive — the state is ephemeral.
      - container_hard_then_volume_archive (mempalace): `docker rm -f`, release
        the port, but KEEP the named volume so a re-opt-in within the archive
        window restores the palace. (A time-based GC sweep of stale archived
        volumes is a follow-up — see docs/follow_ups.md.)
      - container_hard_then_vault_archive (obsidian): `docker rm -f`, release
        the port. The vault lives on the Windows host and is untouched (i.e.
        archived by being left alone).
      - container_hard_then_secrets_archive (dbmcp): `docker rm -f`, then move
        the secrets `.env` aside to `${mcp}.env.archived-<UTC>` (kept for the
        archive window rather than deleted immediately, unlike the old cat-B
        path), release the port.
    If `docker rm -f` does NOT succeed the container may still be live on its
    port, so the port + storage + state are kept for the next pass to retry.

Dynamic port allocation uses the `PortAllocator` seam shared with RC3b — RC3c
holds one `RangePortAllocator` per MCP (each over that MCP's pool). On a cold
boot, `inspect_existing_state` recovers the published host port of every live
container from `docker ps`, and `apply_category_c_actions` `reserve()`s those
ports in the allocators BEFORE the create phase — so an allocation after a
reconciler restart never collides with a container that is already bound to a
port. DBMCP publishes NO host port (`publish_host: false` in dbmcp.yml — it is
reached over the `oh-mcp` bridge network by container name), so it neither
allocates nor reserves a port.

DELIBERATE DESIGN NOTE (T-MP-29): the per-MCP quirks the tracker asks to keep
"isolated" live in dedicated config FACTORY functions (`_sentinel_config`,
`_obsidian_config`, `_mempalace_config`, `_dbmcp_config`, …) rather than in N
near-duplicate imperative `_create_<mcp>` helpers. Everything that genuinely
varies between MCPs (image, ports, volume kind, env passthrough, env-file,
run-user, publish toggle, cleanup strategy, emulator flag) is DECLARATIVE, so a
single generic `_create_c_container` / `_remove_c_container` drives all six off
the config. This is the same "one injective engine, deliberate documented
shape" discipline RC3b used for its `_`-separator container names: fewer code
paths = fewer places a per-user isolation bug can hide.

The function NEVER raises out. Every failure — including an injected
`DockerRunner` or `WindowsBridgeCaller` that itself throws — becomes an
`ActionRecord` with `success=False`. This mirrors Part 1's reconciler
contract (PRD §10 T-AP-G3): the 60s timer must never see an unhandled
exception. Failed actions are also logged at WARNING level with the port /
volume / AVD identifiers attached so a port collision or a leaked AVD is
diagnosable from production logs alone.

Hardening: `user_safe_id` is re-validated here (defence-in-depth) per the
T-AP-E5 lesson — on BOTH the create path AND the remove path. This layer
VALIDATES and REJECTS — it does NOT normalise: the per-user volume path
`${data_root}/${user_safe_id}` would let a `.` / `..` / `/` / `\\`-bearing id
escape the data root (the remove path `shutil.rmtree`s that directory, so an
unvalidated id recovered from a malformed container name could delete a
directory outside the data root), and a normalised id could silently alias
two distinct raw identities onto one container. Anything not already matching
`^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` yields a skip / refusal and no docker run /
no filesystem `rmtree` / no bridge call.
"""
from __future__ import annotations

import hashlib
import logging
import os
import re
import shutil
import time
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Callable, Protocol

from .per_user_category_b_actions import PortAllocator, RangePortAllocator
from .per_user_desired_state import PerUserContainerEntry
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


CATEGORY_C_MCPS: frozenset[str] = frozenset(
    {'playwright', 'marionette', 'sentinel', 'obsidian', 'mempalace', 'dbmcp'}
)
"""The closed set of category-C MCPs RC3c knows how to provision.

All six catalog entries are category C after the 2026-05-27 A/B → C promotion
(T-MP-29). Adding a 7th MCP means adding it here AND to
`default_category_c_configs`."""

# Validator (not a normaliser): first char alphanumeric (rejects leading `-`),
# rest `[A-Za-z0-9-]`, total length 1..32. Rejects '', '.', '..', '/', '\\',
# '_', whitespace, and anything else. Mirrors `windows_bridge._is_safe_user_id`
# and `per_user_category_b_actions.SAFE_ID_RE`.
SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

# Recovers the host port from a `docker ps` Ports column token such as
# `127.0.0.1:6042->8931/tcp`. RC3c publishes on loopback only, so the scan
# only ever needs to match the `127.0.0.1:` form.
_LOOPBACK_PORT_RE = re.compile(r'127\.0\.0\.1:(\d+)->')

# ── Per-user Sentinel MCP credentials (POCKETHANDS_SENTINEL_MULTI_TENANT §6.2) ─

#: Env var naming the multi-tenant Sentinel server the per-user MCP shim talks
#: to. ONE global value, but its PRESENCE is the feature switch: unset means the
#: dev / single-tenant install, where the legacy `SENTINEL_API_TOKEN` bearer is
#: used instead (PRD §6.2 legacy fallback).
SENTINEL_BASE_URL_ENV = 'SENTINEL_BASE_URL'
#: Env var carrying the per-user, freshly-minted Sentinel-audience JWT.
SENTINEL_JWT_ENV = 'SENTINEL_JWT'

#: A per-user env contributor: given a validated `user_safe_id` it returns the
#: extra `NAME=VALUE` env to inject into THAT user's container, computed at
#: create time. Unlike `env_passthrough` (which copies ONE global host value to
#: every user), this is keyed to the individual user — the seam Sentinel uses to
#: mint a per-user JWT (PRD §6.2). `CategoryCMcpConfig.per_user_env` holds one.
PerUserEnvBuilder = Callable[[str], 'dict[str, str]']


def _validated_safe_id(raw: object) -> str | None:
    """Return `raw` unchanged iff it is already a safe id, else None.

    REJECTS rather than normalises (see module docstring): a value that needs
    fixing must not be silently aliased onto a different container / volume
    path, nor allowed to escape the data root. T-AP-E5 path-traversal +
    argv-injection guard. Applied on both the create and the remove path.
    """
    if not isinstance(raw, str):
        return None
    return raw if SAFE_ID_RE.match(raw) else None


# ─── Windows-bridge seam (Marionette AVD lifecycle) ──────────────────────────


@dataclass(frozen=True)
class AvdInfo:
    """Identity of one per-user Android AVD returned by `clone_avd`.

    `adb_port` is the emulator's console/adb port (PRD §4.6 — 5554, 5556, …);
    RC3c threads `emulator-${adb_port}` into the Marionette container env as
    `DEVICE` so the container's adb client addresses the right emulator.
    """

    avd_name: str
    adb_port: int


class WindowsBridgeCaller(Protocol):
    """Thin protocol so tests inject a recorder; prod wires the real
    windows-bridge HTTP client (`windows_bridge`, T-AP2-MAR2 / T-MP-30).

    `clone_avd` maps to the bridge's `POST /avd/clone` (idempotent — the
    bridge short-circuits if the AVD already exists). `delete_avd` removes the
    per-user AVD + snapshots from the Windows host on opt-out (and on create
    rollback). Only Marionette uses this seam; the other MCPs never call it.
    """

    def clone_avd(self, user_safe_id: str) -> AvdInfo: ...
    def delete_avd(self, user_safe_id: str) -> None: ...


class _NoopWindowsBridgeCaller:
    """Default for runtimes that don't wire the windows-bridge at all.
    Raises on every call so missing wiring shows up loudly, never silently —
    a Marionette create with no bridge becomes a `success=False` record."""

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        raise RuntimeError(
            'WindowsBridgeCaller not configured — wire a real or fake caller '
            'into CategoryCRuntime.windows_bridge before provisioning '
            'Marionette.'
        )

    def delete_avd(self, user_safe_id: str) -> None:
        raise RuntimeError('WindowsBridgeCaller not configured (delete_avd)')


# AVD-name + adb-port derivation, kept byte-identical to the windows-bridge so a
# `user_safe_id` resolves to the SAME emulator identity on both sides:
#   bridge `/avd/clone` computes `AVD_<user_safe_id>_<_DEFAULT_IMAGE_TAG>` and the
#   `AVD_<token>_Pixel6API34` shape the fakes + T-AP2-TEST3 audit assert.
_AVD_TEMPLATE_TAG = 'Pixel6API34'

# Android emulator console ports: EVEN ints in [5554, 5680] — exactly 64 slots
# (mirrors `windows_bridge._MIN_ADB_PORT`/`_MAX_ADB_PORT` + `_is_safe_adb_port`).
# adb itself listens on console+1 (odd); the reconciler tracks the console port.
_ADB_PORT_BASE = 5554
_ADB_PORT_SLOTS = 64


def _avd_name_for(user_safe_id: str) -> str:
    """`AVD_<user_safe_id>_Pixel6API34` — the bridge's clone-target name."""
    return f'AVD_{user_safe_id}_{_AVD_TEMPLATE_TAG}'


def _derive_adb_port(user_safe_id: str) -> int:
    """Deterministic even console port in [5554, 5680] from the user id.

    The bridge's `/avd/clone` response does not (yet) carry an `adb_port`, and
    there is no central allocator, so the caller must produce one. A stable hash
    keeps the SAME user on the SAME port across reconciler restarts (idempotent
    `docker run` env). Collision risk is the birthday bound over 64 slots — the
    authoritative fix is for the bridge to own port allocation and return it
    from `/avd/clone` (see docs/follow_ups.md); this client already prefers a
    server-supplied `adb_port` whenever the bridge provides one.
    """
    digest = hashlib.sha256(user_safe_id.encode('utf-8')).digest()
    slot = int.from_bytes(digest[:4], 'big') % _ADB_PORT_SLOTS
    return _ADB_PORT_BASE + 2 * slot


class HttpWindowsBridgeCaller:
    """Real `WindowsBridgeCaller` over the windows-bridge REST API (T-MP-30).

    POSTs to the FastAPI windows-bridge (`windows_bridge/main.py`, running on the
    Windows host) and authenticates every call with
    `Authorization: Bearer ${WINDOWS_BRIDGE_TOKEN}`. `base_url` / `token` default
    to the `WINDOWS_BRIDGE_URL` / `WINDOWS_BRIDGE_TOKEN` env vars so prod needs no
    wiring beyond `CategoryCRuntime(windows_bridge=HttpWindowsBridgeCaller())`;
    both stay injectable so T-MP-32 can drive this with respx / httpx_mock.

    Structurally satisfies the `WindowsBridgeCaller` protocol via `clone_avd` /
    `delete_avd` — the two methods RC3c's create/remove paths actually call.
    `start_emulator` / `snapshot` are provided per T-MP-30 for the hibernation
    wake/sleep path; RC3c never invokes them.

    Endpoint map (see windows_bridge/main.py + windows_bridge/README.md):
        clone_avd      -> POST /avd/clone         {user_safe_id}        -> {avd_name, cloned[, adb_port]}
        delete_avd     -> POST /avd/delete         {user_safe_id}        (bridge endpoint TODO — see follow_ups.md)
        start_emulator -> POST /emulator/start     {avd_name, adb_port}
        snapshot       -> POST /emulator/snapshot  {avd_name, adb_port}

    `httpx` is imported lazily so importing this module never drags in an HTTP
    stack on flag-off runtimes (the kill-switch keeps the reconciler dark by
    default); construction only happens once a deployment opts in.
    """

    def __init__(
        self,
        base_url: str | None = None,
        token: str | None = None,
        *,
        timeout: float = 30.0,
    ) -> None:
        url = base_url if base_url is not None else os.environ.get('WINDOWS_BRIDGE_URL', '')
        self._base_url = url.rstrip('/')
        self._token = token if token is not None else os.environ.get('WINDOWS_BRIDGE_TOKEN', '')
        self._timeout = timeout

    def _post(self, path: str, payload: dict) -> dict:
        import httpx  # lazy — keep the HTTP stack out of flag-off module import

        if not self._base_url:
            raise RuntimeError(
                'WINDOWS_BRIDGE_URL not set — HttpWindowsBridgeCaller cannot '
                'reach the windows-bridge'
            )
        headers = {'Authorization': f'Bearer {self._token}'}
        with httpx.Client(timeout=self._timeout) as client:
            resp = client.post(f'{self._base_url}{path}', json=payload, headers=headers)
        resp.raise_for_status()
        return resp.json()

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        body = self._post('/avd/clone', {'user_safe_id': user_safe_id})
        avd_name = body.get('avd_name') or _avd_name_for(user_safe_id)
        adb_port = body.get('adb_port')
        # Prefer a server-supplied port; bool is an int subclass — reject it.
        if not isinstance(adb_port, int) or isinstance(adb_port, bool):
            adb_port = _derive_adb_port(user_safe_id)
        return AvdInfo(avd_name=avd_name, adb_port=adb_port)

    def delete_avd(self, user_safe_id: str) -> None:
        self._post('/avd/delete', {'user_safe_id': user_safe_id})

    def start_emulator(self, user_safe_id: str) -> None:
        self._post(
            '/emulator/start',
            {
                'avd_name': _avd_name_for(user_safe_id),
                'adb_port': _derive_adb_port(user_safe_id),
            },
        )

    def snapshot(self, user_safe_id: str) -> None:
        self._post(
            '/emulator/snapshot',
            {
                'avd_name': _avd_name_for(user_safe_id),
                'adb_port': _derive_adb_port(user_safe_id),
            },
        )


# ─── Per-MCP configuration ───────────────────────────────────────────────────


class VolumeKind(str, Enum):
    """How an MCP's per-user storage is mounted into its container.

    BIND  — a per-user host directory `${data_root}/${user_safe_id}` bind-mounted
            at `container_data_path`. `mkdir`'d on create, `rmtree`'d on a
            hard-delete opt-out (playwright / marionette / sentinel).
    NAMED — a per-user docker named volume `oh-mcp-${mcp}-${user_safe_id}-data`.
            Auto-created by `docker run -v`; never `mkdir`'d on the host. Kept
            (archived) on opt-out for `volume_archive` strategies (mempalace).
    NONE  — no per-user data volume. Obsidian reaches the Windows-host vault over
            the REST bridge; DBMCP mounts an `--env-file` instead of a volume.
    """

    BIND = 'bind'
    NAMED = 'named'
    NONE = 'none'


class CleanupStrategy(str, Enum):
    """Opt-out cleanup, mirroring each YAML's `cleanup_on_optout.strategy`."""

    HARD_DELETE_IMMEDIATE = 'hard_delete_immediate'
    VOLUME_ARCHIVE = 'container_hard_then_volume_archive'
    VAULT_ARCHIVE = 'container_hard_then_vault_archive'
    SECRETS_ARCHIVE = 'container_hard_then_secrets_archive'


@dataclass(frozen=True)
class CategoryCMcpConfig:
    """Everything RC3c needs to launch one MCP's per-user container.

    The defaults reproduce the ORIGINAL playwright/marionette behaviour exactly
    (BIND volume, loopback publish, no env passthrough, hard-delete cleanup), so
    enriching this dataclass for the cat-A/B → C promotion (T-MP-29) does not
    change how the two original MCPs are provisioned.

    `data_root` is the host parent dir for BIND volumes — the volume for user
    `u` is `${data_root}/${u}`, bind-mounted at `container_data_path`. It is
    inert for NAMED / NONE volume kinds. `command` is appended after the image.
    `env_passthrough` names host env vars threaded into the container as
    `-e NAME=VALUE` (only when set in `os.environ`). `uses_secrets_env_file`
    mounts `${secrets_root}/${user}/${mcp}.env` via `--env-file` (DBMCP).
    `publish_host=False` skips the `-p` publish AND port allocation entirely
    (DBMCP is reached over the bridge network by name). `run_user` sets
    `--user`. `needs_emulator` flags Marionette so the create path clones an AVD
    and the remove path deletes it. `per_user_env`, when set, is called with the
    `user_safe_id` at create time and contributes PER-USER `-e NAME=VALUE` env
    (e.g. Sentinel's freshly-minted JWT — PRD §6.2); `None` (the default) keeps
    the original "global passthrough only" behaviour for every other MCP.
    """

    mcp_name: str
    image: str
    container_port: int           # MCP server's internal listen port
    port_lo: int                  # inclusive host-port pool bound
    port_hi: int                  # inclusive host-port pool bound
    data_root: Path               # per-user BIND volume parent on the host
    container_data_path: str = '/data'
    command: tuple[str, ...] = ()
    extra_run_args: tuple[str, ...] = ()
    needs_emulator: bool = False
    volume_kind: VolumeKind = VolumeKind.BIND
    env_passthrough: tuple[str, ...] = ()
    publish_host: bool = True
    run_user: str | None = None
    uses_secrets_env_file: bool = False
    cleanup_strategy: CleanupStrategy = CleanupStrategy.HARD_DELETE_IMMEDIATE
    per_user_env: PerUserEnvBuilder | None = None


def _named_volume(mcp_name: str, user_safe_id: str) -> str:
    """`oh-mcp-${mcp}-${user_safe_id}-data` — the per-user named volume.

    Matches `mempalace.yml`'s `volume_template: oh-mcp-mempalace-${user_safe_id}
    -data`. INJECTIVE for the same reason `_container_name` is."""
    return f'oh-mcp-{mcp_name}-{user_safe_id}-data'


# ── Per-MCP config factories — each isolates ONE MCP's quirks (T-MP-29) ───────


def _playwright_config(data_root: Path) -> CategoryCMcpConfig:
    """Stateless headless-browser sessions; published MS image; hard delete."""
    return CategoryCMcpConfig(
        mcp_name='playwright',
        image='mcr.microsoft.com/playwright/mcp:v0.0.75',
        container_port=8931,
        port_lo=6000,
        port_hi=6099,
        data_root=data_root,
        command=('--port', '8931', '--host', '0.0.0.0'),
    )


def _marionette_config(data_root: Path) -> CategoryCMcpConfig:
    """Per-user Android emulator AVD on the Windows host; built-locally image."""
    return CategoryCMcpConfig(
        mcp_name='marionette',
        image='pockethands-mcp-marionette:from-catalog',
        container_port=8930,
        port_lo=6100,
        port_hi=6199,
        data_root=data_root,
        # Reach the Windows host's adb server (5037) via WSL2 mirrored
        # networking — same `extra_hosts` shape as catalog/marionette.yml.
        extra_run_args=('--add-host', 'host.docker.internal:host-gateway'),
        needs_emulator=True,
    )


def build_sentinel_user_env(user_safe_id: str) -> dict[str, str]:
    """Per-user Sentinel MCP credentials for one user's container (PRD §6.2).

    Implements the PRD §6.2 `build_user_env` contract against the as-built
    per-user reconciler: when `SENTINEL_BASE_URL` is set, inject it together
    with a FRESH, per-user `SENTINEL_JWT` minted from the user's identity
    (`sub == user_safe_id`) so the central multi-tenant Sentinel's
    `pickProviderAndModel` tier-0 resolves THAT user's model + key. When
    `SENTINEL_BASE_URL` is unset (the Mac / dev single-tenant install), inject
    NOTHING and warn — the container's Sentinel MCP shim then falls through to
    the legacy `SENTINEL_API_TOKEN` bearer (still threaded via the config's
    `env_passthrough`). This is the I3 / AC6 acceptance: both keys present and
    the JWT carries the user identity when configured; gracefully absent (with
    the legacy fallback intact) otherwise.

    NEVER raises (the reconciler's 60s-timer no-raise contract): a minting
    failure — e.g. no RS256 signing key resolvable (`SentinelJwtKeyUnavailable`)
    — degrades to the SAME no-injection / legacy-fallback path as an unset base
    URL, with a warning, rather than aborting the container create.
    `mint_sentinel_jwt` is imported LAZILY so this module stays importable on a
    bare host without PyJWT (same discipline as the lazy `httpx` import in
    `HttpWindowsBridgeCaller`). The reconciler layer holds only the
    `user_safe_id` (no separate human login), so it is used for both the `sub`
    and `login` claims.
    """
    sentinel_base = os.environ.get(SENTINEL_BASE_URL_ENV)
    if not sentinel_base:
        logger.warning(
            '%s unset — skipping per-user Sentinel JWT env injection for '
            'user=%s; container falls back to the legacy SENTINEL_API_TOKEN '
            'bearer (single-tenant / operator-default path).',
            SENTINEL_BASE_URL_ENV, user_safe_id,
        )
        return {}
    try:
        from openhands.server.sentinel_sync.jwt import mint_sentinel_jwt  # lazy
        token = mint_sentinel_jwt(user_safe_id, user_safe_id)
    except Exception as exc:  # noqa: BLE001 — no-raise; degrade to legacy bearer
        logger.warning(
            'Sentinel JWT mint failed for user=%s (%s: %s) — skipping JWT env '
            'injection; container falls back to legacy SENTINEL_API_TOKEN.',
            user_safe_id, type(exc).__name__, str(exc)[-160:],
        )
        return {}
    return {SENTINEL_BASE_URL_ENV: sentinel_base, SENTINEL_JWT_ENV: token}


def _sentinel_config(data_root: Path) -> CategoryCMcpConfig:
    """Per-user Sentinel: own container + private SQLite DB on a per-user BIND
    dir; hard delete on opt-out (the user's review history lives only in their
    own volume — nothing shared to preserve). Promoted A → C 2026-05-27
    (sentinel.yml).

    Credentials (PRD §6.2): `SENTINEL_API_TOKEN` is threaded from host env as
    the legacy single-tenant bearer; `per_user_env=build_sentinel_user_env`
    additionally mints a PER-USER `SENTINEL_JWT` + threads `SENTINEL_BASE_URL`
    whenever the multi-tenant base URL is configured (no-op otherwise)."""
    return CategoryCMcpConfig(
        mcp_name='sentinel',
        image='pockethands-mcp-sentinel:from-catalog',
        container_port=7777,
        port_lo=7700,
        port_hi=7799,
        data_root=data_root,
        env_passthrough=('SENTINEL_API_TOKEN',),
        per_user_env=build_sentinel_user_env,
        cleanup_strategy=CleanupStrategy.HARD_DELETE_IMMEDIATE,
    )


def _obsidian_config() -> CategoryCMcpConfig:
    """Per-user Obsidian REST bridge. NO per-user data volume — the vault lives
    on the Windows host and the container reaches it over `OBSIDIAN_BASE_URL`
    (`host.docker.internal:27124`), so the only per-user state is the vault
    itself, which the reconciler never touches. On opt-out the container is torn
    down but the vault is left in place (archived). Promoted A → C 2026-05-27
    (obsidian.yml)."""
    return CategoryCMcpConfig(
        mcp_name='obsidian',
        image='ghcr.io/cyanheads/obsidian-mcp-server:3.1.4',
        container_port=3010,
        port_lo=3000,
        port_hi=3099,
        data_root=Path('/data/obsidian'),  # inert — NONE volume kind
        volume_kind=VolumeKind.NONE,
        env_passthrough=(
            'OBSIDIAN_API_KEY',
            'OBSIDIAN_BASE_URL',
            'OBSIDIAN_WRITE_ALLOWED',
            'LOGS_DIR',
        ),
        # Reach the Windows host's Obsidian Local REST API via WSL2 mirrored
        # networking — same `extra_hosts` shape as obsidian.yml.
        extra_run_args=('--add-host', 'host.docker.internal:host-gateway'),
        cleanup_strategy=CleanupStrategy.VAULT_ARCHIVE,
    )


def _mempalace_config() -> CategoryCMcpConfig:
    """Per-user MemPalace. Uses a per-user docker NAMED volume
    `oh-mcp-mempalace-${user}-data` mounted at `/data` (auto-created by docker
    run). Runs as root inside its isolated namespace so it can write the
    root-owned named volume (mempalace.yml `user: 0:0`), with the bootstrap
    `sh -c` that sets `HOME=/data` and execs the mcpo→mcp_server chain. On
    opt-out the container is removed but the named volume is KEPT (archived) so
    a re-opt-in restores the palace. Promoted A → C 2026-05-27 (mempalace.yml).
    """
    return CategoryCMcpConfig(
        mcp_name='mempalace',
        image='pockethands-mcp-mempalace:from-catalog',
        container_port=8765,
        port_lo=8700,
        port_hi=8799,
        data_root=Path('/data/mempalace'),  # inert — NAMED volume kind
        volume_kind=VolumeKind.NAMED,
        run_user='0:0',
        command=(
            'sh', '-c',
            'export HOME=/data && mkdir -p /data && exec mcpo --host 0.0.0.0 '
            '--port 8765 -- python -m mempalace.mcp_server --palace /data',
        ),
        cleanup_strategy=CleanupStrategy.VOLUME_ARCHIVE,
    )


def _dbmcp_config() -> CategoryCMcpConfig:
    """Per-user DBMCP. NO data volume and NO host port — it is reached over the
    `oh-mcp` bridge network by container name (dbmcp.yml `publish_host: false`),
    and its only per-user state is the connection-string `.env` mounted via
    `--env-file` from `${secrets_root}/${user}/dbmcp.env`. The reconciler never
    writes credentials — it only mounts a file the API layer already created;
    if that file is absent the container is NOT launched. On opt-out the `.env`
    is archived (moved aside), not deleted immediately. Promoted B → C
    2026-05-27 (dbmcp.yml)."""
    return CategoryCMcpConfig(
        mcp_name='dbmcp',
        image='pockethands-mcp-dbmcp:from-catalog',
        container_port=5050,
        port_lo=5000,
        port_hi=5099,
        data_root=Path('/data/dbmcp'),  # inert — NONE volume kind
        volume_kind=VolumeKind.NONE,
        publish_host=False,
        uses_secrets_env_file=True,
        cleanup_strategy=CleanupStrategy.SECRETS_ARCHIVE,
    )


def default_category_c_configs(
    *,
    playwright_data_root: Path = Path('/data/playwright'),
    marionette_data_root: Path = Path('/data/marionette'),
    sentinel_data_root: Path = Path('/data/sentinel'),
) -> dict[str, CategoryCMcpConfig]:
    """Production defaults mirroring the six catalog YAMLs.

    Playwright runs the published Microsoft image; Marionette / Sentinel /
    MemPalace / DBMCP run their built-locally images
    (`pockethands-mcp-${mcp}:from-catalog`, the tag `reconciler._build_image`
    produces); Obsidian runs the upstream `cyanheads` image. The BIND data
    roots are injectable so tests can point them at a `tmp_path`; Obsidian /
    MemPalace / DBMCP have no per-user host dir (Windows-host vault, named
    volume, and env-file respectively).
    """
    return {
        'playwright': _playwright_config(playwright_data_root),
        'marionette': _marionette_config(marionette_data_root),
        'sentinel': _sentinel_config(sentinel_data_root),
        'obsidian': _obsidian_config(),
        'mempalace': _mempalace_config(),
        'dbmcp': _dbmcp_config(),
    }


# ─── Action vocabulary ───────────────────────────────────────────────────────


class ActionKind(str, Enum):
    CREATE_C_CONTAINER = 'create_c_container'
    REMOVE_C_CONTAINER = 'remove_c_container'
    SKIP_INVALID_USER_SAFE_ID = 'skip_invalid_user_safe_id'
    SKIP_UNKNOWN_MCP = 'skip_unknown_mcp'
    SKIP_MISSING_SECRETS_FILE = 'skip_missing_secrets_file'


@dataclass(frozen=True)
class ActionRecord:
    """One audited operation. Tests assert ordered lists of these."""

    kind: ActionKind
    mcp_name: str
    user_safe_id: str
    container_name: str | None = None
    port: int | None = None
    volume_path: str | None = None
    volume_name: str | None = None
    env_file: str | None = None
    avd_name: str | None = None
    success: bool = True
    error: str | None = None


# ─── Existing-state snapshot ─────────────────────────────────────────────────


@dataclass
class CategoryCContainerInfo:
    """Identity of one running per-user category-C container.

    The container name `oh-mcp-${mcp}-${user_safe_id}` is back-parseable (MCP
    names carry no `-`, `user_safe_id` is a single component), so a cold-boot
    `docker ps` scan recovers `mcp_name` + `user_safe_id` directly — no
    secrets-tree cross-reference needed (unlike category B). `port` carries
    the recovered published host port when the scan could read it from the
    `docker ps` Ports column, else `None` (also `None` for DBMCP, which
    publishes no host port).
    """

    mcp_name: str
    user_safe_id: str
    port: int | None = None


@dataclass
class CategoryCExistingState:
    """What the reconciler sees on the server BEFORE acting.

    `existing_containers` maps a per-user container name to its
    `CategoryCContainerInfo`. `apply_category_c_actions` mutates this in place
    so tests can run the function twice on the same state to assert
    idempotency.
    """

    existing_containers: dict[str, CategoryCContainerInfo] = field(default_factory=dict)


# ─── Runtime container (DI seam for tests) ───────────────────────────────────


@dataclass
class CategoryCRuntime:
    """Everything `apply_category_c_actions` needs from the outside world.

    `port_allocators` is keyed by MCP name; `__post_init__` lazily fills in a
    `RangePortAllocator` over each configured MCP's pool for any MCP a caller
    did not pre-seed (tests can inject a recorder for any MCP). Each MCP has
    its OWN allocator so the pools (Playwright 6000-6099, Marionette
    6100-6199, Sentinel 7700-7799, Obsidian 3000-3099, MemPalace 8700-8799)
    never collide. `secrets_root` is the FileSecretsStore root the API layer
    writes per-user `.env` files under (DBMCP only — `None` if unconfigured,
    which makes a DBMCP create skip with `SKIP_MISSING_SECRETS_FILE`).
    """

    mcp_configs: dict[str, CategoryCMcpConfig]
    docker_runner: DockerRunner = real_docker_runner
    windows_bridge: WindowsBridgeCaller = field(default_factory=_NoopWindowsBridgeCaller)
    port_allocators: dict[str, PortAllocator] = field(default_factory=dict)
    secrets_root: Path | None = None

    def __post_init__(self) -> None:
        for mcp_name, cfg in self.mcp_configs.items():
            if mcp_name not in self.port_allocators:
                self.port_allocators[mcp_name] = RangePortAllocator(
                    lo=cfg.port_lo, hi=cfg.port_hi
                )


# ─── Name helper ─────────────────────────────────────────────────────────────


def _container_name(mcp_name: str, user_safe_id: str) -> str:
    """`oh-mcp-${mcp_name}-${user_safe_id}`.

    INJECTIVE for category C: there is only ONE per-user component, MCP names
    (`playwright`, `marionette`, `sentinel`, `obsidian`, `mempalace`, `dbmcp`)
    carry no `-`, and `user_safe_id` is validated to
    `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$`. So distinct (mcp, user) pairs always get
    distinct names — no `_`-separator workaround needed (category B needs one
    only because it joins TWO hyphen-bearing components).
    """
    return f'oh-mcp-{mcp_name}-{user_safe_id}'


# ─── Existing-state inspection ───────────────────────────────────────────────


def inspect_existing_state(
    *,
    docker_runner: DockerRunner = real_docker_runner,
) -> CategoryCExistingState:
    """Cold-boot scan — list `oh-mcp-{<category-c mcp>}-*` containers.

    `mcp_name` + `user_safe_id` are recovered directly from each container
    name (back-parseable — see `_container_name`). The published host port is
    recovered from the `docker ps` Ports column so a post-restart allocation
    can `reserve` it and never collide with a live container; a container with
    no parseable loopback port mapping gets `port=None`. Never raises — a
    docker failure yields an empty best-effort state and a warning.
    """
    state = CategoryCExistingState()
    try:
        ps = docker_runner(
            ['docker', 'ps', '--all', '--format', '{{.Names}}|{{.Ports}}'],
            timeout=15,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        logger.warning(
            'category_c inspect_existing_state: docker ps runner raised — %s',
            exc,
        )
        return state
    if ps.returncode != 0:
        logger.warning(
            'category_c inspect_existing_state: docker ps failed rc=%s err=%s',
            ps.returncode, (ps.stderr or ps.stdout or '')[-200:],
        )
        return state

    for line in (ps.stdout or '').splitlines():
        raw = line.strip()
        if not raw:
            continue
        name, _, ports = raw.partition('|')
        name = name.strip()
        if name in state.existing_containers:
            continue
        for mcp_name in sorted(CATEGORY_C_MCPS):
            prefix = f'oh-mcp-{mcp_name}-'
            if name.startswith(prefix):
                user = name[len(prefix):]
                if user:
                    m = _LOOPBACK_PORT_RE.search(ports)
                    state.existing_containers[name] = CategoryCContainerInfo(
                        mcp_name=mcp_name,
                        user_safe_id=user,
                        port=int(m.group(1)) if m else None,
                    )
                break
    return state


# ─── Internal create/remove helpers ──────────────────────────────────────────


def _create_c_container(
    mcp_name: str,
    user_safe_id: str,
    cfg: CategoryCMcpConfig,
    runtime: CategoryCRuntime,
    state: CategoryCExistingState,
) -> ActionRecord:
    """Provision one per-user category-C container.

    Steps, each rolled back on the failure of a later one: (DBMCP) resolve the
    secrets `.env`; (Marionette) clone the AVD; allocate a host port (unless
    `publish_host` is False); provision storage (BIND `mkdir`; NAMED/NONE are
    no-ops here); `docker run -d`. The nested `_fail` helper centralises
    rollback so no failure branch can leak a port or a freshly-cloned AVD. The
    per-MCP quirks are all declarative on `cfg` (see the module DESIGN NOTE).
    """
    container = _container_name(mcp_name, user_safe_id)
    allocator = runtime.port_allocators[mcp_name]
    avd: AvdInfo | None = None

    # Resolve the per-user storage identity up front so `_fail` records carry it.
    bind_volume: Path | None = (
        cfg.data_root / user_safe_id if cfg.volume_kind == VolumeKind.BIND else None
    )
    named_volume: str | None = (
        _named_volume(mcp_name, user_safe_id)
        if cfg.volume_kind == VolumeKind.NAMED else None
    )
    volume_mount: str | Path | None = bind_volume if bind_volume is not None else named_volume

    def _fail(error: str, *, port: int | None = None) -> ActionRecord:
        # Roll back every resource acquired so far, in reverse order.
        if port is not None:
            allocator.release(port)
        if avd is not None:
            try:
                runtime.windows_bridge.delete_avd(user_safe_id)
            except Exception as exc:  # noqa: BLE001 — best-effort rollback
                error = (f'{error}; avd rollback failed: '
                         f'{type(exc).__name__}: {exc}')
        return ActionRecord(
            kind=ActionKind.CREATE_C_CONTAINER,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            container_name=container,
            port=port,
            volume_path=str(bind_volume) if bind_volume is not None else None,
            volume_name=named_volume,
            avd_name=avd.avd_name if avd else None,
            success=False,
            # Clip from the END only as a final safety bound; the per-step
            # messages already clip their variable (exception/path) parts so
            # the human-readable prefix survives.
            error=error[-300:],
        )

    # ── DBMCP: resolve the per-user secrets .env BEFORE acquiring anything ───
    # A DBMCP container with no creds crash-loops; the API layer writes the
    # file before enqueue. A missing file is a SKIP, not a failed create.
    env_file: Path | None = None
    if cfg.uses_secrets_env_file:
        if runtime.secrets_root is None:
            return ActionRecord(
                kind=ActionKind.SKIP_MISSING_SECRETS_FILE,
                mcp_name=mcp_name,
                user_safe_id=user_safe_id,
                container_name=container,
                success=False,
                error='secrets_root not configured — container not launched',
            )
        env_file = runtime.secrets_root / user_safe_id / f'{mcp_name}.env'
        if not env_file.is_file():
            return ActionRecord(
                kind=ActionKind.SKIP_MISSING_SECRETS_FILE,
                mcp_name=mcp_name,
                user_safe_id=user_safe_id,
                container_name=container,
                env_file=str(env_file),
                success=False,
                error=f'secrets file {env_file} not found — container not launched',
            )

    # ── Marionette: clone the per-user AVD on the Windows host FIRST ─────────
    # A Marionette container is useless without its emulator AVD.
    if cfg.needs_emulator:
        try:
            avd = runtime.windows_bridge.clone_avd(user_safe_id)
        except Exception as exc:  # noqa: BLE001 — bridge client may raise anything
            return _fail(
                f'avd clone failed: {type(exc).__name__}: {str(exc)[-160:]}'
            )

    # ── Allocate a host port from THIS MCP's pool (unless not published) ─────
    port: int | None = None
    if cfg.publish_host:
        try:
            port = allocator.allocate(container)
        except Exception as exc:  # noqa: BLE001 — allocator may raise on exhaustion
            return _fail(
                f'port allocation failed: {type(exc).__name__}: {str(exc)[-160:]}'
            )

    # ── Provision per-user storage ──────────────────────────────────────────
    # BIND: mkdir the host dir. NAMED: auto-created by `docker run -v`. NONE:
    # nothing (Windows-host vault / env-file only).
    if bind_volume is not None:
        try:
            bind_volume.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            return _fail(f'volume mkdir failed: {str(exc)[-160:]}', port=port)

    # ── Per-user computed env (PRD §6.2) ────────────────────────────────────
    # Distinct from cfg.env_passthrough (global host values copied to every
    # user): this is keyed to THIS user — Sentinel mints a per-user JWT here.
    # The builder is no-raise and returns {} when its feature is unconfigured.
    computed_env: dict[str, str] = (
        cfg.per_user_env(user_safe_id) if cfg.per_user_env is not None else {}
    )

    # ── docker run ──────────────────────────────────────────────────────────
    try:
        result = runtime.docker_runner(
            _build_run_argv(
                container, port, volume_mount, cfg, avd, env_file, computed_env
            ),
            timeout=120,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return _fail(
            f'docker run runner raised: {type(exc).__name__}: {str(exc)[-160:]}',
            port=port,
        )

    if result.returncode != 0:
        return _fail(
            f'docker run failed rc={result.returncode}: '
            f'{(result.stderr or result.stdout or "")[-200:]}',
            port=port,
        )

    state.existing_containers[container] = CategoryCContainerInfo(
        mcp_name=mcp_name,
        user_safe_id=user_safe_id,
        port=port,
    )
    return ActionRecord(
        kind=ActionKind.CREATE_C_CONTAINER,
        mcp_name=mcp_name,
        user_safe_id=user_safe_id,
        container_name=container,
        port=port,
        volume_path=str(bind_volume) if bind_volume is not None else None,
        volume_name=named_volume,
        env_file=str(env_file) if env_file is not None else None,
        avd_name=avd.avd_name if avd else None,
    )


def _build_run_argv(
    container: str,
    port: int | None,
    volume_mount: str | Path | None,
    cfg: CategoryCMcpConfig,
    avd: AvdInfo | None,
    env_file: Path | None,
    computed_env: dict[str, str] | None = None,
) -> list[str]:
    """Assemble the `docker run` argv for one per-user category-C container.

    The port is published on LOOPBACK ONLY — these containers are reached by
    the OpenHands runtime over localhost; binding 0.0.0.0 would expose a
    user's browser / emulator / DB / knowledge session to anything that can
    reach the host. (DBMCP sets `publish_host=False` and is reached over the
    bridge network by name instead — no `-p` at all.)
    `--security-opt no-new-privileges:true` blocks in-container privilege
    escalation. `--cap-drop ALL` / `--read-only` are intentionally NOT set: a
    headless browser / emulator client / knowledge server needs writable
    scratch space and assorted runtime capabilities, so tightening those is
    left to a dedicated catalog-hardening pass.

    Order: identity/flags → `--user` → `-p` → `-v` → `--env-file` →
    `-e NAME=VALUE` global passthrough → `-e NAME=VALUE` per-user `computed_env`
    (e.g. Sentinel's minted JWT) → MCP-specific `extra_run_args` → (Marionette)
    emulator env → image → command.
    """
    argv = [
        'docker', 'run', '-d',
        '--name', container,
        '--restart', 'unless-stopped',
        '--security-opt', 'no-new-privileges:true',
    ]
    if cfg.run_user:
        argv += ['--user', cfg.run_user]
    if cfg.publish_host and port is not None:
        argv += ['-p', f'127.0.0.1:{port}:{cfg.container_port}']
    if volume_mount is not None:
        argv += ['-v', f'{volume_mount}:{cfg.container_data_path}']
    if env_file is not None:
        argv += ['--env-file', str(env_file)]
    for name in cfg.env_passthrough:
        value = os.environ.get(name)
        if value is not None:
            argv += ['-e', f'{name}={value}']
    # Per-user computed env (PRD §6.2): minted per-user, injected AFTER the
    # global passthrough. Its keys are not in env_passthrough, so no dup `-e`.
    for name, value in (computed_env or {}).items():
        argv += ['-e', f'{name}={value}']
    argv += list(cfg.extra_run_args)
    if cfg.needs_emulator and avd is not None:
        argv += [
            '-e', 'ADB_HOST=host.docker.internal',
            '-e', 'ADB_PORT=5037',
            '-e', f'DEVICE=emulator-{avd.adb_port}',
            '-e', f'MARIONETTE_AVD={avd.avd_name}',
        ]
    argv.append(cfg.image)
    argv += list(cfg.command)
    return argv


def _cleanup_storage(
    cfg: CategoryCMcpConfig,
    safe_user: str,
    runtime: CategoryCRuntime,
) -> tuple[str | None, str | None, list[str]]:
    """Apply the opt-out cleanup for ONE container's per-user storage + AVD.

    Returns `(volume_path, volume_name, errors)` for the audit record. Called
    only AFTER `docker rm -f` has succeeded AND `safe_user` has passed the
    path-traversal validator — so `rmtree` / archive / bridge calls can never
    run on an unvalidated id. Dispatches on `cfg.cleanup_strategy`:

      HARD_DELETE_IMMEDIATE — BIND dir `rmtree`'d / NAMED volume `docker volume
        rm`'d / NONE no-op; Marionette AVD deleted.
      VOLUME_ARCHIVE       — named volume KEPT (a re-opt-in restores it).
      VAULT_ARCHIVE        — Windows-host vault left untouched.
      SECRETS_ARCHIVE      — the `.env` is moved aside to `${mcp}.env.archived-<UTC>`.
    """
    errors: list[str] = []
    volume_path: str | None = None
    volume_name: str | None = None

    if cfg.cleanup_strategy == CleanupStrategy.HARD_DELETE_IMMEDIATE:
        if cfg.volume_kind == VolumeKind.BIND:
            bind_dir = cfg.data_root / safe_user
            volume_path = str(bind_dir)
            try:
                if bind_dir.exists():
                    shutil.rmtree(bind_dir)
            except OSError as exc:
                errors.append(f'volume rmtree failed: {exc}'[-120:])
        elif cfg.volume_kind == VolumeKind.NAMED:
            volume_name = _named_volume(cfg.mcp_name, safe_user)
            try:
                rm = runtime.docker_runner(
                    ['docker', 'volume', 'rm', '-f', volume_name], timeout=60,
                )
                if rm.returncode != 0:
                    errors.append(
                        f'volume rm failed rc={rm.returncode}: '
                        f'{(rm.stderr or rm.stdout or "")[-100:]}'
                    )
            except Exception as exc:  # noqa: BLE001 — best-effort, no-raise
                errors.append(f'volume rm raised: {type(exc).__name__}: {exc}'[-120:])

    elif cfg.cleanup_strategy == CleanupStrategy.VOLUME_ARCHIVE:
        # Keep the named volume so a re-opt-in within the archive window
        # restores the user's palace. A time-based GC of stale archived volumes
        # is a follow-up (docs/follow_ups.md).
        volume_name = _named_volume(cfg.mcp_name, safe_user)

    elif cfg.cleanup_strategy == CleanupStrategy.VAULT_ARCHIVE:
        # The vault lives on the Windows host and is canonical there — the
        # reconciler tears down the bridge container but never touches the vault.
        pass

    elif cfg.cleanup_strategy == CleanupStrategy.SECRETS_ARCHIVE:
        if runtime.secrets_root is None:
            errors.append('secrets_root not configured — .env not archived')
        else:
            env_file = runtime.secrets_root / safe_user / f'{cfg.mcp_name}.env'
            volume_path = str(env_file)
            try:
                if env_file.is_file():
                    ts = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())
                    env_file.rename(
                        env_file.with_name(f'{cfg.mcp_name}.env.archived-{ts}')
                    )
            except OSError as exc:
                errors.append(f'secrets archive failed: {exc}'[-120:])

    if cfg.needs_emulator:
        try:
            runtime.windows_bridge.delete_avd(safe_user)
        except Exception as exc:  # noqa: BLE001 — bridge may raise anything
            errors.append(f'avd delete failed: {type(exc).__name__}: {exc}'[-120:])

    return volume_path, volume_name, errors


def _remove_c_container(
    container: str,
    info: CategoryCContainerInfo,
    runtime: CategoryCRuntime,
    state: CategoryCExistingState,
) -> ActionRecord:
    """`docker rm -f` then — only on success — apply the per-MCP opt-out
    cleanup (`_cleanup_storage`) and release the port.

    If `docker rm -f` does NOT succeed the container may still be live on its
    port, so the port + storage + state are kept for the next pass to retry.

    `info.user_safe_id` is RE-VALIDATED before any filesystem / bridge call
    (defence-in-depth, T-AP-E5): `inspect_existing_state` accepts any non-empty
    tail of a container name, and a caller can hand-build `state`, so a
    `.`/`..`/`/`-bearing id could otherwise make `shutil.rmtree` escape the
    data root. An invalid id still gets the container `docker rm`'d (that is
    safe — the name is opaque to docker) but the storage cleanup + `delete_avd`
    are REFUSED.
    """
    cfg = runtime.mcp_configs.get(info.mcp_name)
    safe_user = _validated_safe_id(info.user_safe_id)

    try:
        rm = runtime.docker_runner(['docker', 'rm', '-f', container], timeout=60)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return ActionRecord(
            kind=ActionKind.REMOVE_C_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm runner raised: {type(exc).__name__}: {exc}'[-200:],
        )

    if rm.returncode != 0:
        # Container may still be live — keep its port + storage + state.
        return ActionRecord(
            kind=ActionKind.REMOVE_C_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm -f failed rc={rm.returncode}: '
                  f'{(rm.stderr or rm.stdout or "")[-160:]} — '
                  f'port + storage + state kept',
        )

    # Container is gone — now safe to clean up storage + AVD + release the port.
    errors: list[str] = []
    volume_path: str | None = None
    volume_name: str | None = None

    if safe_user is None:
        # The container itself was removed, but an unvalidated id must NEVER
        # reach `rmtree` / archive / `delete_avd` — refuse those ops.
        errors.append(
            f'unsafe user_safe_id {info.user_safe_id!r} recovered from '
            f'container name — volume + AVD cleanup REFUSED (container removed)'
        )
    elif cfg is None:
        errors.append(
            f'no runtime config for mcp {info.mcp_name!r} — storage not cleaned up'
        )
    else:
        volume_path, volume_name, errors = _cleanup_storage(cfg, safe_user, runtime)

    if info.port is not None:
        allocator = runtime.port_allocators.get(info.mcp_name)
        if allocator is not None:
            allocator.release(info.port)
    state.existing_containers.pop(container, None)

    return ActionRecord(
        kind=ActionKind.REMOVE_C_CONTAINER,
        mcp_name=info.mcp_name,
        user_safe_id=info.user_safe_id,
        container_name=container,
        port=info.port,
        volume_path=volume_path,
        volume_name=volume_name,
        success=not errors,
        error='; '.join(errors) if errors else None,
    )


# ─── Public entrypoint ───────────────────────────────────────────────────────


def apply_category_c_actions(
    desired_entries: list[PerUserContainerEntry],
    state: CategoryCExistingState,
    runtime: CategoryCRuntime,
) -> list[ActionRecord]:
    """Drive create → remove for category-C per-user containers.

    Order within a single pass (asserted by the integration test):
      0. RESERVE — every already-existing container's known host port is
                   `reserve`d in its MCP allocator, so a cold-boot create
                   never collides with a live container's port.
      1. CREATE — desired containers that do not yet exist, sorted by
                  (mcp_name, user_safe_id) for determinism.
      2. REMOVE — existing `oh-mcp-{<category-c mcp>}-*` containers no longer
                  desired, sorted by container name.

    `state` is mutated in place — tests can run the function twice on the same
    state to assert idempotency. NEVER raises: any unexpected exception from a
    helper is captured as a `success=False` ActionRecord (the reconciler's 60s
    timer must never see an unhandled exception). Failed actions are logged.
    """
    actions: list[ActionRecord] = []

    # ── RESERVE phase — keep cold-boot allocation off live containers' ports ─
    for cname, info in state.existing_containers.items():
        if info.port is None:
            continue
        allocator = runtime.port_allocators.get(info.mcp_name)
        if allocator is not None:
            allocator.reserve(info.port, cname)

    # Resolve + validate every desired (mcp, user) pair. Build the set of
    # container names we WANT, keyed for the remove diff.
    desired_containers: set[str] = set()
    create_plan: list[tuple[str, str]] = []  # (mcp_name, user_safe_id)
    seen_pairs: set[tuple[str, str]] = set()

    raw_pairs = sorted(
        {
            (e.mcp_name, e.user_safe_id)
            for e in desired_entries
            if e.mcp_name in CATEGORY_C_MCPS
        }
    )

    for mcp_name, user_raw in raw_pairs:
        if mcp_name not in runtime.mcp_configs:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_UNKNOWN_MCP,
                mcp_name=mcp_name,
                user_safe_id=str(user_raw),
                success=False,
                error=f'no runtime config for category-C mcp {mcp_name!r}',
            ))
            continue
        user_safe = _validated_safe_id(user_raw)
        if user_safe is None:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_INVALID_USER_SAFE_ID,
                mcp_name=mcp_name,
                user_safe_id=str(user_raw),
                success=False,
                error=f'rejected user_safe_id {user_raw!r}',
            ))
            continue

        pair = (mcp_name, user_safe)
        if pair in seen_pairs:
            continue  # literal duplicate desired entry — keep one
        seen_pairs.add(pair)
        desired_containers.add(_container_name(mcp_name, user_safe))
        create_plan.append(pair)

    # ── CREATE phase ────────────────────────────────────────────────────────
    for mcp_name, user_safe in sorted(create_plan):
        container = _container_name(mcp_name, user_safe)
        if container in state.existing_containers:
            continue  # idempotent — already running
        cfg = runtime.mcp_configs[mcp_name]
        try:
            actions.append(
                _create_c_container(mcp_name, user_safe, cfg, runtime, state)
            )
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.CREATE_C_CONTAINER,
                mcp_name=mcp_name,
                user_safe_id=user_safe,
                container_name=container,
                success=False,
                error=f'unexpected exception in create: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── REMOVE phase ────────────────────────────────────────────────────────
    for container in sorted(state.existing_containers):
        if container in desired_containers:
            continue
        info = state.existing_containers[container]
        try:
            actions.append(_remove_c_container(container, info, runtime, state))
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.REMOVE_C_CONTAINER,
                mcp_name=info.mcp_name,
                user_safe_id=info.user_safe_id,
                container_name=container,
                success=False,
                error=f'unexpected exception in remove: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── Structured logging — every failure surfaced, plus a summary line ────
    failed = [a for a in actions if not a.success]
    for a in failed:
        logger.warning(
            'category_c_action_failed kind=%s container=%s mcp=%s user=%s '
            'port=%s volume=%s avd=%s error=%s',
            a.kind.value, a.container_name, a.mcp_name, a.user_safe_id,
            a.port, a.volume_path or a.volume_name, a.avd_name, a.error,
        )
    by_kind: dict[str, int] = {}
    for a in actions:
        by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
    logger.info(
        'category_c_actions_summary total=%d succeeded=%d failed=%d %s',
        len(actions),
        len(actions) - len(failed),
        len(failed),
        ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
    )
    return actions
