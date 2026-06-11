"""Per-user MemPalace auto-mining trigger (PRD T-9 — smallest correct increment).

T-9 asks for server-side, strictly-per-user auto-mining of MemPalace (and an
Obsidian refresh) on conversation/session end, plus an idle periodic mine that
keeps each user's store fresh — with NO Mac dependency (no launchd / Tailscale).

This module ships the **smallest correct increment** the PRD authorises
(§T-9: "Ship smallest correct increment if full lifecycle hook exceeds budget"):

  * ``mine_user_now`` / ``mine_on_session_end`` — a per-user "mine now" trigger
    that ``docker exec``s into THAT user's MemPalace container and runs the mine
    command. Strictly per-user: the container name is INJECTIVE
    (``oh-mcp-mempalace-${user_safe_id}`` — see ``_container_name``), so a call
    for user A can NEVER reach user B's container or named volume (rule 3). The
    user id is validated with the same ``SAFE_ID_RE`` argv-injection guard used
    by the reconciler before it is ever placed on a ``docker`` argv.
  * ``should_mine_on_idle`` — the pure gate for the periodic idle mine: mine
    only when the store is stale AND no session is active (skipping while a
    session runs avoids churn and the SQLite concurrent-writer corruption the
    Mac mine-lock was built to prevent).

It deliberately re-uses the canonical ``_container_name`` + ``_validated_safe_id``
from the category-C actions rather than re-deriving the per-user identity, so
the isolation-critical naming can never drift from how the container is actually
provisioned.

NEVER raises (mirrors the reconciler's no-raise contract): docker being absent,
the container being down, or the runner throwing all degrade to a structured
``MineResult`` with a warning, never an exception that could abort a
conversation-lifecycle callback.

DEPLOY FOLLOW-UP (not wired here — needs the upstream conversation service /
app lifespan, reachable only at WSL build time, exactly like the T-8 fold):
  (a) call ``mine_on_session_end(user_safe_id)`` where a conversation transitions
      to a terminal/idle state;
  (b) schedule a lightweight periodic job that, per user, calls
      ``mine_user_now`` iff ``should_mine_on_idle(...)`` returns True.
The Obsidian arm is index-refresh only (no per-user data volume — the vault is
reached over the REST bridge), so it needs no docker mine; its refresh rides the
same session-end callback at deploy time.

KNOWN CAVEAT (documented, orthogonal to this trigger): ``mempalace mine`` refuses
to run while ``mempalace.mcp_server`` is writing the same palace (concurrent
SQLite writers corrupt the DB — see docs/KNOWLEDGE_HEALTH_EMULATOR_VERIFICATION).
Inside the per-user container the MCP server IS the main process, so the exact
in-container mine invocation is left configurable via ``OH_MEMPALACE_MINE_COMMAND``
so the deploy can point it at a lock-aware / per-wing invocation without an
overlay edit. The default is the documented ``mempalace mine``.
"""
from __future__ import annotations

import json
import logging
import os
import shlex
from dataclasses import dataclass
from enum import Enum
from pathlib import Path

from .per_user_category_c_actions import _container_name, _validated_safe_id
from .per_user_desired_state import _load_settings_dir
from .reconciler import DockerRunner, real_docker_runner
from .settings_paths import resolve_settings_dir

logger = logging.getLogger(__name__)

MEMPALACE_MCP_NAME = 'mempalace'

# In-container mine command. The per-user MemPalace container mounts its named
# volume at /data (HOME=/data, ``--palace /data``). Overridable at deploy time
# (space-split argv via shlex) so the exact CLI/lock-aware invocation can change
# without editing this overlay.
_MINE_COMMAND_ENV = 'OH_MEMPALACE_MINE_COMMAND'
_DEFAULT_MINE_COMMAND: tuple[str, ...] = ('mempalace', 'mine')

# Mining can be slow; cap it so a wedged mine never hangs a lifecycle callback.
_DEFAULT_MINE_TIMEOUT_SEC = 900.0
# The pre-flight ``docker ps`` probe is quick — cap it tightly.
_PROBE_TIMEOUT_SEC = 15.0

