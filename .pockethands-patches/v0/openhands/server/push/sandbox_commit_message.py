"""Server-side commit-message generation for sandbox auto-push (PRD §4 / §2.3).
Task T-P2.

This is the server (P2) mirror of the CLI's ``commit_message.ts`` ``composeCommitMessage``
(T-C2). When a phone-app-driven sandbox turn completes, :func:`sandbox_push.maybe_auto_push`
needs a commit message for the staged diff. T-P1 wired in the deterministic
fallback (:func:`sandbox_push.build_deterministic_message`) via the injectable
``CommitComposer`` seam; T-P2 layers the **AI summariser** on top of that seam,
driven by the user's **active LLM profile** (already loaded for the conversation
— the user is already paying for that model, so it is "free", PRD §0.4/§4).

Design — same contract as the CLI path (PRD §0.4 "the push must NEVER block or
fail because the AI summary was unavailable"):

* The LLM is reached through an injected :data:`LLMSummariser` seam — a plain
  ``Callable[[str], str]`` that takes the full prompt and returns the model's
  raw completion. The real wiring adapts the conversation's active LLM profile
  to this shape; tests inject a STUBBED client (PRD §9) so this module imports
  and runs with zero model/SQLAlchemy/network dependencies.
* :func:`build_llm_composer` returns a :data:`sandbox_push.CommitComposer` that,
  when invoked inside the git flow, fetches the staged diff via the SAME injected
  :data:`sandbox_push.GitRunner`, prompts the LLM (under an 8s hard cap), sanitises
  the output, and returns ``(message, "ai")`` — falling back to the deterministic
  message and ``(message, "deterministic")`` on EVERY failure mode (mode opt-out,
  empty/garbage output, exception, timeout). It never raises.

Per-user isolation (PRD §0.4/AC-6) is inherited from the caller: the git runner
is bound to the user's sandbox ``work_dir`` and the LLM client is the user's own
profile — this module introduces no cross-user surface.
"""

from __future__ import annotations

import concurrent.futures
import logging
import re
from typing import Any, Callable, Optional, Sequence

from .sandbox_push import (
    CommitComposer,
    FileStat,
    GitRunner,
    build_deterministic_message,
)

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# The LLM seam (stubbed in tests; real wiring adapts the active LLM profile)
# --------------------------------------------------------------------------

# Given the full prompt text, return the model's RAW completion (un-sanitised).
# The server P2 mirror of the CLI's ``SummariserRunner`` — but instead of a
# subprocess it wraps the user's already-loaded active LLM profile (PRD §4).
# Injected/stubbed in tests so this module needs no model client to import.
LLMSummariser = Callable[[str], str]


# Hard cap (seconds) on the WHOLE AI attempt — PRD §2.3 "8s hard cap total".
AI_TIMEOUT_SECONDS = 8.0

# Default byte cap on the diff handed to the LLM (PRD §2.3/§3.4 ``max_diff_bytes``).
DEFAULT_MAX_DIFF_BYTES = 61440

# Max subject-line length the sanitiser clamps AI output to (PRD §2.3: ≤ 72).
SUBJECT_MAX = 72

# Fixed prompt prefix — byte-identical to ``commit_message.ts`` ``COMMIT_PROMPT``
# for cross-surface parity (PRD §2.3 / §3.4 "ONE source of truth").
COMMIT_PROMPT = (
    "Write a concise git commit message (imperative subject ≤ 72 chars, optional "
    "1–3 line body) describing these staged changes. Output ONLY the message."
)


# --------------------------------------------------------------------------
# Sanitiser / truncation / prompt builder (Python mirror of T-C2)
# --------------------------------------------------------------------------

_FENCE_RE = re.compile(r"^\s*```")

# Strip ONE leading conversational preamble off the subject — whether on its own
# line ("Here is the commit message:") or inline ("Sure! feat: …"). Mirrors the
# CLI ``PREAMBLE_PREFIX_RE``.
_PREAMBLE_PREFIX_RE = re.compile(
    r"^\s*(?:here(?:'s| is)\b[^\n:]*:\s*|sure[,!.:]+\s*|certainly[,!.:]*\s*|"
    r"of course[,!.:]*\s*|okay[,!.:]+\s*|commit message:\s*)",
    re.IGNORECASE,
)


def sanitise_ai_message(raw: str) -> str:
    """Sanitise raw LLM output into a usable commit message (PRD §2.3):

    * normalise newlines, strip surrounding whitespace;
    * drop ``\\`\\`\\``` code-fence marker lines wherever they appear;
    * drop ONE leading "Here is…"/"Sure,…"/"Commit message:" preamble;
    * clamp the subject (first line) to :data:`SUBJECT_MAX` chars.

    Returns ``""`` for empty/garbage input so the caller uses the deterministic
    path. Pure mirror of ``commit_message.ts`` ``sanitiseAiMessage``.
    """
    if not raw:
        return ""
    text = raw.replace("\r\n", "\n").strip()
    if text == "":
        return ""

    # Drop any code-fence marker lines (handles ```lang … ``` wrapping robustly).
    text = "\n".join(
        line for line in text.split("\n") if not _FENCE_RE.match(line)
    ).strip()

    lines = text.split("\n")
    while lines and lines[0].strip() == "":
        lines.pop(0)
    if not lines:
        return ""

    lines[0] = _PREAMBLE_PREFIX_RE.sub("", lines[0])
    while lines and lines[0].strip() == "":
        lines.pop(0)
    if not lines:
        return ""

    lines[0] = lines[0].strip()
    if len(lines[0]) > SUBJECT_MAX:
        lines[0] = lines[0][:SUBJECT_MAX].rstrip()

    return "\n".join(lines).strip()


