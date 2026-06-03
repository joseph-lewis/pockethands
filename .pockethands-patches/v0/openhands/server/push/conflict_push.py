"""git_conflict FCM push wiring (Pull-Before-Push + AI-Solve PRD §3/§4).

When the sandbox auto-push aborts on a real rebase conflict (sandbox_push §3
step 3b), it builds a :class:`~openhands.server.push.sandbox_push.ConflictInfo`
and hands it to the injectable ``enqueue_conflict_push`` seam. This module is
the concrete implementation of that seam: it shapes the ``git_conflict``
deep-link notification and dispatches it through the shared
:class:`~openhands.server.push.dispatcher.PushDispatcher`.

PRD §4 deep-link payload (the tap routes the app to the exact chat with the
conflict surfaced)::

    {conversation_id, repo_key, branch, remote, conflicting_files[]}

``conversation_id`` + ``kind`` ride the canonical ``data`` block the existing
Flutter decoder already reads; the rest are carried as ``data_extra`` (the
dispatcher's string-only structured-payload channel). ``conflicting_files`` is
JSON-encoded as an array string — the same representation the server REST API
(``conflict_routes``) and the ``ConversationConflict.conflicting_files_json``
column use, so the client decodes one shape everywhere.

``git_conflict`` is an ERROR-CLASS event (dispatcher ``CONFLICT_KINDS`` /
``CONFLICT_KIND_COPY``): it bypasses the user's min-duration while honouring
quiet hours (enforced upstream in the notify schema gate). This module owns only
the message shaping + dispatch; it never decides whether to send.

Best-effort + total like every other push seam (PRD §4 "never block the turn"):
:func:`make_conflict_push_enqueuer` returns a sync callable that swallows any
dispatch fault so a notification failure can never abort the agent loop.
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Callable, Coroutine, Optional

from .dispatcher import CONFLICT_KIND_COPY, PushDispatcher
from .sandbox_push import ConflictInfo

logger = logging.getLogger(__name__)


# The kind string on the wire (must match dispatcher ``CONFLICT_KINDS``).
GIT_CONFLICT_KIND = "git_conflict"

# ``data_extra`` keys carrying the §4 deep-link payload. All string-only (FCM
# rejects non-strings in ``data``). ``conflicting_files`` is a JSON array string
# mirroring the REST ``conflicting_files`` field + the
# ``ConversationConflict.conflicting_files_json`` column, so the client parses
# one representation across the topic push, the direct push, and the GET record.
CONFLICT_DATA_KEY_FILES = "conflicting_files"
CONFLICT_DATA_KEY_REPO = "repo_key"
CONFLICT_DATA_KEY_BRANCH = "branch"
CONFLICT_DATA_KEY_REMOTE = "remote"


def build_conflict_push_data(conflict: ConflictInfo) -> dict[str, str]:
    """Return the string-only ``data_extra`` for a ``git_conflict`` push.

    ``conversation_id`` and ``kind`` are added by the dispatcher; this returns
    only the §4 deep-link extras. ``conflicting_files`` is ALWAYS present (a JSON
    array string — empty list ``"[]"`` when none were parsed) so the client can
    rely on the key existing; ``repo_key`` / ``branch`` / ``remote`` are omitted
    when ``None`` to keep the wire lean (the client treats an absent key as
    unknown). Every value is a ``str`` — FCM HTTP v1 rejects non-string ``data``.
    """
    data: dict[str, str] = {
        CONFLICT_DATA_KEY_FILES: json.dumps(list(conflict.conflicting_files)),
    }
    if conflict.repo_key is not None:
        data[CONFLICT_DATA_KEY_REPO] = conflict.repo_key
    if conflict.branch is not None:
        data[CONFLICT_DATA_KEY_BRANCH] = conflict.branch
    if conflict.remote is not None:
        data[CONFLICT_DATA_KEY_REMOTE] = conflict.remote
    return data


def build_conflict_copy(conflict: ConflictInfo) -> tuple[str, str]:
    """Return the ``(title, body)`` for a ``git_conflict`` push (PRD §4).

    Title is the fixed ``CONFLICT_KIND_COPY`` headline; the body is templated
    per-conflict (``<repo> · <branch> — remote changed. Tap to resolve.``) so the
    notification names the affected repo/branch. Falls back to the dispatcher's
    default body shape when repo/branch are unknown.
    """
    title, _default_body = CONFLICT_KIND_COPY[GIT_CONFLICT_KIND]
    repo = conflict.repo_key or "your repo"
    branch = conflict.branch or "the branch"
    body = f"{repo} · {branch} — remote changed. Tap to resolve."
    return title, body


async def dispatch_conflict_push(
    dispatcher: PushDispatcher, conflict: ConflictInfo
) -> int:
    """Send the ``git_conflict`` deep-link push for one aborted-on-conflict turn.

    Returns the dispatcher's success count (0 when FCM is unconfigured). No-ops
    (returns 0) when there is no ``conversation_id`` to deep-link to — a push
    with no chat to open is useless and would fail the dispatcher's required-id
    guard anyway.
    """
    if not conflict.conversation_id:
        logger.info(
            "conflict_push: no conversation_id on conflict (repo_key=%r branch=%r); "
            "skipping git_conflict push",
            conflict.repo_key,
            conflict.branch,
        )
        return 0
    title, body = build_conflict_copy(conflict)
    return await dispatcher.send_for_event(
        user_id=conflict.user_id,
        conversation_id=conflict.conversation_id,
        kind=GIT_CONFLICT_KIND,
        title=title,
        body=body,
        data_extra=build_conflict_push_data(conflict),
    )


# A runner bridges the sync ``ConflictPushEnqueuer`` seam to the async
# dispatcher. Injectable so tests run the coroutine deterministically.
ConflictPushRunner = Callable[[Coroutine[Any, Any, Any]], None]


def _default_runner(coro: Coroutine[Any, Any, Any]) -> None:
    """Schedule/run the dispatch coroutine from the sync seam, best-effort.

    If a loop is already running (the server's async turn path) the coroutine is
    scheduled fire-and-forget so the turn never blocks on FCM IO. Otherwise (sync
    callers / tests without an injected runner) it is run to completion via
    :func:`asyncio.run`. Any failure is left to the caller's ``try`` in
    :func:`make_conflict_push_enqueuer`.
    """
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        loop = None
    if loop is not None and loop.is_running():
        loop.create_task(coro)
    else:
        asyncio.run(coro)


def make_conflict_push_enqueuer(
    dispatcher: PushDispatcher,
    *,
    runner: Optional[ConflictPushRunner] = None,
) -> Callable[[ConflictInfo], None]:
    """Build the concrete ``enqueue_conflict_push`` seam for ``sandbox_push``.

    Returns a SYNC ``Callable[[ConflictInfo], None]`` (matching
    ``sandbox_push.ConflictPushEnqueuer``) that shapes + dispatches the
    ``git_conflict`` push via ``dispatcher``. Best-effort + total: any fault
    (dispatch error, no event loop, bad payload) is swallowed with a logged
    warning so a notification failure can never abort the agent turn (PRD §4).
    """
    run = runner or _default_runner

    def _enqueue(conflict: ConflictInfo) -> None:
        coro = dispatch_conflict_push(dispatcher, conflict)
        try:
            run(coro)
        except Exception:  # noqa: BLE001 — a push fault must never block the turn
            logger.warning(
                "conflict_push: git_conflict dispatch failed — suppressed",
                exc_info=True,
            )
            # Avoid an "un-awaited coroutine" warning if the runner raised
            # before consuming it.
            coro.close()

    return _enqueue


__all__ = [
    "GIT_CONFLICT_KIND",
    "CONFLICT_DATA_KEY_FILES",
    "CONFLICT_DATA_KEY_REPO",
    "CONFLICT_DATA_KEY_BRANCH",
    "CONFLICT_DATA_KEY_REMOTE",
    "build_conflict_push_data",
    "build_conflict_copy",
    "dispatch_conflict_push",
    "make_conflict_push_enqueuer",
    "ConflictPushRunner",
]