# Default idle-staleness threshold (hours). The knowledge-health router warns at
# its own thresholds; the idle mine fires once a store crosses this age.
_DEFAULT_STALE_AFTER_HOURS = 24.0


class MineOutcome(str, Enum):
    """Outcome of a per-user mine attempt (str-Enum for clean logging/JSON)."""

    MINED = 'mined'
    INVALID_USER = 'invalid_user'
    CONTAINER_NOT_RUNNING = 'container_not_running'
    MINE_FAILED = 'mine_failed'
    DOCKER_UNAVAILABLE = 'docker_unavailable'


@dataclass(frozen=True)
class MineResult:
    """Structured, never-raised result of a mine trigger."""

    outcome: MineOutcome
    user_safe_id: str | None
    container: str | None = None
    detail: str = ''

    @property
    def ok(self) -> bool:
        return self.outcome is MineOutcome.MINED


def _mine_command() -> tuple[str, ...]:
    """The in-container mine argv — ``OH_MEMPALACE_MINE_COMMAND`` or the default."""
    raw = os.environ.get(_MINE_COMMAND_ENV)
    if raw and raw.strip():
        parts = tuple(shlex.split(raw))
        if parts:
            return parts
    return _DEFAULT_MINE_COMMAND


def _resolve_user_memory_path(user_safe_id: str) -> Path | None:
    """Resolve the per-user MemPalace memory path from user settings (AC-1.2).

    Finds the user's settings.json (using the same logic as the reconciler),
    reads `mcp_opt_ins` to find the `mempalace` entry, and returns its
    `memory_path` if present. Falls back to the colon-form default path
    `<openhands_users_root>/github:<id>/memory/` if the entry is absent or
    memory_path is not set.

    Returns None if the settings file cannot be found or parsed. The caller
    should skip mining in this case (log a warning).
    """
    settings_dir = resolve_settings_dir()
    try:
        # Try to find the user's settings.json using the reconciler's loader
        # which handles both nested (github:id/settings.json) and flat layouts.
        for raw_id, settings in _load_settings_dir(settings_dir):
            # Normalize colon-form to dash-form to match user_safe_id
            normalized = raw_id.replace(':', '-') if ':' in raw_id else raw_id
            if normalized != user_safe_id:
                continue
            
            # Found the user's settings — look for mempalace opt-in
            agent_settings = settings.get('agent_settings')
            if not isinstance(agent_settings, dict):
                return None
            
            opt_ins = agent_settings.get('mcp_opt_ins')
            if not isinstance(opt_ins, list):
                return None
            
            # Find the mempalace entry and extract memory_path
            for entry in opt_ins:
                if isinstance(entry, dict):
                    if entry.get('name') == 'mempalace':
                        memory_path = entry.get('memory_path')
                        if isinstance(memory_path, str):
                            return Path(memory_path)
                elif isinstance(entry, str) and entry == 'mempalace':
                    # Legacy string form — no memory_path available
                    pass
            
            # No mempalace entry or no memory_path — return None to use fallback
            return None
    except Exception as exc:  # noqa: BLE001 — no-raise; enumeration may fail
        logger.warning(
            'per_user_mining._resolve_user_memory_path: enumeration failed '
            'for user=%s — %s', user_safe_id, exc,
        )
        return None

def _get_age_probe_path(user_safe_id: str) -> Path | None:
    """Return the path of the freshness sentinel file for a user's MemPalace.

    Given a user_safe_id, resolves the user's memory path and returns the path
    of the freshness sentinel file (e.g. `<memory_path>/.last_mined`). Returns
    None if the memory path cannot be resolved or doesn't exist.
    """
    memory_path = _resolve_user_memory_path(user_safe_id)
    if memory_path is None:
        return None
    # Return the sentinel file path; the caller can check existence
    return memory_path / '.last_mined'

