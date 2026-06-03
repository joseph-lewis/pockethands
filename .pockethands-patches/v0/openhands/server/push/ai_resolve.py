"""AI-Solve — the reasoned, no-loss git-conflict resolver (PRD §5).

PRD: ``.ralph/prd.md`` (GoCode Notify Pull-Before-Push + AI-Solve) §5 — the
headline. When the sandbox auto-push aborts on a real rebase conflict (§3 step
3b), the user is deep-linked into the exact chat (§4/§6) and can tap **AI-Solve**.
This module is the server-side flow that backs that button
(``POST /api/v1/git/ai-resolve-conflict`` — wired in :mod:`conflict_routes`).

The §5.2 flow, run inside the conversation's existing sandbox working copy:

1. Set the conflict record to ``resolving`` + push a "AI is resolving…" event so
   the user sees activity.
2. **Re-create the conflict deterministically** so the AI has real conflict
   markers to reason over: ``git fetch <remote> <branch>`` then
   ``git merge <remote>/<branch>`` (NOT rebase — a merge leaves
   ``<<<<<<< / ======= / >>>>>>>`` markers in the working tree). If the merge is
   clean (race: remote settled) → push + status ``resolved``. Done, no AI turn.
3. **Build the AI turn**: inject the verbatim §5.2 resolution instruction into
   the conversation (a user-turn with ``run:true``) and watch the event stream
   for a terminal marker (the Autopilot marker-watching pattern).
4. Branch on the terminal marker:
   * ``GIT_AI_RESOLVE_OK`` → the AI resolved + committed → SAFE push (``git push``,
     FF, **never** ``--force``). Success → status ``resolved`` + success event.
     Push failure → status ``open`` again + error event (never force, do NOT
     abort — the AI's committed resolution must not be discarded).
   * ``GIT_AI_RESOLVE_QUESTION`` → the AI asked the user a question (surfaced in
     the normal chat flow). Leave status ``resolving``; do NOT push, do NOT abort
     — the merge stays in progress so the same turn can continue once answered.
   * No marker (idle/total timeout or the AI gave up) → ``git merge --abort``
     (restore the tree byte-for-byte), status ``open``, error event. Nothing
     pushed, nothing lost.
5. **Abort safety:** any failure/timeout aborts the merge; we only ever push a
   confidently-resolved, committed tree, and only by a plain FF push.

Safety invariants (PRD §5.3 / AC-6), enforced HERE and asserted by the tests:
* **No silent strategy resolution** — we never pass ``-X ours/theirs``; the AI
  reasons per-hunk.
* **Always reversible until push** — ``git merge --abort`` on any non-OK outcome
  restores the pre-merge tree; the remote is only updated by a plain FF push.
* **Never force-push** — the only push this module issues is ``git push <remote>
  <branch>`` with no ``--force``/``--force-with-lease``.

Like the rest of this overlay the flow is driven through INJECTED seams (a
:data:`~openhands.server.push.sandbox_push.GitRunner` for git, a
:data:`ConversationRunner` for the AI turn, a :data:`StatusSetter` for the §4
record lifecycle, and a :data:`Notifier` for the chat event / push) so it is
unit-testable with a fake git + a stubbed conversation runner and zero real
subprocesses or LLM calls. It NEVER raises into the caller — every path returns
a :class:`ResolveResult`, and an unexpected error aborts any in-progress merge.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from typing import Callable, Optional, Sequence

from .sandbox_push import GitRunner, make_git_runner, parse_conflict_files

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Terminal markers (PRD §5.2 step 3/4 — reused from the Autopilot runner's
# marker-watching pattern in ``ralph_runner_openhands.sh``).
# --------------------------------------------------------------------------

GIT_AI_RESOLVE_OK = "GIT_AI_RESOLVE_OK"
GIT_AI_RESOLVE_QUESTION = "GIT_AI_RESOLVE_QUESTION"


# Status the flow drives the §4 conflict record through (a subset of
# ``models.CONFLICT_STATUSES`` — AI-Solve never sets ``acknowledged``, which is
# the user's manual-resolve opt-out).
RESOLVE_STATUS_RESOLVING = "resolving"
RESOLVE_STATUS_RESOLVED = "resolved"
RESOLVE_STATUS_OPEN = "open"


# Outcome literals of :func:`ai_resolve_conflict` (``ResolveResult.outcome``):
#   "resolved"   merge (clean race OR AI-resolved) committed + FF-pushed
#   "resolving"  the AI asked a question; merge left in progress, awaiting user
#   "open"       aborted/failed — tree restored (if a merge had started),
#                NOTHING pushed; the user resolves manually or retries AI-Solve


# --------------------------------------------------------------------------
# Seams (injected with fakes/stubs in tests)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class ResolveTurnRequest:
    """What :func:`ai_resolve_conflict` hands the conversation runner (PRD §5.2
    step 3): the conversation to drive, the verbatim resolution instruction to
    inject as a user-turn, and the conflicting files (for context/logging)."""

    conversation_id: str
    instruction: str
    conflicting_files: tuple[str, ...]


@dataclass(frozen=True)
class ResolveTurnResult:
    """What the conversation runner returns after watching the event stream.

    :attr:`marker` is the terminal marker observed (:data:`GIT_AI_RESOLVE_OK` or
    :data:`GIT_AI_RESOLVE_QUESTION`), or ``None`` when the turn hit the
    idle/total timeout or the AI gave up WITHOUT ending on a marker (→ the core
    flow aborts the merge). The runner owns the timeout — the core flow stays
    synchronous + deterministic so it is trivially unit-testable.
    """

    marker: Optional[str]
    detail: str = ""


# Drives the AI turn for one AI-Solve request: injects the resolution
# instruction (a ``send-message`` with ``run:true``) and watches the event
# stream for the terminal marker. Stubbed in tests.
ConversationRunner = Callable[[ResolveTurnRequest], ResolveTurnResult]


@dataclass(frozen=True)
class ResolveNotice:
    """One status notification / chat event emitted during the flow (PRD §5.2).

    :attr:`kind` is ``"event"`` (an in-chat activity line), ``"success"`` (the
    resolved-and-pushed notification), or ``"error"`` (the couldn't-resolve /
    push-failed notification). :attr:`status` is the conflict-record status the
    notice corresponds to; :attr:`message` is the human-facing copy.
    """

    kind: str
    status: str
    message: str


# Persist a §4 status transition on the conflict record (best-effort).
StatusSetter = Callable[[str], None]
# Emit a status notification / chat event (best-effort; real chat-event + FCM
# wiring is the route's concern, this module only decides WHAT to say + WHEN).
Notifier = Callable[[ResolveNotice], None]


@dataclass(frozen=True)
class ResolveResult:
    """Structured result of one AI-Solve attempt. Always returned (the flow never
    raises) so the route can map it to a response and the caller treats every
    path as handled."""

    outcome: str
    pushed: bool
    aborted: bool
    branch: str
    remote: str
    marker: Optional[str] = None
    detail: str = ""
    conflicting_files: tuple[str, ...] = ()


# --------------------------------------------------------------------------
# The resolution instruction (PRD §5.2 step 3 — VERBATIM, with the markers)
# --------------------------------------------------------------------------


def build_resolution_instruction(conflicting_files: Sequence[str]) -> str:
    """Return the §5.2 step-3 instruction injected as the AI's user-turn.

    Templates the conflicting-file list into the PRD's exact wording: resolve
    EVERY marker preserving BOTH sides with NO CODE LOSS, prefer a union, and —
    critically — STOP and ask via ``ask_user_question`` on a genuine either/or or
    when not confident (the §5.3 confidence escape hatch, the 10% case). It must
    end on :data:`GIT_AI_RESOLVE_OK` (resolved + committed) or
    :data:`GIT_AI_RESOLVE_QUESTION` (needs the user).
    """
    files = ", ".join(conflicting_files) if conflicting_files else "the merged files"
    return (
        f"The repo is mid-merge with conflicts in: {files}. Resolve EVERY conflict "
        "marker so the result preserves BOTH sides' intent with NO CODE LOSS. Do not "
        "delete anyone's work to make the conflict go away. Prefer a union that keeps "
        "both behaviours when they don't truly contradict. If a conflict is a genuine "
        "either/or decision, or you are NOT confident you can resolve it without losing "
        "intended behaviour, STOP and ask the user a specific question via the "
        "`ask_user_question` tool — do not guess. When (and only when) all markers are "
        "resolved and you're confident, run the verification (build/test if cheap), "
        "`git add -A`, commit with a clear merge message, and end with the marker "
        f"`{GIT_AI_RESOLVE_OK}`. If you need the user, end with `{GIT_AI_RESOLVE_QUESTION}`."
    )


# --------------------------------------------------------------------------
# The §5.2 flow
# --------------------------------------------------------------------------


def ai_resolve_conflict(
    *,
    conversation_id: str,
    user_id: str,
    branch: str,
    remote: str,
    work_dir: str,
    run_turn: ConversationRunner,
    git: Optional[GitRunner] = None,
    set_status: Optional[StatusSetter] = None,
    notify: Optional[Notifier] = None,
    conflicting_files: Optional[Sequence[str]] = None,
) -> ResolveResult:
    """Run the §5.2 AI-Solve flow. Best-effort + total: it NEVER raises — every
    path returns a :class:`ResolveResult`, and an unexpected error aborts any
    in-progress merge so the tree is never left half-merged (PRD §5.3 / R1).

    ``run_turn`` drives the AI turn (the conversation runner); ``git`` runs in
    ``work_dir`` (defaults to a real subprocess runner); ``set_status`` persists
    the §4 record transition; ``notify`` emits the chat event / push. The status
    + notify seams are best-effort — a fault in either is swallowed so it can
    never abort the resolution. ``user_id`` is carried for the seams' per-user
    isolation; it is never used to mutate git state.
    """
    git = git or make_git_runner(work_dir)

    def set_status_safe(status: str) -> None:
        if set_status is None:
            return
        try:
            set_status(status)
        except Exception:  # noqa: BLE001 — a persistence fault must not block resolve
            logger.warning(
                "ai_resolve: set_status(%s) seam raised — suppressed", status,
                exc_info=True,
            )

    def emit(kind: str, status: str, message: str) -> None:
        if notify is None:
            return
        try:
            notify(ResolveNotice(kind=kind, status=status, message=message))
        except Exception:  # noqa: BLE001 — a notify fault must not block resolve
            logger.warning("ai_resolve: notify seam raised — suppressed", exc_info=True)

    merge_started = False
    try:
        # ── Step 1: status resolving + "AI is resolving…" chat event. ──
        set_status_safe(RESOLVE_STATUS_RESOLVING)
        emit("event", RESOLVE_STATUS_RESOLVING, "AI is resolving the conflict…")

        # ── Step 2: re-create the conflict deterministically. ──
        fetched = git(["fetch", remote, branch])
        if fetched.code != 0:
            # No remote state learned → nothing merged yet → nothing to abort.
            set_status_safe(RESOLVE_STATUS_OPEN)
            emit(
                "error", RESOLVE_STATUS_OPEN,
                "AI couldn't fetch the remote — needs manual merge.",
            )
            return ResolveResult(
                outcome="open", pushed=False, aborted=False,
                branch=branch, remote=remote,
                detail=f"fetch failed: {fetched.stderr.strip() or fetched.code}",
            )

        # `git merge` (NOT rebase): a clean merge auto-commits; a conflicting
        # merge leaves markers in the working tree for the AI to resolve.
        merged = git(["merge", f"{remote}/{branch}"])
        merge_started = True
        if merged.code == 0:
            # Clean merge (race: remote settled). The merge already committed —
            # FF-push it. NEVER --force.
            pushed = git(["push", remote, branch])
            if pushed.code != 0:
                set_status_safe(RESOLVE_STATUS_OPEN)
                emit(
                    "error", RESOLVE_STATUS_OPEN,
                    "Merge was clean but the push failed — needs retry.",
                )
                return ResolveResult(
                    outcome="open", pushed=False, aborted=False,
                    branch=branch, remote=remote,
                    detail="clean merge; push failed",
                )
            set_status_safe(RESOLVE_STATUS_RESOLVED)
            emit(
                "success", RESOLVE_STATUS_RESOLVED,
                f"AI resolved the conflict and pushed to {branch}",
            )
            return ResolveResult(
                outcome="resolved", pushed=True, aborted=False,
                branch=branch, remote=remote,
                detail="clean merge race; pushed",
            )

        # ── Step 3: real conflicts → collect markers, instruct the AI, run it. ──
        conflicts = list(
            conflicting_files
            if conflicting_files is not None
            else parse_conflict_files(
                git(["diff", "--name-only", "--diff-filter=U"]).stdout
            )
        )
        instruction = build_resolution_instruction(conflicts)
        turn = run_turn(
            ResolveTurnRequest(
                conversation_id=conversation_id,
                instruction=instruction,
                conflicting_files=tuple(conflicts),
            )
        )

        # ── Step 4: branch on the terminal marker. ──
        if turn.marker == GIT_AI_RESOLVE_OK:
            # The AI resolved + committed → SAFE push (FF; NEVER --force).
            pushed = git(["push", remote, branch])
            if pushed.code != 0:
                # Push failed (e.g. remote moved again). Do NOT force and do NOT
                # abort — the AI's committed resolution stays so the user can
                # retry. Re-open the record (PRD §5.2 step 4).
                set_status_safe(RESOLVE_STATUS_OPEN)
                emit(
                    "error", RESOLVE_STATUS_OPEN,
                    "AI resolved but the push failed — needs retry.",
                )
                return ResolveResult(
                    outcome="open", pushed=False, aborted=False,
                    branch=branch, remote=remote, marker=GIT_AI_RESOLVE_OK,
                    detail="push failed after OK",
                    conflicting_files=tuple(conflicts),
                )
            set_status_safe(RESOLVE_STATUS_RESOLVED)
            emit(
                "success", RESOLVE_STATUS_RESOLVED,
                f"AI resolved the conflict and pushed to {branch}",
            )
            return ResolveResult(
                outcome="resolved", pushed=True, aborted=False,
                branch=branch, remote=remote, marker=GIT_AI_RESOLVE_OK,
                detail="AI resolved + pushed",
                conflicting_files=tuple(conflicts),
            )

        if turn.marker == GIT_AI_RESOLVE_QUESTION:
            # The AI asked the user (surfaced in the normal chat question flow).
            # Leave status ``resolving`` + the merge in progress so the same turn
            # can continue once answered. Do NOT push, do NOT abort.
            emit(
                "event", RESOLVE_STATUS_RESOLVING,
                "AI needs your input to resolve the conflict.",
            )
            return ResolveResult(
                outcome="resolving", pushed=False, aborted=False,
                branch=branch, remote=remote, marker=GIT_AI_RESOLVE_QUESTION,
                detail="AI asked a question; awaiting user",
                conflicting_files=tuple(conflicts),
            )

        # No terminal marker → idle/total timeout or the AI gave up. ABORT:
        # restore the pre-merge tree byte-for-byte, push NOTHING.
        git(["merge", "--abort"])
        set_status_safe(RESOLVE_STATUS_OPEN)
        emit(
            "error", RESOLVE_STATUS_OPEN,
            "AI couldn't resolve safely — needs manual merge.",
        )
        return ResolveResult(
            outcome="open", pushed=False, aborted=True,
            branch=branch, remote=remote, marker=None,
            detail=turn.detail or "timeout/give-up; merge aborted",
            conflicting_files=tuple(conflicts),
        )
    except Exception as exc:  # noqa: BLE001 — never leave a half-merged repo
        if merge_started:
            try:
                git(["merge", "--abort"])
            except Exception:  # noqa: BLE001 — best-effort restore
                logger.warning(
                    "ai_resolve: merge --abort during error recovery raised",
                    exc_info=True,
                )
        set_status_safe(RESOLVE_STATUS_OPEN)
        emit(
            "error", RESOLVE_STATUS_OPEN,
            "AI-Solve hit an unexpected error — needs manual merge.",
        )
        logger.warning("ai_resolve: ai_resolve_conflict raised — suppressed: %s", exc, exc_info=True)
        return ResolveResult(
            outcome="open", pushed=False, aborted=merge_started,
            branch=branch, remote=remote, marker=None,
            detail=f"error: {exc}",
        )


__all__ = [
    "GIT_AI_RESOLVE_OK",
    "GIT_AI_RESOLVE_QUESTION",
    "RESOLVE_STATUS_RESOLVING",
    "RESOLVE_STATUS_RESOLVED",
    "RESOLVE_STATUS_OPEN",
    "ResolveTurnRequest",
    "ResolveTurnResult",
    "ConversationRunner",
    "ResolveNotice",
    "StatusSetter",
    "Notifier",
    "ResolveResult",
    "build_resolution_instruction",
    "ai_resolve_conflict",
]