def truncate_diff(diff: str, max_bytes: int) -> str:
    """Truncate ``diff`` to at most ``max_bytes`` UTF-8 bytes, appending a clear
    marker when cut. Best-effort (a multibyte char on the boundary may be
    dropped) — fine for a prompt hint. Mirrors ``commit_message.ts`` ``truncateDiff``."""
    buf = diff.encode("utf-8")
    if len(buf) <= max_bytes:
        return diff
    head = buf[:max_bytes].decode("utf-8", errors="ignore")
    return f"{head}\n…[diff truncated at {max_bytes} bytes]"


def build_prompt(diff: str, stat_summary: str) -> str:
    """Build the LLM stdin: the fixed prompt prefix, then the stat summary +
    diff. Mirrors ``commit_message.ts`` ``buildSummariserInput``."""
    stat = stat_summary.strip()
    stat_block = "" if stat == "" else f"\n\n{stat}"
    return f"{COMMIT_PROMPT}{stat_block}\n\n{diff}"


# --------------------------------------------------------------------------
# AI summary attempt (with the 8s hard cap) → sanitised message or None
# --------------------------------------------------------------------------


def _summarise_with_cap(
    summarise: LLMSummariser, prompt: str, timeout_s: Optional[float]
) -> str:
    """Call ``summarise(prompt)`` under a hard timeout. ``timeout_s`` of ``None``
    or ``<= 0`` runs inline (no thread) — used by tests for the deterministic-timing
    happy path. Otherwise the call runs on a worker thread and ``.result(timeout)``
    raises :class:`concurrent.futures.TimeoutError` past the cap.

    The executor is shut down with ``wait=False`` so an over-budget LLM call never
    blocks the caller — the orphaned thread is abandoned (the real LLM client has
    its own transport timeout), honouring PRD §0.5 "Never block the agent"."""
    if timeout_s is None or timeout_s <= 0:
        return summarise(prompt)
    executor = concurrent.futures.ThreadPoolExecutor(max_workers=1)
    try:
        future = executor.submit(summarise, prompt)
        return future.result(timeout=timeout_s)
    finally:
        executor.shutdown(wait=False)


def try_ai_summary(
    *,
    summarise: LLMSummariser,
    diff: str,
    stat_summary: str = "",
    max_diff_bytes: int = DEFAULT_MAX_DIFF_BYTES,
    timeout_s: Optional[float] = AI_TIMEOUT_SECONDS,
) -> Optional[str]:
    """Attempt the active-LLM-profile summary. Returns the sanitised message on
    success, or ``None`` for ANY non-success (LLM raised, timed out, or returned
    empty/garbage). Never raises — mirrors ``commit_message.ts`` ``tryAiSummary``."""
    prompt = build_prompt(truncate_diff(diff, max_diff_bytes), stat_summary)
    try:
        raw = _summarise_with_cap(summarise, prompt, timeout_s)
    except Exception:  # noqa: BLE001 — every failure degrades to the fallback
        logger.debug(
            "sandbox commit-message: LLM summariser failed; using fallback",
            exc_info=True,
        )
        return None
    cleaned = sanitise_ai_message(raw or "")
    return cleaned or None


# --------------------------------------------------------------------------
# The composer factory — plugs into sandbox_push's CommitComposer seam
# --------------------------------------------------------------------------


def build_llm_composer(
    summarise: LLMSummariser,
    git: GitRunner,
    *,
    settings: Optional[dict[str, Any]] = None,
    timeout_s: Optional[float] = AI_TIMEOUT_SECONDS,
) -> CommitComposer:
    """Return a :data:`sandbox_push.CommitComposer` that summarises the staged
    sandbox diff via the user's active LLM profile, with the deterministic
    message as the guaranteed fallback (PRD §4/§2.3).

    The returned closure honours ``settings.commit_message``:

    * ``mode == "deterministic"`` → skip the LLM entirely (user opted out);
    * ``mode`` ``"auto"`` / ``"ai"`` (default ``"auto"``) → try the LLM, then
      fall back on any failure;
    * ``max_diff_bytes`` caps the diff handed to the model.

    The closure fetches the diff through the SAME injected ``git`` runner used by
    the flow, so it reads exactly what was staged in the user's sandbox ``work_dir``
    (per-user isolation, AC-6). It returns ``(message, "ai"|"deterministic")`` to
    match the seam and never raises."""
    commit_message = (settings or {}).get("commit_message") or {}
    mode = commit_message.get("mode") or "auto"
    max_diff_bytes = commit_message.get("max_diff_bytes") or DEFAULT_MAX_DIFF_BYTES

    def _compose(
        files: Sequence[FileStat], branch: str, source: str
    ) -> tuple[str, str]:
        fallback = build_deterministic_message(files, branch, source)
        if mode == "deterministic":
            return fallback, "deterministic"
        diff = git(["diff", "--staged"]).stdout
        stat_summary = git(["diff", "--staged", "--stat"]).stdout
        ai = try_ai_summary(
            summarise=summarise,
            diff=diff,
            stat_summary=stat_summary,
            max_diff_bytes=max_diff_bytes,
            timeout_s=timeout_s,
        )
        if ai:
            return ai, "ai"
        return fallback, "deterministic"

    return _compose


__all__ = [
    "LLMSummariser",
    "AI_TIMEOUT_SECONDS",
    "DEFAULT_MAX_DIFF_BYTES",
    "SUBJECT_MAX",
    "COMMIT_PROMPT",
    "sanitise_ai_message",
    "truncate_diff",
    "build_prompt",
    "try_ai_summary",
    "build_llm_composer",
]