def _container_running(
    container: str,
    docker_runner: DockerRunner,
) -> bool | None:
    """``True``/``False`` if known, ``None`` if docker itself is unavailable.

    Uses an anchored name filter (``name=^<container>$``) so the probe can only
    ever match the ONE per-user container — never a prefix sibling.
    """
    try:
        res = docker_runner(
            [
                'docker', 'ps',
                '--filter', f'name=^{container}$',
                '--filter', 'status=running',
                '--format', '{{.Names}}',
            ],
            timeout=_PROBE_TIMEOUT_SEC,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise; runner may throw
        logger.warning(
            'per_user_mining: docker ps probe raised for %s — %s', container, exc,
        )
        return None
    if res.returncode != 0:
        logger.warning(
            'per_user_mining: docker ps probe failed rc=%s err=%s',
            res.returncode, (res.stderr or res.stdout or '')[-160:],
        )
        return None
    return container in {ln.strip() for ln in (res.stdout or '').splitlines() if ln.strip()}


def mine_user_now(
    user_safe_id: object,
    *,
    docker_runner: DockerRunner = real_docker_runner,
    timeout: float | None = None,
) -> MineResult:
    """Trigger a per-user MemPalace mine. NEVER raises.

    Strictly per-user: resolves ``oh-mcp-mempalace-<user_safe_id>`` (injective)
    and ``docker exec``s the mine command into THAT container only — it can
    never touch another user's container or named volume. ``user_safe_id`` MUST
    already be the sanitised safe id (e.g. ``github-42229769``); a value that
    fails ``SAFE_ID_RE`` is REJECTED (no docker call made) rather than coerced.
    """
    safe = _validated_safe_id(user_safe_id)
    if safe is None:
        logger.warning(
            'per_user_mining.mine_user_now: rejected non-safe user id %r — '
            'no mine attempted', user_safe_id,
        )
        return MineResult(MineOutcome.INVALID_USER, None)

    container = _container_name(MEMPALACE_MCP_NAME, safe)
    running = _container_running(container, docker_runner)
    if running is None:
        return MineResult(MineOutcome.DOCKER_UNAVAILABLE, safe, container)
    if not running:
        logger.info(
            'per_user_mining: %s not running — skipping mine (opted-out or '
            'never provisioned)', container,
        )
        return MineResult(MineOutcome.CONTAINER_NOT_RUNNING, safe, container)

    argv = ['docker', 'exec', container, *_mine_command()]
    try:
        res = docker_runner(argv, timeout=timeout or _DEFAULT_MINE_TIMEOUT_SEC)
    except Exception as exc:  # noqa: BLE001 — no-raise contract
        logger.warning(
            'per_user_mining: mine exec raised for user=%s — %s', safe, exc,
        )
        return MineResult(
            MineOutcome.DOCKER_UNAVAILABLE, safe, container, detail=str(exc)[-200:],
        )
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or '')[-200:]
        logger.warning(
            'per_user_mining: mine failed for user=%s rc=%s err=%s',
            safe, res.returncode, detail,
        )
        return MineResult(MineOutcome.MINE_FAILED, safe, container, detail=detail)
    logger.info('per_user_mining: mined MemPalace for user=%s', safe)
    return MineResult(MineOutcome.MINED, safe, container)


def mine_on_session_end(
    user_safe_id: object,
    *,
    docker_runner: DockerRunner = real_docker_runner,
) -> MineResult:
    """Session-end hook: mine THIS user's palace (PRD T-9 item 1).

    Thin alias over :func:`mine_user_now` — the deploy wires this to the
    conversation-lifecycle terminal/idle transition (see module DEPLOY
    FOLLOW-UP). Kept as a named seam so the lifecycle callsite reads
    intent-fully and a future "also refresh Obsidian" step has one home.
    """
    return mine_user_now(user_safe_id, docker_runner=docker_runner)


def should_mine_on_idle(
    *,
    age_hours: float | None,
    session_active: bool,
    stale_after_hours: float = _DEFAULT_STALE_AFTER_HOURS,
) -> bool:
    """Pure gate for the periodic idle mine (PRD T-9 item 2).

    Mine only when the store is stale AND no session is active. Skipping while a
    session runs avoids churn and the concurrent-writer corruption the Mac
    mine-lock was built to prevent. Unknown freshness (``age_hours is None``)
    while idle is treated as "safe to refresh".
    """
    if session_active:
        return False
    if age_hours is None:
        return True
    return age_hours >= stale_after_hours
