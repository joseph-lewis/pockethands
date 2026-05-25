#!/usr/bin/env python3
"""Ralph supervisor launcher — systemd entry-point (PRD §5.4, T-RP-J9).

Constructs a `RalphSupervisor` from environment-supplied paths and serves
its Unix-socket dispatch forever. SIGTERM / SIGINT cleanly close the
listening socket and unlink it.

Environment variables (all optional — fall back to module defaults):

    RALPH_SUPERVISOR_SOCKET         override DEFAULT_SOCKET_PATH
    RALPH_SUPERVISOR_PROJECTS_ROOT  override DEFAULT_PROJECTS_ROOT
    RALPH_SUPERVISOR_SCRIPTS_DIR    override DEFAULT_SCRIPTS_DIR
    RALPH_SUPERVISOR_HALT_STATUSES  path to halt_statuses.txt (embedded
                                    fallback used when unset / unreadable)

The launcher is intentionally tiny — all logic lives in
ralph_supervisor.py. The launcher only owns wiring + signal handling so
it can be unit-tested cheaply (the supervisor's own test-suite covers
the dispatch).

Deployed to /opt/ralph-supervisor/launcher.py by
pockethands/scripts/install_systemd_unit.sh.
"""
from __future__ import annotations

import asyncio
import os
import signal
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from ralph_supervisor import (  # noqa: E402 — sys.path mutation precedes import
    DEFAULT_PROJECTS_ROOT,
    DEFAULT_SCRIPTS_DIR,
    DEFAULT_SOCKET_PATH,
    RalphSupervisor,
)


def _env_path(key: str, default: Path) -> Path:
    value = os.environ.get(key)
    return Path(value) if value else default


async def main() -> int:
    socket_path = os.environ.get('RALPH_SUPERVISOR_SOCKET', DEFAULT_SOCKET_PATH)
    projects_root = _env_path('RALPH_SUPERVISOR_PROJECTS_ROOT', DEFAULT_PROJECTS_ROOT)
    scripts_dir = _env_path('RALPH_SUPERVISOR_SCRIPTS_DIR', DEFAULT_SCRIPTS_DIR)
    halt_env = os.environ.get('RALPH_SUPERVISOR_HALT_STATUSES')
    halt_path = Path(halt_env) if halt_env else None

    sup = RalphSupervisor(
        projects_root=projects_root,
        scripts_dir=scripts_dir,
        halt_statuses_path=halt_path,
        socket_path=socket_path,
    )

    print(
        f'[ralph-supervisor] starting pid={os.getpid()} '
        f'socket={socket_path} projects_root={projects_root} '
        f'scripts_dir={scripts_dir}',
        flush=True,
    )

    # File-derived registry rebuild on startup (PRD §5.4 invariant).
    sup.refresh()

    server = await sup.serve()

    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)

    try:
        await stop.wait()
    finally:
        server.close()
        await server.wait_closed()
        try:
            os.unlink(socket_path)
        except FileNotFoundError:
            pass
        print('[ralph-supervisor] stopped', flush=True)

    return 0


if __name__ == '__main__':
    sys.exit(asyncio.run(main()))
