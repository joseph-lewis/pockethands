"""FastAPI router for the server-side Ralph autonomous-loop API (T-RP-J6).

PocketHands Phase J — exposes the eleven `/api/v1/ralph/...` endpoints from
PRD §5.2 that the Flutter client (`lib/services/ralph_api.dart`) and the Ralph
microagents drive:

  6 core
    POST /api/v1/ralph/start      — init + spawn a loop
    GET  /api/v1/ralph/status     — cheap JSON poll (dashboard tile)
    GET  /api/v1/ralph/progress   — rich morning-after report
    GET  /api/v1/ralph/stream     — continuous SSE of the live tmux pane
    POST /api/v1/ralph/stop       — graceful (STOP sentinel) or forceful stop
    POST /api/v1/ralph/answer     — resolve a paused oracle question

  + synthesize / PRD (PRD §6 Phase 3)
    POST /api/v1/ralph/synthesize — message → checkbox PRD + auto-start a loop
    GET  /api/v1/ralph/prd        — fetch the persisted PRD for "View PRD"

  5 queue
    GET  /api/v1/ralph/queue        — list pending PRDs
    POST /api/v1/ralph/queue/add    — enqueue a PRD (base64)
    POST /api/v1/ralph/queue/remove — drop one entry by position or id
    POST /api/v1/ralph/queue/clear  — empty the queue
    POST /api/v1/ralph/queue/reorder — reorder pending entries (active pinned)
    GET  /api/v1/ralph/review       — list archives, or report on one

The router is a thin adapter: `start`/`status`/`progress`/`stream`/`stop`
delegate to a single `RalphSupervisor` instance (one server process owns it,
hence the in-process call rather than the Unix socket — the socket is for
out-of-process clients; streaming is "proxied directly by the router" per the
supervisor module docstring). `answer` and the queue ops are plain file I/O on
the project's `.ralph/` dir, mirroring the Mac `ralph_queue.sh` semantics 1:1
(PRD §5.2.1) — no logic is reimplemented that the bash already owns.

Auth: every endpoint requires a valid `UserAuth` identity (same convention as
the knowledge-health / mcp-catalog admin endpoints — `get_user_auth(request)`,
not `UserAuth.get_instance(...)`). The fine-grained `ralph:*` GitHub-OAuth
allow-list (PRD §5.3) is wired by T-RP-J10 into `_require_permission`; J6
ships the endpoint surface with the seam in place.
"""
from __future__ import annotations

import asyncio
import base64
import binascii
import contextlib
import json
import logging
import os
import re
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, AsyncIterator, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.auth.permissions import require_ralph_permission
from openhands.server.questions.fallback_parser import (
    FallbackQuestionParseError,
    parse_fallback_question,
)
from openhands.server.questions.models import QuestionRound
from openhands.server.routes.ralph_synthesis import (
    build_fallback_prd,
    classify_task_route,
    synthesize_prd_markdown,
)
from openhands.server.services.ralph_supervisor import (
    LoopConflictError,
    ProjectNotFoundError,
    RalphSupervisor,
    StreamBusyError,
    SupervisorError,
)

logger = logging.getLogger(__name__)

ralph_router = APIRouter(prefix='/api/v1/ralph', tags=['ralph'])

#: Seconds of stream idleness after which a `heartbeat` SSE frame is emitted —
#: keeps load balancers / Cloudflare / Caddy from reaping the connection
#: (PRD §5.2 `GET /ralph/stream`).
SSE_HEARTBEAT_SEC = 30.0

#: Matches an unchecked tracker checkbox, e.g. `- [ ] T1 — do a thing`.
_CHECKBOX_RE = re.compile(r'(?m)^[ \t]*[-*][ \t]+\[ \]')

#: First markdown H1, used as a PRD's display title / slug source.
_H1_RE = re.compile(r'(?m)^#[ \t]+(.+?)[ \t]*$')


# --------------------------------------------------------------------------
# Supervisor wiring
# --------------------------------------------------------------------------

_supervisor: Optional[RalphSupervisor] = None


def configure_supervisor(supervisor: RalphSupervisor) -> None:
    """Install the process-wide `RalphSupervisor` (called once from `app.py`)."""
    global _supervisor
    _supervisor = supervisor


def get_supervisor() -> RalphSupervisor:
    """FastAPI dependency yielding the configured supervisor.

    Tests override this via `app.dependency_overrides`; production wires it
    once through `configure_supervisor`.
    """
    if _supervisor is None:  # pragma: no cover - guarded by configure_supervisor
        raise HTTPException(503, 'Ralph supervisor is not configured')
    return _supervisor


# --------------------------------------------------------------------------
# Auth
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


async def _require_permission(request: Request, permission: str) -> str:
    """Authorise the caller for `permission` (one of the PRD §5.3 `ralph:*`).

    Resolves the caller's identity, then gates it on the `ralph:*`
    GitHub-OAuth allow-list owned by `openhands.server.auth.permissions`
    (T-RP-J10): a missing identity is a 401, an authenticated identity that is
    not on the allow-list is a 403 naming the missing permission.
    """
    user_id = await _require_user_id(request)
    require_ralph_permission(user_id, permission)
    return user_id


def _inbound_bearer_jwt(request: Request) -> Optional[str]:
    """Extract the raw bearer JWT from the inbound `Authorization` header.

    POCKETHANDS_RALPH_MULTI_MODEL_RUNNER §7.3 / Q2: v1 reuses the user's inbound
    30-day JWT as the openhands-conversation runner's credential (`RALPH_OH_JWT`)
    rather than minting a scoped token. The token is passed straight through to
    the supervisor's `start_loop(oh_jwt=...)` and from there into the spawned
    loop's environment — never persisted, never logged.
    """
    auth = request.headers.get('authorization') or request.headers.get(
        'Authorization'
    )
    if not auth:
        return None
    parts = auth.split(None, 1)
    if len(parts) == 2 and parts[0].lower() == 'bearer' and parts[1].strip():
        return parts[1].strip()
    return None


def _default_ralph_runner_profile(user_id: str) -> Optional[str]:
    """Read the user's "Default Ralph Wiggums Loop Model" (their LlmProfile name).

    Delegates to the per-user settings accessor
    (`openhands.app_server.ralph_runner_profile`). Returns `None` (→ the runner
    falls back to the user's active profile) on any read error, so a missing or
    corrupt settings file never blocks loop start.
    """
    try:
        from openhands.app_server.ralph_runner_profile import (
            read_user_default_profile,
        )

        return read_user_default_profile(user_id)
    except Exception as exc:  # pragma: no cover - defensive; never block start
        logger.warning(
            'could not read default_ralph_runner_profile for %s: %s',
            user_id,
            exc,
        )
        return None


#: The per-iter runner kinds a loop may use (mirrors `StartRequest.runner_kind`
#: and `.ralph/config.json` `runner._kind_options`).
_VALID_RUNNER_KINDS = frozenset(
    {'claude-tmux', 'python', 'openhands-conversation'}
)

#: PRD §0.1 default for chat-launched (synthesis) loops.
_DEFAULT_RALPH_RUNNER_KIND = 'openhands-conversation'


def _ralph_mode_default_runner_kind(user_id: str) -> str:
    """Read the per-user ``ralph_mode_default_runner_kind`` setting (PRD §0.1).

    Stored in the SAME per-user ``settings.json`` ``agent_settings`` blob as
    ``default_ralph_runner_profile`` (see ``app_server.ralph_runner_profile``),
    so this reuses that module's path resolution + traversal guard rather than
    re-deriving the per-user path. Returns ``'openhands-conversation'`` (the PRD
    default) whenever the key is unset / blank / unrecognized / unreadable, so a
    missing or corrupt settings file never blocks a chat-launched loop.
    """
    try:
        from openhands.app_server.ralph_runner_profile import (
            _load_settings_file,
            _settings_path,
            _validate_user_id,
        )

        _validate_user_id(user_id)
        settings = _load_settings_file(_settings_path(user_id))
        agent_settings = (
            settings.get('agent_settings') if isinstance(settings, dict) else None
        )
        value = (
            agent_settings.get('ralph_mode_default_runner_kind')
            if isinstance(agent_settings, dict)
            else None
        )
        if isinstance(value, str) and value.strip() in _VALID_RUNNER_KINDS:
            return value.strip()
    except Exception as exc:  # pragma: no cover - defensive; never block start
        logger.warning(
            'could not read ralph_mode_default_runner_kind for %s: %s',
            user_id,
            exc,
        )
    return _DEFAULT_RALPH_RUNNER_KIND


#: §5.2 default for synthesis-time clarifying questions: ask EAGERLY (operator
#: decision, 2026-06-05) — confirm intent whenever genuinely unsure, not only on
#: material ambiguity. The host flag dials this back to material-only.
_DEFAULT_RALPH_ASK_IF_AMBIGUOUS = True


def _ralph_mode_ask_if_ambiguous(user_id: str) -> bool:
    """Read the per-user ``ralph_mode_ask_if_ambiguous`` setting (§5.2).

    Controls the synthesis ask threshold: ``True`` (the default) = ask a
    clarifying question whenever the model is genuinely unsure (eager);
    ``False`` = dial it back to material-only (ask ONLY when the ambiguity
    materially changes what gets built). Stored in the SAME per-user
    ``settings.json`` ``agent_settings`` blob as ``ralph_mode_default_runner_kind``
    (see ``app_server.ralph_runner_profile``), reusing that module's path
    resolution + traversal guard. Returns the eager default whenever the key is
    unset / non-boolean / unreadable, so a missing or corrupt settings file
    never silently disables eager asking.
    """
    try:
        from openhands.app_server.ralph_runner_profile import (
            _load_settings_file,
            _settings_path,
            _validate_user_id,
        )

        _validate_user_id(user_id)
        settings = _load_settings_file(_settings_path(user_id))
        agent_settings = (
            settings.get('agent_settings') if isinstance(settings, dict) else None
        )
        value = (
            agent_settings.get('ralph_mode_ask_if_ambiguous')
            if isinstance(agent_settings, dict)
            else None
        )
        if isinstance(value, bool):
            return value
    except Exception as exc:  # pragma: no cover - defensive; never block start
        logger.warning(
            'could not read ralph_mode_ask_if_ambiguous for %s: %s',
            user_id,
            exc,
        )
    return _DEFAULT_RALPH_ASK_IF_AMBIGUOUS


# --------------------------------------------------------------------------
# Request models
# --------------------------------------------------------------------------


class StartRequest(BaseModel):
    project_id: str
    prd_markdown: str  # base64 of the PRD file
    prd_filename: Optional[str] = None
    branch_suffix: Optional[str] = None
    model_override: Optional[str] = None
    max_iter: Optional[int] = None
    init_args: Optional[list[str]] = None
    hang_overrides: Optional[dict[str, int]] = None
    # POCKETHANDS_RALPH_MULTI_MODEL_RUNNER: per-iter agent kind. None ⇒ the
    # server default (openhands-conversation). Explicit values: claude-tmux |
    # python | openhands-conversation.
    runner_kind: Optional[str] = None


class SynthesizeRequest(BaseModel):
    # POCKETHANDS_RALPH_MODE Phase 3: a plain, possibly-vague request that the
    # synthesis turn converts into a checkbox PRD. `conversation_id` correlates
    # the result back to the originating chat; `selected_repository` (optional)
    # gives the synthesis target context.
    message: str
    conversation_id: str
    selected_repository: Optional[str] = None
    # §5.3 / T6c: is the caller DETACHED (a server-side / backgrounded path that
    # is NOT showing the question card inline)? When True and synthesis raises a
    # clarifying question, the endpoint fires a distinctly-labelled
    # `ralph_synth_question` push so the user learns a "setup question before
    # starting" is waiting. Default False = an interactive app session already
    # rendering the card inline → no push (avoids double-notifying).
    detached: bool = False


class ClassifyRequest(BaseModel):
    # POCKETHANDS_RALPH_MODE §4.1: classify ONE chat message as `agent` (a small
    # task → one normal turn) vs `autopilot` (a big job → an autonomous loop).
    # Mirrors `SynthesizeRequest`'s shape: `conversation_id` correlates the call
    # back to the originating chat, `selected_repository` (optional) gives the
    # classifier target context.
    message: str
    conversation_id: str
    selected_repository: Optional[str] = None


class StopRequest(BaseModel):
    project_id: str
    graceful: bool = True


class AnswerRequest(BaseModel):
    project_id: str
    question_id: str
    answer_markdown: str


class QueueAddRequest(BaseModel):
    project_id: str
    prd_markdown: str  # base64 of the PRD file
    prd_filename: Optional[str] = None
    init_args: Optional[list[str]] = None


class QueueRemoveRequest(BaseModel):
    project_id: str
    target: str  # 1-based position OR full entry id


class QueueReorderRequest(BaseModel):
    project_id: str
    ordered_ids: list[str]  # the new order of the PENDING entry ids


class ProjectRequest(BaseModel):
    project_id: str


class NotifyRequest(BaseModel):
    """Body for ``POST /api/v1/ralph/notify`` (Phase 7).

    ``event`` is one of the canonical ralph push kinds
    (``ralph_question`` / ``ralph_halted`` / ``ralph_completed`` /
    ``ralph_advanced``); ``project_id`` is the loop (== conversation id, §3.1);
    ``detail`` is an optional free-text body override (halt reason / question
    text). ``last_block_reason`` is the optional ``RALPH_BLOCKED:`` marker the
    loop carries from its ``state.json`` (capability-probe PRD §4.3) so a halt
    push / the ``/notify`` response surface the SPECIFIC pause reason. A
    ``user_id`` is NEVER accepted here — the acting identity is the JWT ``sub``
    ONLY (``extra='forbid'`` blocks any smuggled identity field).
    """

    model_config = {'extra': 'forbid'}

    event: str
    project_id: str
    detail: Optional[str] = None
    last_block_reason: Optional[str] = None


# --------------------------------------------------------------------------
# Small helpers
# --------------------------------------------------------------------------


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _utc_compact() -> str:
    return datetime.now(timezone.utc).strftime('%Y%m%d-%H%M%S')


def _read_json(path: Path) -> Optional[dict]:
    try:
        return json.loads(path.read_text(encoding='utf-8'))
    except (FileNotFoundError, NotADirectoryError, json.JSONDecodeError):
        return None


def _decode_prd(b64: str) -> str:
    """Decode a base64 `prd_markdown` field → UTF-8 text (HTTP 422 on garbage)."""
    try:
        raw = base64.b64decode(b64.encode('ascii'), validate=True)
        return raw.decode('utf-8')
    except (binascii.Error, ValueError, UnicodeDecodeError) as exc:
        raise HTTPException(
            422, {'reason': 'invalid_base64', 'detail': f'prd_markdown: {exc}'}
        ) from exc


def _count_checkboxes(markdown: str) -> int:
    return len(_CHECKBOX_RE.findall(markdown))


def _require_checkboxes(markdown: str) -> None:
    if _count_checkboxes(markdown) == 0:
        raise HTTPException(
            422,
            {
                'reason': 'no_tracker_checkboxes',
                'detail': 'PRD has no extractable `- [ ]` checkboxes',
            },
        )


def _first_h1(markdown: str) -> Optional[str]:
    match = _H1_RE.search(markdown)
    return match.group(1).strip() if match else None


#: The deterministic classify reply when the model seam is unavailable / the
#: reply is unparseable (PRD §4.1): a low-confidence `agent` route so the send
#: degrades to a plain agent turn. NEVER a 5xx.
_CLASSIFY_FALLBACK: dict[str, Any] = {
    'route': 'agent',
    'confidence': 0.0,
    'reason': 'classifier unavailable',
    'source': 'fallback',
}

#: The two valid routes the classifier may return; anything else coerces to
#: `agent` (PRD §4.2 "coerce unknown `route` → agent").
_VALID_CLASSIFY_ROUTES = frozenset({'agent', 'autopilot'})

#: Strips a wrapping markdown code fence (``` or ```json … ```) from a model
#: reply so a fenced JSON object still parses (PRD §4.2 "strip code fences").
_CODE_FENCE_RE = re.compile(
    r'\A\s*```(?:json)?\s*(.*?)\s*```\s*\Z', re.DOTALL | re.IGNORECASE
)


def _clamp_confidence(value: Any) -> float:
    """Coerce a model `confidence` to a float in [0, 1] (PRD §4.2 clamp).

    Non-numeric / NaN / infinite values degrade to ``0.0`` so a malformed
    confidence never escapes the [0, 1] contract.
    """
    try:
        conf = float(value)
    except (TypeError, ValueError):
        return 0.0
    if conf != conf or conf in (float('inf'), float('-inf')):  # NaN / inf
        return 0.0
    return max(0.0, min(1.0, conf))


def _parse_classification(raw: Optional[str]) -> Optional[dict]:
    """Defensively parse the classifier model reply into the §4.1 200 shape.

    Strips a wrapping ```json code fence, isolates the first ``{…}`` span if the
    model added prose, ``json.loads`` it, clamps ``confidence`` to [0, 1], and
    coerces an unknown ``route`` to ``agent``. Returns ``None`` on ANY failure
    (empty / non-string input, non-JSON, non-object) so the caller emits the
    deterministic fallback. NEVER raises — classification must never 5xx.
    """
    if not isinstance(raw, str) or not raw.strip():
        return None
    text = raw.strip()
    fence = _CODE_FENCE_RE.match(text)
    if fence:
        text = fence.group(1).strip()
    if not text.startswith('{'):
        start = text.find('{')
        end = text.rfind('}')
        if start == -1 or end <= start:
            return None
        text = text[start : end + 1]
    try:
        obj = json.loads(text)
    except (json.JSONDecodeError, ValueError):
        return None
    if not isinstance(obj, dict):
        return None
    route = obj.get('route')
    if route not in _VALID_CLASSIFY_ROUTES:
        route = 'agent'
    reason = obj.get('reason')
    reason = reason.strip() if isinstance(reason, str) and reason.strip() else ''
    return {
        'route': route,
        'confidence': _clamp_confidence(obj.get('confidence')),
        'reason': reason,
        'source': 'llm',
    }


def _slugify(value: str) -> str:
    """Lowercase, non-alnum → hyphen, trimmed, max 60 chars.

    Matches `ralph_archive_and_advance.sh` / `RalphSupervisor._slug` exactly so
    server- and Mac-side slugs never diverge (PRD §5.2 `/queue/add` step 2).
    """
    slug = re.sub(r'[^a-z0-9]+', '-', value.lower()).strip('-')
    return slug[:60] or 'prd'


def _safe_basename(name: str) -> str:
    """Reduce an arbitrary filename to a safe leaf basename (traversal guard)."""
    leaf = os.path.basename((name or '').strip())
    if leaf in ('', '.', '..'):
        return 'prd.md'
    return leaf


def _workspace(supervisor: RalphSupervisor, project_id: str) -> Path:
    return supervisor.projects_root / project_id / 'workspace'


def _require_workspace(supervisor: RalphSupervisor, project_id: str) -> Path:
    ws = _workspace(supervisor, project_id)
    if not ws.is_dir():
        raise HTTPException(
            404, f'no project workspace for project_id={project_id!r}'
        )
    return ws


def _create_preflight_ralph_dir(
    supervisor: RalphSupervisor, project_id: str
) -> Path:
    """Create the ``.ralph/questions/{pending,answered,resolved}/`` structure.

    Used when the pre-flight sweep raises questions BEFORE a loop has started
    (no workspace exists yet).  Creates the project workspace and ``.ralph/``
    directory so that:
      - Pending question files are discoverable by the ``/answer`` endpoint.
      - Answered questions get persisted to ``answered/`` *before* iter-1
        runs, so the drip-feed elimination works (PRD §2.4).

    Returns the ``.ralph/`` directory path.
    """
    ws = _workspace(supervisor, project_id)
    ws.mkdir(parents=True, exist_ok=True)
    ralph_dir = ws / '.ralph'
    (ralph_dir / 'questions' / 'pending').mkdir(parents=True, exist_ok=True)
    (ralph_dir / 'questions' / 'answered').mkdir(parents=True, exist_ok=True)
    (ralph_dir / 'questions' / 'resolved').mkdir(parents=True, exist_ok=True)
    return ralph_dir


def _write_preflight_pending(
    ralph_dir: Path,
    question_round: QuestionRound,
) -> None:
    """Write pre-flight questions as pending markdown files (PRD §2.4).

    Each question becomes a ``.md`` file under ``questions/pending/`` so the
    existing ``/answer`` endpoint can find it, write the answer to
    ``questions/answered/``, and move it to ``questions/resolved/``.

    The format is the SAME oracle file format the in-loop path reads:
    a markdown file with the question header, prompt, and options, plus
    metadata frontmatter (origin, round_id, conversation_id).
    """
    pending_dir = ralph_dir / 'questions' / 'pending'
    pending_dir.mkdir(parents=True, exist_ok=True)

    for q in question_round.questions:
        # Build options text.
        options_lines: list[str] = []
        for opt in q.options:
            line = f'- `{opt.id}`: {opt.label}'
            if opt.description:
                line += f' — {opt.description}'
            options_lines.append(line)

        options_section = (
            '\n'.join(options_lines) if options_lines else '_No options provided_'
        )

        content = (
            f'# {q.header}\n\n'
            f'{q.prompt}\n\n'
            f'## Options\n\n{options_section}\n\n'
            f'## Additional context\n\n'
            f'- _origin: ralph_preflight_\n'
            f'- _round_id: {question_round.round_id}_\n'
            f'- _conversation_id: {question_round.conversation_id}_\n'
        )
        filename = f'Q-{q.id}.md'
        (pending_dir / filename).write_text(content, encoding='utf-8')


def _record_preflight_oracle(
    user_id: str,
    project_id: str,
    ralph_dir: Path,
    question_id: str,
    answer_markdown: str,
) -> None:
    """Record a resolved pre-flight Q-A pair via the Learned Oracle (PRD §2.4).

    Reads the original pending question file to extract ``question_text`` and
    ``options_presented``, then calls ``oracle_store.append_decision`` and
    ``oracle_calibration.update`` so the Learned Oracle keeps learning from
    upfront answers.

    Best-effort: any failure is logged but does NOT break the answer flow —
    the answer itself is already persisted to ``questions/answered/``.
    """
    qid = _safe_basename(question_id)
    pending_dir = ralph_dir / 'questions' / 'pending'
    resolved_dir = ralph_dir / 'questions' / 'resolved'

    # Find the matching pending question file (the _write_answer helper moves
    # it to resolved/ after writing the answer, so look in both).
    match: Optional[Path] = None
    for parent_dir in (pending_dir, resolved_dir):
        if parent_dir.is_dir():
            for cand in sorted(parent_dir.glob('*.md')):
                stem = cand.stem
                if stem == qid or stem == f'Q-{qid}' or stem.startswith(qid):
                    match = cand
                    break
        if match is not None:
            break

    if match is None:
        logger.warning(
            'oracle record: no pending pre-flight question found for id=%s '
            '(project_id=%s) — skipping oracle record',
            question_id,
            project_id,
        )
        return

    # Extract question text from the markdown file.
    try:
        text = match.read_text(encoding='utf-8')
    except OSError as exc:
        logger.warning(
            'oracle record: could not read question file %s: %s',
            match,
            exc,
        )
        return

    # Parse: first real line after # header is the prompt, then ## Options.
    lines = text.splitlines()
    prompt: str = ''
    options_text: list[str] = []
    in_options = False
    for line in lines:
        if line.startswith('# '):
            continue
        if line.startswith('## Options'):
            in_options = True
            continue
        if line.startswith('## Additional context'):
            in_options = False
            break
        if in_options and line.startswith('- `'):
            options_text.append(line.strip())
        elif not in_options and not line.startswith('##') and line.strip():
            if not prompt:
                prompt = line.strip()

    try:
        from openhands.server.oracle import calibration as oracle_calibration
        from openhands.server.oracle import features as oracle_features
        from openhands.server.oracle import store as oracle_store

        category = oracle_features.classify_category(
            prompt, options_text if options_text else None
        )
        features_block = oracle_features.extract_features(
            prompt, options_text if options_text else None, None, None
        )

        record = {
            'id': f'preflight_{question_id}_{_utc_compact()}',
            'ts': _utcnow_iso(),
            'project_id': project_id,
            'question_text': prompt,
            'category': category,
            'options_presented': options_text,
            'features': features_block,
            'answer': {
                'chosen': answer_markdown.strip()[:200],
                'free_text': answer_markdown.strip(),
            },
            'answered_by': 'human',
            'oracle_predicted': None,
            'oracle_confidence': None,
            'human_overrode': None,
            'embedding_ref': None,
        }
        oracle_store.append_decision(user_id, record)
        oracle_calibration.update(user_id, record, ts=record['ts'])
    except Exception:  # noqa: BLE001 — best-effort; never break the answer flow
        logger.warning(
            'oracle record failed for pre-flight answer (project_id=%s, '
            'question_id=%s); answer is still persisted to answered/',
            project_id,
            question_id,
            exc_info=True,
        )


# --------------------------------------------------------------------------
# Per-project ownership registry (Phase 7 — POST /notify AUTHZ; Sentinel
# f_cf6d3c / f_dcbf9a; iter-081 hardening, Sentinel kigi23as7148ofw824qz79n3)
# --------------------------------------------------------------------------
#
# ``/api/v1/ralph/notify`` fires a user-blocking push (question / halt /
# completion) for a loop. An authenticated caller must NOT be able to spoof a
# push for a project they do not own (cross-user or arbitrary ``project_id``).
# The owning ``user_id`` is the JWT ``sub`` of the loop's ``RALPH_OH_JWT`` — we
# "register the loop to that user in the supervisor" by writing a tiny
# Python-owned ``owner.json`` marker at loop start (``_spawn_loop``). ``/notify``
# reads it back and 403s on any mismatch. The marker stores ONLY the
# already-public ``github:<id>`` sub (the per-user path anchor used everywhere) —
# never the JWT itself, which is never persisted/logged.
#
# HARDENING (iter-081). The authoritative marker now lives in the SUPERVISOR-OWNED
# project dir at ``<projects_root>/<project_id>/owner.json`` — a SIBLING of the
# sandbox-bind-mounted ``workspace/`` dir, NOT inside it. The Ralph loop runs
# inside ``workspace/`` and can freely write under ``workspace/.ralph/``; it
# CANNOT reach this parent path, so a compromised loop can no longer rewrite its
# own owner marker to spoof a cross-user push. (The supervisor is otherwise
# stateless — it rebuilds its loop registry from per-workspace ``state.json`` —
# so a single host-owned marker file per project is the bounded "supervisor-owned
# registry" the FOLLOW-UP asked for, with no new DB/plumbing.) The pre-hardening
# in-workspace marker is still READ as a fallback and migrated up on first read,
# so loops registered before this change (iter-070..iter-080) keep working
# (backfill). Backfilling truly pre-iter-070 loops (which have NO marker at all)
# from the base conversation-store ``created_by_user_id`` is DEFERRED (oracle
# iter-82, 2026-05-31). Resume ONLY once
# ``openhands.app_server.config.get_app_conversation_info_service`` AND
# ``openhands.app_server.services.injector.InjectorState`` are vendored into
# ``.pockethands-patches/v0/openhands/app_server/`` (or ``openhands-ai`` is
# installed on the host) so the route-level injector API is importable +
# testable. Until then the pre-iter-070 markerless cohort 403s fail-closed by
# design — there is NO cross-user leak (Sentinel kigi23as7148ofw824qz79n3 is
# fully closed); worst case is a legitimate owner of a very old loop cannot fire
# pushes until that loop is re-registered. The conversation-store
# ``created_by_user_id`` should be authoritative over both markers when present.


def _supervisor_owner_path(supervisor: RalphSupervisor, project_id: str) -> Path:
    """Authoritative, tamper-resistant owner marker for ``project_id``.

    ``<projects_root>/<project_id>/owner.json`` — a sibling of the bind-mounted
    ``workspace/`` dir, outside the sandbox's reach. This is the location
    ``/notify`` trusts.
    """
    return supervisor.projects_root / project_id / 'owner.json'


def _legacy_owner_marker_path(
    supervisor: RalphSupervisor, project_id: str
) -> Path:
    """Pre-hardening marker location INSIDE the bind-mounted workspace.

    Kept only for read-time backfill/migration of loops registered before the
    iter-081 hardening (iter-070..iter-080 wrote here). Never written anymore.
    """
    return _workspace(supervisor, project_id) / '.ralph' / 'owner.json'


def _register_project_owner(
    supervisor: RalphSupervisor,
    project_id: str,
    user_id: str,
    *,
    origin: Optional[str] = None,
    ide: Optional[str] = None,
) -> None:
    """Best-effort: stamp the loop's owning ``user_id`` into ``owner.json``.

    Called after a successful ``start_loop`` so a later ``/notify`` can prove the
    caller owns the project. Writes the SUPERVISOR-OWNED marker (outside the
    sandbox-writable workspace). Failure to write the marker must NEVER break loop
    start — a missing marker simply means ``/notify`` will fail-closed (403) for
    that project until it is re-registered, which is the safe default.

    ``origin`` / ``ide`` are the Remote Autopilot Launch PRD §3.3 origin-labelling
    fields: an IDE-launched loop stamps ``origin="ide-launch"`` + a sanitized
    ``ide`` label so the app's Active-Runs tile + the completion/halt push can
    badge "Autopilot (from <IDE>)". They are ADDITIVE — written ONLY when present,
    so a JWT-launched loop's marker keeps its original ``{'owner_user_id': ...}``
    shape and every existing reader (``_read_project_owner`` /
    ``_owner_from_marker``) is unaffected. The ``ide`` label is already
    banner-sanitized at the launch request boundary (notify_routes
    ``LaunchRequest._sanitize_ide``); this function persists whatever it is given
    verbatim.
    """
    try:
        marker = _supervisor_owner_path(supervisor, project_id)
        marker.parent.mkdir(parents=True, exist_ok=True)
        payload: dict[str, str] = {'owner_user_id': user_id}
        if origin:
            payload['origin'] = origin
        if ide:
            payload['ide'] = ide
        marker.write_text(
            json.dumps(payload, indent=2) + '\n',
            encoding='utf-8',
        )
    except OSError as exc:  # pragma: no cover - disk failure is non-fatal here
        logger.warning(
            'ralph: could not write owner marker for project_id=%s: %s',
            project_id,
            exc,
        )


def _owner_from_marker(path: Path) -> Optional[str]:
    """Read a single ``owner.json`` marker → owning ``user_id`` or ``None``."""
    data = _read_json(path)
    if not isinstance(data, dict):
        return None
    owner = data.get('owner_user_id')
    return owner if isinstance(owner, str) and owner else None


def _read_project_owner(
    supervisor: RalphSupervisor, project_id: str
) -> Optional[str]:
    """Return the registered owning ``user_id`` for a project, or ``None``.

    Reads the authoritative SUPERVISOR-OWNED marker FIRST. If it is absent (a loop
    registered before the iter-081 hardening, whose only marker is the legacy
    in-workspace ``owner.json``), fall back to that legacy marker AND migrate it up
    to the supervisor-owned location so the next read is authoritative (backfill).
    The in-workspace marker can therefore NEVER override an existing supervisor
    marker — a compromised loop cannot rewrite its own owner once registered.

    ``None`` (no marker anywhere / unreadable / malformed) means "ownership
    unproven" — the caller MUST treat that as NOT owned (fail-closed) so a loop
    whose owner was never registered cannot be notified by an arbitrary user.
    """
    owner = _owner_from_marker(_supervisor_owner_path(supervisor, project_id))
    if owner:
        return owner
    legacy_owner = _owner_from_marker(
        _legacy_owner_marker_path(supervisor, project_id)
    )
    if legacy_owner:
        # Migrate the pre-hardening marker up to the supervisor-owned location so
        # subsequent reads are authoritative (and tamper-resistant).
        _register_project_owner(supervisor, project_id, legacy_owner)
        return legacy_owner
    return None


def _read_project_origin(
    supervisor: RalphSupervisor, project_id: str
) -> tuple[Optional[str], Optional[str]]:
    """Read the loop's ``(origin, ide)`` labels from the owner marker, if any.

    Remote Autopilot Launch PRD §3.3: an IDE-launched loop stamped
    ``origin``/``ide`` into ``owner.json`` at spawn (:func:`_register_project_owner`).
    ``/notify`` reads them back to thread the origin into the completion/halt push
    payload ("Autopilot (from <IDE>)"). Reads the SAME authoritative
    supervisor-owned marker the ownership check trusts (the legacy in-workspace
    marker never carried these fields, so it is not consulted here). Returns
    ``(None, None)`` when the marker is absent / malformed / carries no origin —
    a JWT-launched loop has no origin, so the push degrades to its existing
    origin-less shape (back-compat). The ``ide`` is independent of ``origin``: a
    blank/omitted ``ide`` (the PRD's "unknown IDE → omit the (from X) suffix")
    returns ``None`` for that slot while ``origin`` may still be present.
    """
    data = _read_json(_supervisor_owner_path(supervisor, project_id))
    if not isinstance(data, dict):
        return None, None
    origin = data.get('origin')
    ide = data.get('ide')
    origin = origin if isinstance(origin, str) and origin else None
    ide = ide if isinstance(ide, str) and ide else None
    return origin, ide


def _read_prd_title(
    supervisor: RalphSupervisor, project_id: str
) -> Optional[str]:
    """Best-effort H1 title of a project's persisted PRD, or ``None``.

    The loop's PRD is persisted by ``ralph_init.sh`` at
    ``<workspace>/.ralph/prd.md`` (the same file ``GET /prd`` serves). The
    ``/active`` projection uses it to label each running loop's tile. Any read
    failure (no PRD persisted yet, unreadable, not valid UTF-8) degrades to
    ``None`` so one project's missing title never fails the whole list.
    """
    prd_path = _workspace(supervisor, project_id) / '.ralph' / 'prd.md'
    try:
        text = prd_path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return None
    return _first_h1(text)


def _read_queue(ralph_dir: Path) -> dict:
    """Read `queue.json` tolerantly — a missing/empty file is normal (PRD §5.2)."""
    data = _read_json(ralph_dir / 'queue.json')
    if not isinstance(data, dict):
        return {'version': 1, 'entries': []}
    data.setdefault('version', 1)
    entries = data.get('entries')
    data['entries'] = entries if isinstance(entries, list) else []
    return data


def _write_queue(ralph_dir: Path, queue: dict) -> None:
    ralph_dir.mkdir(parents=True, exist_ok=True)
    (ralph_dir / 'queue.json').write_text(
        json.dumps(queue, indent=2) + '\n', encoding='utf-8'
    )


def _enrich_entry(entry: dict, position: int) -> dict:
    """Add `position` + best-effort PRD metadata to a raw `queue.json` entry."""
    enriched = dict(entry)
    enriched['position'] = position
    prd_path = entry.get('prd_path')
    title: Optional[str] = None
    first_line: Optional[str] = None
    tracker_count = 0
    if prd_path:
        try:
            text = Path(prd_path).read_text(encoding='utf-8', errors='replace')
        except (OSError, ValueError):
            text = None
        if text is not None:
            title = _first_h1(text)
            tracker_count = _count_checkboxes(text)
            for line in text.splitlines():
                if line.strip():
                    first_line = line.strip()[:200]
                    break
    enriched.setdefault('prd_title', title)
    enriched.setdefault('prd_summary_first_line', first_line)
    enriched.setdefault('tracker_count', tracker_count)
    return enriched


# --------------------------------------------------------------------------
# Core endpoints
# --------------------------------------------------------------------------


async def _spawn_loop(
    request: Optional[Request],
    supervisor: RalphSupervisor,
    user_id: str,
    *,
    project_id: str,
    prd: str,
    runner_kind: Optional[str] = None,
    model_override: Optional[str] = None,
    prd_filename: str = 'ralph-prd.md',
    branch_suffix: Optional[str] = None,
    max_iter: Optional[int] = None,
    init_args: Optional[list[str]] = None,
    hang_overrides: Optional[dict[str, int]] = None,
    oh_jwt_override: Optional[str] = None,
    origin: Optional[str] = None,
    ide: Optional[str] = None,
) -> dict:
    """Resolve the effective runner kind/model/JWT and spawn a loop.

    Shared by ``/start`` (caller-supplied PRD), ``/synthesize`` (auto-start after
    drafting a PRD), and the ``gck_``-keyed ``/notify/launch`` bridge (Remote
    Autopilot Launch PRD §3.2 step 7). For the default ``openhands-conversation``
    runner it resolves the model (explicit override → the user's "Default Ralph
    Wiggums Loop Model" → ``None`` = active profile) and supplies the loop's
    ``RALPH_OH_JWT`` (never persisted/logged).

    The OH JWT comes from ``oh_jwt_override`` when given (the ``/notify/launch``
    path MINTS a short-TTL token server-side from the trusted ``gck_`` key→user
    binding, because a headless desktop never holds a JWT — PRD §3.1 Option A);
    otherwise it is read from the inbound ``Authorization`` header (the JWT-authed
    ``/start`` + ``/synthesize`` path, which passes ``request``). ``request`` may
    therefore be ``None`` for the minted-token path. Supervisor errors map to the
    same HTTP statuses both endpoints have always returned. Returns the loop
    status.
    """
    effective_kind = runner_kind or 'openhands-conversation'
    effective_model = model_override
    oh_jwt: Optional[str] = None
    if effective_kind == 'openhands-conversation':
        if not effective_model:
            effective_model = _default_ralph_runner_profile(user_id)
        oh_jwt = oh_jwt_override
        if not oh_jwt and request is not None:
            oh_jwt = _inbound_bearer_jwt(request)
        if not oh_jwt:
            raise HTTPException(
                401,
                'Could not read your OpenHands token from the request; '
                'cannot start an openhands-conversation Ralph loop',
            )

    try:
        status = await asyncio.to_thread(
            supervisor.start_loop,
            project_id,
            prd_markdown=prd,
            prd_filename=prd_filename,
            branch_suffix=branch_suffix,
            model_override=effective_model,
            max_iter=max_iter,
            hang_overrides=hang_overrides,
            init_args=init_args,
            runner_kind=effective_kind,
            oh_jwt=oh_jwt,
            # The JWT's user_id lets the supervisor read the caller's oracle
            # LlmProfile (default_ralph_oracle_profile) and plumb it into
            # ralph_init.sh as --oracle-model-override (ORACLE_WORKER §4.2 / T9).
            # The worker is already resolved above into effective_model; reading
            # the oracle is best-effort server-side (never blocks start).
            user_id=user_id,
        )
        # Register the loop to its owner so a later POST /ralph/notify can prove
        # the caller owns this project (Phase 7 AUTHZ). Best-effort: a failed
        # marker write must never fail an otherwise-successful start. The
        # ``origin``/``ide`` labels (Remote Autopilot Launch PRD §3.3) are stamped
        # alongside the owner ONLY when present — a JWT-launched loop passes
        # neither, so its marker keeps its original shape (additive).
        _register_project_owner(
            supervisor, project_id, user_id, origin=origin, ide=ide
        )
        return status
    except ProjectNotFoundError as exc:
        raise HTTPException(404, str(exc)) from exc
    except LoopConflictError as exc:
        raise HTTPException(
            409, {'reason': 'loop_already_running', 'loop_id': exc.loop_id}
        ) from exc
    except ValueError as exc:
        raise HTTPException(
            422, {'reason': 'bad_hang_overrides', 'detail': str(exc)}
        ) from exc
    except SupervisorError as exc:
        raise HTTPException(500, str(exc)) from exc


@ralph_router.post('/start')
async def ralph_start(
    request: Request,
    body: StartRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Initialise + spawn a Ralph loop for `project_id` (PRD §5.2 `/start`).

    Defaults the loop to the ``openhands-conversation`` runner: each iter runs
    as a user-turn into the caller's own per-user OpenHands conversation, so the
    loop uses the caller's model (their "Default Ralph Wiggums Loop Model" /
    active ``LlmProfile``) and the caller's per-user MCP set, fully isolated in
    the caller's JWT-scoped docker sandbox (POCKETHANDS_RALPH_MULTI_MODEL_RUNNER).
    A caller MAY override the kind via ``body.runner_kind``.
    """
    user_id = await _require_permission(request, 'ralph:start')
    prd = _decode_prd(body.prd_markdown)
    _require_checkboxes(prd)

    return await _spawn_loop(
        request,
        supervisor,
        user_id,
        project_id=body.project_id,
        prd=prd,
        runner_kind=body.runner_kind,
        model_override=body.model_override,
        prd_filename=body.prd_filename or 'ralph-prd.md',
        branch_suffix=body.branch_suffix,
        max_iter=body.max_iter,
        init_args=body.init_args,
        hang_overrides=body.hang_overrides,
    )


def _detect_synthesis_question(
    text: Optional[str], conversation_id: str
) -> Optional[QuestionRound]:
    """Detect a synthesis-time clarifying-question round in a synthesis reply.

    PRD §5.2: when a request is genuinely ambiguous the synthesis prompt tells
    the model to emit ONLY a fenced ``pockethands-question`` block (no PRD) and
    stop. This scans the model reply for exactly such a block and returns the
    validated :class:`QuestionRound`, so ``/synthesize`` can surface it as a
    first-class ``asked_questions:True`` response instead of silently falling
    back to a deterministic PRD.

    Conservative by contract (PRD §7 never-5xx + always-runnable-fallback): a
    reply with NO block, or a present-but-malformed block, returns ``None`` —
    the caller then synthesizes-and-starts exactly as before. The block is
    parsed with the SAME hardened text-fallback parser the in-loop / agent
    question paths use (INV-3 / §4: one question schema for every surface), so
    the round renders identically on every model.
    """
    if not text:
        return None
    try:
        return parse_fallback_question(text, conversation_id)
    except FallbackQuestionParseError:
        # A present-but-malformed block must NEVER 5xx or strand the user: log
        # and degrade to the PRD/fallback path (synthesize-and-start as today).
        logger.warning(
            'ralph synthesize: model reply carried a malformed '
            'pockethands-question block (conversation_id=%s); ignoring it and '
            'synthesizing a PRD instead',
            conversation_id,
            exc_info=True,
        )
        return None


async def _emit_synth_question_push(
    user_id: str,
    conversation_id: str,
    question_round: QuestionRound,
) -> None:
    """Fire one ``ralph_synth_question`` push for a detached synthesis question.

    §5.3 / T6c: a synthesis-time clarifying question is raised BEFORE any loop
    spawns, so there is no ``owner.json`` to authorize a ``/ralph/notify`` call —
    the ``/synthesize`` handler emits the push directly. It rides the SAME
    :func:`send_ralph_event` → :class:`PushDispatcher` path as every other
    Autopilot lifecycle push (INV-3), carrying ``{source:"gocode",
    autopilot:"true"}`` and the first question's prompt as the tray body. The
    ``project_id`` is the originating ``conversation_id`` (PRD §3.1), so the
    deep-link opens the right chat and only the owning user's devices are reached.

    Best-effort: a synthesis question must surface to the user regardless of push
    health, so any send failure is contained here — it never breaks the
    ``/synthesize`` response. The dispatcher is resolved lazily (None when push is
    not wired → a logged no-op inside ``send_ralph_event``).
    """
    from openhands.server.push.ralph_events import (
        RALPH_SYNTH_QUESTION,
        send_ralph_event,
    )

    # The tray body carries the question text (§5.3) — the first question's
    # prompt is the most actionable single line.
    questions = question_round.questions
    detail = questions[0].prompt if questions else None
    try:
        await send_ralph_event(
            get_push_dispatcher(),
            kind=RALPH_SYNTH_QUESTION,
            user_id=user_id,
            project_id=conversation_id,
            detail=detail,
        )
    except Exception:  # noqa: BLE001 — push is best-effort; never break synthesize
        logger.warning(
            'ralph synthesize: ralph_synth_question push failed '
            '(conversation_id=%s); continuing — the question is still returned '
            'in the response body',
            conversation_id,
            exc_info=True,
        )


@ralph_router.post('/synthesize')
async def ralph_synthesize(
    request: Request,
    body: SynthesizeRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Turn a plain message into a checkbox PRD AND auto-start a loop (Phase 3).

    Runs a **synthesis agent turn using the caller's active LLM profile** (via
    the guarded seam in `ralph_synthesis.py`) to convert ``body.message`` into a
    Ralph-runnable PRD with an inferred title, a TL;DR, and a `- [ ]` tracker.
    If the model machinery is unavailable in this process or the turn fails /
    returns a PRD without checkboxes, it falls back to a deterministic
    checkbox PRD so the result ALWAYS passes ``_require_checkboxes()`` (and so
    the downstream ``/start`` never 422s with ``no_tracker_checkboxes``).

    On success it **auto-starts** a Ralph loop on the synthesized PRD (PRD §3.2
    step 4): the loop's ``project_id`` is the originating ``conversation_id``
    (PRD §3.1 — projectId == conversation id), the runner kind is the per-user
    ``ralph_mode_default_runner_kind`` (default ``openhands-conversation``), the
    model is the user's ``default_ralph_runner_profile``, and the inbound JWT is
    threaded through as ``RALPH_OH_JWT``. Returns ``{ralph_project_id,
    prd_markdown, asked_questions, question, ...}`` so the app can show the
    status strip + a "View PRD" affordance without re-fetching.

    Synthesis-time clarifying questions (T6 / §5.2): if the model replies with a
    fenced ``pockethands-question`` block instead of a checkbox PRD, the endpoint
    surfaces it as ``asked_questions:True`` + a structured ``question`` payload
    and does NOT start a loop — the user answers first, then a follow-up
    ``/synthesize`` (answers folded in) builds the PRD. Detection is conservative
    (PRD §7): an absent or malformed block falls through to synthesize-and-start
    so the never-5xx + always-runnable-fallback contract holds.
    """
    user_id = await _require_permission(request, 'ralph:start')

    message = (body.message or '').strip()
    if not message:
        raise HTTPException(
            422, {'reason': 'empty_message', 'detail': 'message must be non-empty'}
        )

    # §5.2: the synthesis ask threshold is per-user (eager by default; the host
    # flag dials it back to material-only). Resolved here and threaded into the
    # seam so the SAME synthesis path covers both modes — no code change to
    # switch. Default-eager means a missing/corrupt setting still asks eagerly.
    ask_if_ambiguous = _ralph_mode_ask_if_ambiguous(user_id)
    prd = await synthesize_prd_markdown(
        user_id,
        message,
        conversation_id=body.conversation_id,
        selected_repository=body.selected_repository,
        ask_if_ambiguous=ask_if_ambiguous,
    )
    source = 'llm'

    # T6 (§5.2): a synthesis-time clarifying question. If the model replied with
    # a well-formed `pockethands-question` block (and NO checkbox PRD), surface
    # it as a first-class question response — the user answers first, then a
    # follow-up `/synthesize` (with the answers folded in) builds the PRD. We do
    # NOT start a loop here. Guarded conservatively: only when there is a valid
    # question block AND the reply carries no `- [ ]` tasks, so a reply that is
    # ALSO a runnable PRD (or a malformed block) still synthesizes-and-starts —
    # preserving the never-5xx + always-runnable-fallback contract (PRD §7).
    if prd and _count_checkboxes(prd) == 0:
        question_round = _detect_synthesis_question(prd, body.conversation_id)
        if question_round is not None:
            logger.info(
                'ralph synthesize surfaced a synthesis-time clarifying question '
                '(conversation_id=%s, questions=%d) — loop NOT started, awaiting '
                'the answer round',
                body.conversation_id,
                len(question_round.questions),
            )
            # §5.3 / T6c: on a DETACHED caller (IDE-launch, or an app that
            # backgrounded and is not showing the question card inline), fire a
            # distinctly-labelled `ralph_synth_question` push through the SAME
            # send_ralph_event/PushDispatcher path (INV-3) so the user learns a
            # setup question is waiting before the loop starts. An interactive
            # session (`detached` False, the default) is ALREADY rendering the
            # card inline, so we do NOT push — that would double-notify.
            if body.detached:
                await _emit_synth_question_push(
                    user_id, body.conversation_id, question_round
                )
            return {
                'conversation_id': body.conversation_id,
                'ralph_project_id': body.conversation_id,
                # No PRD yet — the loop is deferred until the user answers.
                'prd_markdown': None,
                'prd_title': None,
                'asked_questions': True,
                # The validated round (wire schema via the `schema` alias) so the
                # app renders the SAME structured card as every other question
                # surface (INV-3 / §4: one question schema).
                'question': question_round.model_dump(by_alias=True),
                'source': 'question',
                'runner_kind': None,
                'status': None,
            }

    if not prd or _count_checkboxes(prd) == 0:
        reason = 'llm_unavailable_or_empty' if not prd else 'llm_no_checkboxes'
        prd = build_fallback_prd(message)
        source = 'fallback'
        # Aggregate signal so operators can spot a broken user LLM profile /
        # prompt drift — the degraded path still returns 200, so without this
        # log the most important transition would be invisible (Sentinel
        # gx087tob observability finding).
        logger.info(
            'ralph synthesize used deterministic fallback PRD '
            '(reason=%s, conversation_id=%s, has_repo=%s)',
            reason,
            body.conversation_id,
            body.selected_repository is not None,
        )
    # Belt-and-braces: the fallback always has checkboxes, so this never 422s —
    # it guarantees the contract the downstream auto-start depends on.
    _require_checkboxes(prd)

    # ── PRE-FLIGHT CLARIFICATION SWEEP (Front-Loaded Clarification PRD §2.1) ──
    # One LLM pass reads the WHOLE finished PRD + original message and surfaces
    # ALL material ambiguities as a SINGLE batched round BEFORE the first
    # grinding iteration.  The sweep is ADAPTIVE: if the PRD is already clear,
    # it emits nothing and we proceed directly to auto-start.  If the sweep
    # finds ≥1 hard-to-reverse ambiguity, we surface the question card and do
    # NOT start the loop — the user answers once up front (pre-seeding
    # .ralph/questions/answered/) so later iters read the answers silently
    # (drip-feed eliminated).  Any failure (model unavailable, timeout) degrades
    # to needs_clarification=False so the sweep NEVER blocks the loop.
    from openhands.server.routes.ralph_preflight import (
        PreflightResult,
        run_preflight_sweep,
    )

    try:
        preflight = await run_preflight_sweep(
            user_id,
            prd,
            message,
            conversation_id=body.conversation_id,
            ask_if_ambiguous=ask_if_ambiguous,
        )
    except Exception:  # noqa: BLE001 — sweep failure must never block the loop
        logger.warning(
            'ralph synthesize: pre-flight sweep raised an unexpected exception '
            '(conversation_id=%s); degrading to loop start',
            body.conversation_id,
            exc_info=True,
        )
        preflight = PreflightResult(needs_clarification=False)

    if preflight.needs_clarification and preflight.question_round is not None:
        logger.info(
            'ralph synthesize pre-flight sweep raised %d question(s) before '
            'loop start (conversation_id=%s) — loop NOT started, awaiting '
            'preflight answers',
            len(preflight.question_round.questions),
            body.conversation_id,
        )
        # §5.3 / T5: on a DETACHED caller (background path not showing the
        # question card inline), fire the existing ralph_synth_question push so
        # the user learns a pre-flight setup question is waiting.  On an
        # interactive session the card is already inline — no double-fire.
        # NOTE: ralph_synth_question is ALREADY in PUSH_WORTHY_KINDS
        # (Notify-Gating T-S1); we just emit it, never modify the dispatcher's
        # push-worthiness set (guardrail §0.1.1).
        if body.detached:
            await _emit_synth_question_push(
                user_id, body.conversation_id, preflight.question_round
            )

        # ── PRE-SEED PENDING QUESTIONS (PRD §2.4 / T4) ──
        # Persist the pre-flight questions as pending markdown files in
        # `.ralph/questions/pending/` so the existing `/answer` endpoint can
        # find them, write the answer to `questions/answered/`, and move to
        # `questions/resolved/`.  This creates the project's `.ralph/`
        # directory structure BEFORE the loop starts, so iter-1 finds answers
        # already in `answered/` (drip-feed elimination).
        _ralph_dir = _create_preflight_ralph_dir(supervisor, body.conversation_id)
        _write_preflight_pending(_ralph_dir, preflight.question_round)
        # ── END PRE-SEED ──

        return {
            'conversation_id': body.conversation_id,
            'ralph_project_id': body.conversation_id,
            'prd_markdown': prd,
            'prd_title': _first_h1(prd),
            'asked_questions': True,
            'question': preflight.question_round.model_dump(by_alias=True),
            'source': source,
            'runner_kind': None,
            'status': None,
            'preflight': True,
        }
    # ── END PRE-FLIGHT SWEEP ──

    # Auto-start the loop on the synthesized PRD (PRD §3.2 step 4). The runner
    # kind comes from the per-user setting (default openhands-conversation), the
    # model from the user's "Default Ralph Wiggums Loop Model", and the JWT is
    # reused as RALPH_OH_JWT — all resolved inside `_spawn_loop`, the SAME path
    # `/start` uses, so a synthesized loop and a hand-started one are identical.
    runner_kind = _ralph_mode_default_runner_kind(user_id)
    status = await _spawn_loop(
        request,
        supervisor,
        user_id,
        project_id=body.conversation_id,
        prd=prd,
        runner_kind=runner_kind,
    )
    # Audit the synthesize→auto-start transition (Sentinel jcd6ikxm observability
    # finding): this is a critical state change (a loop now runs against the
    # user's conversation), and `_spawn_loop` only surfaces FAILURES as HTTP
    # errors — without this the SUCCESS path (which kind/source/project started)
    # would be invisible. No secrets: the JWT is never logged.
    logger.info(
        'ralph synthesize auto-started loop (conversation_id=%s, runner_kind=%s, '
        'prd_source=%s, loop_status=%s)',
        body.conversation_id,
        runner_kind,
        source,
        status.get('status') if isinstance(status, dict) else None,
    )

    return {
        'conversation_id': body.conversation_id,
        # PRD §3.1: a Ralph project IS its conversation — the id the app uses to
        # reach the 5 Ralph screens (`projectId == conversation id`).
        'ralph_project_id': body.conversation_id,
        'prd_markdown': prd,
        'prd_title': _first_h1(prd),
        'asked_questions': False,
        # Uniform contract: the question payload is present only when the model
        # asked (the branch above); the synthesize-and-start path carries None.
        'question': None,
        'source': source,
        'runner_kind': runner_kind,
        'status': status,
    }


@ralph_router.post('/classify')
async def ralph_classify(
    request: Request,
    body: ClassifyRequest,
) -> dict:
    """Classify ONE chat message: `agent` (small task) vs `autopilot` (big job).

    PRD §4. The Flutter send path runs the cheap Stage-1 Dart heuristics first
    and only calls this endpoint for the ambiguous middle band; this is Stage-2,
    a single tightly-bounded LLM turn using the caller's own active LLM profile
    (the model key lives server-side, per-user, never in the app — §4.3, same as
    `/synthesize`).

    Contract (§4.1): an empty/whitespace `message` is a ``422 empty_message``
    (mirrors `/synthesize`). On a successful classification it returns
    ``{route, confidence, reason, source:"llm"}``; on ANY model failure (no
    upstream machinery, no settings, model/credential error, timeout, or an
    unparseable reply) it degrades to the deterministic low-confidence `agent`
    fallback ``{route:"agent", confidence:0.0, reason:"classifier unavailable",
    source:"fallback"}``. It NEVER returns 5xx for a model failure — a broken
    classifier must silently fall back to a plain agent turn, not break the send.
    """
    user_id = await _require_permission(request, 'ralph:start')

    message = (body.message or '').strip()
    if not message:
        raise HTTPException(
            422,
            {'reason': 'empty_message', 'detail': 'message must be non-empty'},
        )

    raw = await classify_task_route(
        user_id,
        message,
        conversation_id=body.conversation_id,
        selected_repository=body.selected_repository,
    )
    parsed = _parse_classification(raw)
    if parsed is None:
        # The degraded path still returns 200, so without this log a broken user
        # LLM profile / prompt drift would be invisible (mirrors the synthesize
        # observability pattern, §4.2). No secrets: the message is not logged.
        logger.info(
            'ralph classify used deterministic fallback '
            '(reason=%s, conversation_id=%s, has_repo=%s)',
            'llm_unavailable_or_empty' if not raw else 'llm_unparseable',
            body.conversation_id,
            body.selected_repository is not None,
        )
        return dict(_CLASSIFY_FALLBACK)
    return parsed


@ralph_router.get('/status')
async def ralph_status(
    request: Request,
    project_id: str = Query(...),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Cheap JSON poll of loop state (PRD §5.2 `/status`)."""
    await _require_permission(request, 'ralph:read')
    try:
        return supervisor.get_status(project_id)
    except ProjectNotFoundError as exc:
        raise HTTPException(404, str(exc)) from exc


@ralph_router.get('/active')
async def ralph_active(
    request: Request,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """List the caller's currently-running loops (Remote Autopilot Launch §5.1).

    A read-only projection over the supervisor's on-disk registry
    (``supervisor.refresh()`` re-scans ``projects/*/workspace/.ralph/state.json``
    — no disk writes). It exists because an IDE-launched loop's ``project_id`` is
    generated server-side (Remote Autopilot Launch PRD §3.2 step 6), so the phone
    app cannot know it a-priori — it DISCOVERS the loop here and merges it into
    the Active Runs screen (PRD §5 client work #1).

    Per-user isolation is the contract: only loops whose authoritative
    ``owner.json`` marker names the caller (``_read_project_owner``) are returned
    — a leaked key or another user's loop is NEVER listed — and the caller must
    hold ``ralph:read``. "Active" means the loop's status is NOT a terminal/HALT
    status (``supervisor.is_terminal``); a completed / stopped / failed loop drops
    off the list. Each entry is ``{project_id, loop_id, origin, ide, prd_title,
    status, started_at}`` — enough for the tile + the "Launched from <IDE>" badge
    (§3.3) without a second round-trip. ``origin``/``ide`` come from the SAME owner
    marker (``None`` for a JWT/app-launched loop, which has no origin). Returns an
    empty list when the caller owns no running loops.
    """
    user_id = await _require_permission(request, 'ralph:read')
    loops = await asyncio.to_thread(supervisor.refresh)
    active: list[dict] = []
    for project_id, loop in loops.items():
        # Isolation boundary: a loop is listed ONLY for its registered owner.
        if _read_project_owner(supervisor, project_id) != user_id:
            continue
        # "Active" == not in a terminal/HALT status (running, not yet done).
        if supervisor.is_terminal(loop.status):
            continue
        origin, ide = _read_project_origin(supervisor, project_id)
        active.append(
            {
                'project_id': project_id,
                'loop_id': loop.loop_id,
                'origin': origin,
                'ide': ide,
                'prd_title': _read_prd_title(supervisor, project_id),
                'status': loop.status,
                'started_at': loop.started_at,
            }
        )
    # Deterministic order — newest-started first so the app shows the most recent
    # launch at the top (started_at is an ISO-8601 string; a None start sorts
    # last). project_id breaks ties so the order is stable across polls.
    active.sort(
        key=lambda e: (e['started_at'] or '', e['project_id']), reverse=True
    )
    return {'loops': active}


@ralph_router.get('/prd')
async def ralph_prd(
    request: Request,
    project_id: str = Query(...),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Fetch the persisted PRD markdown for a project's loop (PRD §6 Phase 3).

    The synthesized (or hand-started) PRD is persisted by `ralph_init.sh` at
    `<workspace>/.ralph/prd.md`. The app fetches it on demand for the "View PRD"
    sheet — the PRD is NEVER shown unprompted (PRD §3.2 step 4), so this is a
    lazy read kept OUT of the cheap 2 s `/status` poll. Returns
    `{project_id, prd_markdown, prd_title}`; 404 if the project workspace is
    unknown or no PRD has been persisted yet.
    """
    await _require_permission(request, 'ralph:read')
    workspace = _require_workspace(supervisor, project_id)
    prd_path = workspace / '.ralph' / 'prd.md'
    # Read off the event loop (a large PRD must not block other requests) and
    # translate filesystem errors into controlled responses: a missing PRD (not
    # yet persisted, or removed between checks) is a 404; any other OSError
    # (permissions, I/O) is a 500 rather than an uncaught exception.
    try:
        prd_markdown = await asyncio.to_thread(
            prd_path.read_text, encoding='utf-8', errors='replace'
        )
    except FileNotFoundError as exc:
        raise HTTPException(
            404, f'no PRD persisted for project_id={project_id!r}'
        ) from exc
    except OSError as exc:
        raise HTTPException(
            500, f'could not read PRD for project_id={project_id!r}: {exc}'
        ) from exc
    return {
        'project_id': project_id,
        'prd_markdown': prd_markdown,
        'prd_title': _first_h1(prd_markdown),
    }


@ralph_router.get('/progress')
async def ralph_progress(
    request: Request,
    project_id: str = Query(...),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Rich morning-after report via `report.sh --json` (PRD §5.2 `/progress`)."""
    await _require_permission(request, 'ralph:read')
    try:
        return await asyncio.to_thread(supervisor.run_report, project_id)
    except ProjectNotFoundError as exc:
        raise HTTPException(404, str(exc)) from exc
    except SupervisorError as exc:
        raise HTTPException(500, str(exc)) from exc

@ralph_router.get('/tokens')
async def ralph_tokens(
    request: Request,
    project_id: str = Query(...),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Fetch token usage aggregated by model+role for a loop (PRD §7).

    Returns {overall: {calls, tokens(null|int), tokens_unknown_count, walltime_seconds},
    by_model_role: [{model, role, calls, tokens, walltime_seconds}, ...]}.

    Per-user isolation: only the caller's own loops are visible (404 if not found
    or not owned). Tokens may be NULL for subscription/PTY models; tokens_unknown_count
    is the number of rows where tokens=None (so the app can show a "TOK?" badge).
    """
    user_id = await _require_permission(request, 'ralph:read')
    workspace = _require_workspace(supervisor, project_id)

    from openhands.server.push.models import (
        make_engine,
        make_session_factory,
    )
    from openhands.server.services.ralph_token_usage import (
        accumulate_ralph_tokens,
        get_ralph_tokens_summary,
    )

    # Accumulate tokens from the iter logs (idempotent).
    ralph_dir = workspace / '.ralph'
    runner_log = ralph_dir / 'iterations' / 'runner.log'

    engine = make_engine()
    SessionLocal = make_session_factory(engine)
    session = SessionLocal()
    try:
        await asyncio.to_thread(
            accumulate_ralph_tokens,
            session,
            user_id,
            project_id,
            runner_log,
        )
        summary = await asyncio.to_thread(
            get_ralph_tokens_summary,
            session,
            user_id,
            project_id,
        )
    finally:
        session.close()

    return summary



@ralph_router.get('/stream')
async def ralph_stream(
    request: Request,
    project_id: str = Query(...),
    duration_sec: int = Query(1800),
    interval_sec: int = Query(3),
    lines: int = Query(80),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> StreamingResponse:
    """Continuous SSE of the live tmux pane (PRD §5.2 `/stream`).

    Opening errors (404 no loop, 429 a stream is already live) are raised
    *before* the `StreamingResponse` so they reach the client as plain HTTP
    status codes rather than as an opened-then-broken event stream.
    """
    await _require_permission(request, 'ralph:read')
    try:
        handle = supervisor.open_stream(
            project_id,
            duration_sec=duration_sec,
            interval_sec=interval_sec,
            lines=lines,
        )
    except ProjectNotFoundError as exc:
        raise HTTPException(404, str(exc)) from exc
    except StreamBusyError as exc:
        raise HTTPException(429, str(exc)) from exc
    return StreamingResponse(
        _sse_event_stream(handle),
        media_type='text/event-stream',
        headers={'Cache-Control': 'no-cache', 'X-Accel-Buffering': 'no'},
    )


@ralph_router.post('/stop')
async def ralph_stop(
    request: Request,
    body: StopRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Stop a loop — STOP sentinel (graceful) or SIGTERM (PRD §5.2 `/stop`)."""
    await _require_permission(request, 'ralph:stop')
    try:
        return supervisor.stop_loop(body.project_id, graceful=body.graceful)
    except ProjectNotFoundError as exc:
        raise HTTPException(404, str(exc)) from exc
    except SupervisorError as exc:
        raise HTTPException(500, str(exc)) from exc


@ralph_router.post('/answer')
async def ralph_answer(
    request: Request,
    body: AnswerRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Resolve a paused oracle question (PRD §5.2 `/answer`).

    Writes the answer into `.ralph/questions/answered/` (where the next iter
    reads it) and moves the originating `pending/` file to `resolved/`.

    Also handles **pre-flight questions** (PRD §2.4 / T4): when the pre-flight
    sweep raised questions before a loop started (no workspace exists yet),
    this creates the ``.ralph/`` structure and persists the answer so iter-1
    finds it in ``answered/`` (drip-feed elimination).  After persisting the
    answer it also records the Q-A pair via the Learned Oracle so the engine
    keeps learning from upfront answers.
    """
    user_id = await _require_permission(request, 'ralph:answer')

    # Pre-flight answer path: the `.ralph/` structure was created by
    # `_create_preflight_ralph_dir` when the pre-flight sweep ran in
    # `/synthesize`.  If no workspace exists yet (pre-flight path), create
    # it now — the workspace is created by the pre-seed step above.
    ralph_dir = _workspace(supervisor, body.project_id) / '.ralph'
    if not ralph_dir.is_dir():
        ralph_dir = _create_preflight_ralph_dir(supervisor, body.project_id)

    result = _write_answer(
        ralph_dir,
        body.project_id,
        body.question_id,
        body.answer_markdown,
    )

    # Record the resolved Q-A pair via the Learned Oracle (PRD §2.4 / T4).
    # Best-effort: the answer is already persisted; a record failure must
    # never break the answer flow.
    _record_preflight_oracle(
        user_id,
        body.project_id,
        ralph_dir,
        body.question_id,
        body.answer_markdown,
    )

    return result


def _write_answer(
    ralph_dir: Path, project_id: str, question_id: str, answer_markdown: str
) -> dict:
    qid = _safe_basename(question_id)
    pending = ralph_dir / 'questions' / 'pending'
    answered = ralph_dir / 'questions' / 'answered'
    resolved = ralph_dir / 'questions' / 'resolved'

    match: Optional[Path] = None
    if pending.is_dir():
        for cand in sorted(pending.glob('*.md')):
            stem = cand.stem
            if stem == qid or stem == f'Q-{qid}' or stem.startswith(qid):
                match = cand
                break
    if match is None:
        raise HTTPException(
            404, f'no pending question matching id={question_id!r}'
        )

    answered.mkdir(parents=True, exist_ok=True)
    resolved.mkdir(parents=True, exist_ok=True)
    original = match.read_text(encoding='utf-8', errors='replace')
    answered_path = answered / match.name
    answered_path.write_text(
        original.rstrip()
        + f'\n\n## Answer (via POST /api/v1/ralph/answer @ {_utcnow_iso()})\n\n'
        + answer_markdown.strip()
        + '\n',
        encoding='utf-8',
    )
    resolved_path = resolved / match.name
    match.replace(resolved_path)
    return {
        'project_id': project_id,
        'question_id': question_id,
        'status': 'answered',
        'answered_file': str(answered_path),
        'resolved_file': str(resolved_path),
    }


# --------------------------------------------------------------------------
# Push notify endpoint (Phase 7 — ralph loop events → unified PushDispatcher)
# --------------------------------------------------------------------------


def get_push_dispatcher() -> Optional['PushDispatcher']:  # noqa: F821 (lazy import)
    """FastAPI dependency yielding the process-wide :class:`PushDispatcher`.

    Returns the dispatcher configured by the Phase 6 ``app_server`` lifespan
    (via ``openhands.server.push.routes.configure_push_router``). When push is
    NOT wired (no service-account JSON / FCM disabled at boot) this returns
    ``None`` rather than raising — ``/notify`` is best-effort and degrades to a
    logged no-op instead of a 503, so a missing dispatcher never breaks a loop.
    Tests override this dependency to inject a mock (or ``None``).
    """
    from openhands.server.push import routes as _push_routes

    try:
        return _push_routes.get_dispatcher()
    except HTTPException:
        return None


@ralph_router.post('/notify')
async def ralph_notify(
    request: Request,
    body: NotifyRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
    dispatcher: Optional['PushDispatcher'] = Depends(  # noqa: F821 (lazy import)
        get_push_dispatcher
    ),
) -> dict:
    """Fire one ralph loop-event push to the OWNING user's devices (Phase 7).

    The ralph scripts call this (with ``RALPH_OH_JWT``) when a loop hits a
    question / halt / completion / queue-advance. It routes the event through the
    SAME unified :class:`PushDispatcher` + SAME per-user ``device_tokens`` set as
    the chat-state pushes (Gate 7) via
    :func:`openhands.server.push.ralph_events.send_ralph_event`.

    AUTHZ (Sentinel f_cf6d3c / f_dcbf9a; iter-081 hardening). The acting
    ``user_id`` is the JWT ``sub`` ONLY (never the body). The caller MUST own
    ``project_id``: we read the authoritative supervisor-owned ``owner.json``
    marker (``<projects_root>/<project_id>/owner.json``, outside the sandbox
    bind-mount) registered at loop start and 403 on any mismatch (or if ownership
    was never registered) so an authenticated caller can NEVER spoof a
    halt/completion/question push for an arbitrary or cross-user project, and a
    compromised loop cannot rewrite its own in-workspace marker to escalate.
    """
    from openhands.server.push.dispatcher import RALPH_KINDS
    from openhands.server.push.ralph_events import send_ralph_event

    user_id = await _require_permission(request, 'ralph:read')

    if body.event not in RALPH_KINDS:
        raise HTTPException(
            400,
            {
                'reason': 'unknown_event_kind',
                'detail': f'event must be one of {sorted(RALPH_KINDS)}; '
                f'got {body.event!r}',
            },
        )

    # Project must exist (404) AND be owned by the caller (403). Existence is
    # checked first so a non-owner cannot probe which project ids exist.
    _require_workspace(supervisor, body.project_id)
    owner = _read_project_owner(supervisor, body.project_id)
    if owner != user_id:
        logger.warning(
            'ralph notify: ownership check failed (event=%s project_id=%s '
            'caller=%s owner=%s) — refusing to send a cross-user/unowned push',
            body.event,
            body.project_id,
            user_id,
            owner,
        )
        raise HTTPException(
            403,
            {
                'reason': 'not_project_owner',
                'detail': 'you do not own this ralph project',
            },
        )

    # Thread the loop's origin labelling into the push (Remote Autopilot Launch
    # PRD §3.3): an IDE-launched loop stamped ``origin``/``ide`` into its owner
    # marker at spawn, so the completion/halt banner can read "Autopilot (from
    # <IDE>)". A JWT-launched loop has neither → ``(None, None)`` → the push keeps
    # its existing origin-less payload (back-compat). The ``ide`` was already
    # banner-sanitized at the launch boundary, so it is safe to forward verbatim.
    origin, ide = _read_project_origin(supervisor, body.project_id)
    result = await send_ralph_event(
        dispatcher,
        kind=body.event,
        user_id=user_id,
        project_id=body.project_id,
        detail=body.detail,
        last_block_reason=body.last_block_reason,
        origin=origin,
        ide=ide,
    )
    return {'ok': True, **result.as_log_dict()}


# --------------------------------------------------------------------------
# Queue endpoints
# --------------------------------------------------------------------------


@ralph_router.get('/queue')
async def ralph_queue_list(
    request: Request,
    project_id: str = Query(...),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """List pending PRDs (PRD §5.2 `/queue`).

    A missing project / `.ralph/` / `queue.json` is normal, not an error —
    return `entries: []` with `active_loop_id: null`.
    """
    await _require_permission(request, 'ralph:read')
    ralph_dir = _workspace(supervisor, project_id) / '.ralph'
    queue = _read_queue(ralph_dir)
    state = _read_json(ralph_dir / 'state.json') or {}
    entries = [
        _enrich_entry(entry, idx + 1)
        for idx, entry in enumerate(queue['entries'])
    ]
    return {
        'project_id': project_id,
        'queue_file': str(ralph_dir / 'queue.json'),
        'version': queue['version'],
        'entries': entries,
        'active_loop_id': state.get('loop_id'),
        'active_loop_status': state.get('status'),
        'auto_advance_enabled': True,
    }


@ralph_router.post('/queue/add')
async def ralph_queue_add(
    request: Request,
    body: QueueAddRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Enqueue a PRD for after the current loop finishes (PRD §5.2 `/queue/add`)."""
    await _require_permission(request, 'ralph:queue:write')
    workspace = _require_workspace(supervisor, body.project_id)
    prd = _decode_prd(body.prd_markdown)
    _require_checkboxes(prd)

    ralph_dir = workspace / '.ralph'
    prds_dir = ralph_dir / 'queue' / 'prds'
    prds_dir.mkdir(parents=True, exist_ok=True)

    leaf = _safe_basename(body.prd_filename or 'prd.md')
    slug = _slugify(_first_h1(prd) or Path(leaf).stem)
    prd_path = prds_dir / f'{_utc_compact()}-{slug}.md'

    # Defence in depth (PRD §5.2.1 invariant 3): the written PRD MUST land
    # inside `<project>/.ralph/queue/prds/` — never escape via traversal.
    if not prd_path.resolve().is_relative_to(prds_dir.resolve()):
        raise HTTPException(400, 'prd_filename resolves outside the queue dir')
    prd_path.write_text(prd, encoding='utf-8')

    entry = {
        'id': f'q-{int(time.time())}-{slug}',
        'prd_path': str(prd_path),
        'added_at': _utcnow_iso(),
        'status': 'pending',
        'init_args': list(body.init_args or []),
    }
    queue = _read_queue(ralph_dir)
    queue['entries'].append(entry)
    _write_queue(ralph_dir, queue)
    return _enrich_entry(entry, len(queue['entries']))


@ralph_router.post('/queue/remove')
async def ralph_queue_remove(
    request: Request,
    body: QueueRemoveRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Remove one queue entry by 1-based position or id (PRD §5.2 `/queue/remove`)."""
    await _require_permission(request, 'ralph:queue:write')
    workspace = _require_workspace(supervisor, body.project_id)
    ralph_dir = workspace / '.ralph'
    queue = _read_queue(ralph_dir)
    entries = queue['entries']

    idx = _resolve_target(entries, body.target)
    if idx is None:
        raise HTTPException(
            404, f'no queue entry matching target={body.target!r}'
        )
    removed = entries.pop(idx)
    _write_queue(ralph_dir, queue)
    return {
        'removed': _enrich_entry(removed, idx + 1),
        'entries': [
            _enrich_entry(entry, i + 1) for i, entry in enumerate(entries)
        ],
    }


def _resolve_target(entries: list[dict], target: str) -> Optional[int]:
    """Map a remove `target` to a 0-based index — by id, else by 1-based position."""
    target = (target or '').strip()
    for idx, entry in enumerate(entries):
        if entry.get('id') == target:
            return idx
    if target.isdigit():
        pos = int(target)
        if 1 <= pos <= len(entries):
            return pos - 1
    return None


@ralph_router.post('/queue/clear')
async def ralph_queue_clear(
    request: Request,
    body: ProjectRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Empty the queue — PRD files under `queue/prds/` are kept (PRD §5.2 `/queue/clear`)."""
    await _require_permission(request, 'ralph:queue:write')
    workspace = _require_workspace(supervisor, body.project_id)
    ralph_dir = workspace / '.ralph'
    queue = _read_queue(ralph_dir)
    cleared = len(queue['entries'])
    queue['entries'] = []
    _write_queue(ralph_dir, queue)
    return {'project_id': body.project_id, 'cleared': cleared}


@ralph_router.post('/queue/reorder')
async def ralph_queue_reorder(
    request: Request,
    body: QueueReorderRequest,
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """Reorder the PENDING queue entries (PRD §4.3 `/queue/reorder`).

    The active (currently-running) PRD is pinned first and can never be
    reordered — a `ordered_ids` list that names an `active` entry is a 400
    (PRD §7 constraint 4). Pending entries are rewritten to match the
    client's order; the active entry stays first/unchanged. Any pending id
    the client omitted keeps its relative order after the named ones, so a
    partial list never silently drops a PRD. The full updated queue is
    returned in the same shape as `GET /queue`.
    """
    await _require_permission(request, 'ralph:queue:write')
    workspace = _require_workspace(supervisor, body.project_id)
    ralph_dir = workspace / '.ralph'
    queue = _read_queue(ralph_dir)
    entries = queue['entries']

    active = [e for e in entries if e.get('status') == 'active']
    pending = [e for e in entries if e.get('status') != 'active']
    active_ids = {e.get('id') for e in active}

    # The active PRD is never reorderable (PRD §7 constraint 4).
    if any(oid in active_ids for oid in body.ordered_ids):
        raise HTTPException(
            400,
            {
                'reason': 'cannot_reorder_active',
                'detail': 'the active PRD cannot be reordered',
            },
        )

    pending_by_id = {e.get('id'): e for e in pending}
    reordered: list[dict] = []
    seen: set = set()
    for oid in body.ordered_ids:
        entry = pending_by_id.get(oid)
        if entry is not None and oid not in seen:
            reordered.append(entry)
            seen.add(oid)
    # Preserve any pending entry the client omitted (defensive — never drop).
    for entry in pending:
        if entry.get('id') not in seen:
            reordered.append(entry)

    queue['entries'] = [*active, *reordered]
    _write_queue(ralph_dir, queue)

    state = _read_json(ralph_dir / 'state.json') or {}
    return {
        'project_id': body.project_id,
        'queue_file': str(ralph_dir / 'queue.json'),
        'version': queue['version'],
        'entries': [
            _enrich_entry(entry, idx + 1)
            for idx, entry in enumerate(queue['entries'])
        ],
        'active_loop_id': state.get('loop_id'),
        'active_loop_status': state.get('status'),
        'auto_advance_enabled': True,
    }


@ralph_router.get('/review')
async def ralph_review(
    request: Request,
    project_id: str = Query(...),
    archive: Optional[str] = Query(None),
    supervisor: RalphSupervisor = Depends(get_supervisor),
) -> dict:
    """List `.ralph-<slug>/` archives, or report on one (PRD §5.2 `/review`).

    With `archive=<slug>` → the `/progress` JSON shape pointed at the archive.
    Without it → the list of available archives.
    """
    await _require_permission(request, 'ralph:read')
    if archive:
        try:
            return await asyncio.to_thread(
                supervisor.run_report, project_id, archive
            )
        except ProjectNotFoundError as exc:
            raise HTTPException(404, str(exc)) from exc
        except SupervisorError as exc:
            raise HTTPException(500, str(exc)) from exc

    workspace = _workspace(supervisor, project_id)
    archives: list[dict] = []
    if workspace.is_dir():
        for arch_dir in sorted(workspace.glob('.ralph-*')):
            if not arch_dir.is_dir():
                continue
            state = _read_json(arch_dir / 'state.json') or {}
            archives.append(
                {
                    'slug': arch_dir.name[len('.ralph-'):],
                    'completed_at': state.get('completed_at')
                    or state.get('last_iter_at'),
                    'tracker_done': int(state.get('completed_tasks', 0) or 0),
                    'tracker_total': int(state.get('total_tasks', 0) or 0),
                    'branch': state.get('branch'),
                }
            )
    return {'project_id': project_id, 'archives': archives}


# --------------------------------------------------------------------------
# SSE plumbing
# --------------------------------------------------------------------------


def _format_sse(event: str, data: dict) -> str:
    """Render one NDJSON event as an SSE `event:`/`data:` frame."""
    return f'event: {event}\ndata: {json.dumps(data)}\n\n'


def _ndjson_to_sse(raw: bytes) -> Optional[str]:
    """Translate one `ralph_stream.sh --json-events` NDJSON line to an SSE frame.

    Returns `None` for blank / unparseable lines (defensive — the stream is
    read-only and a stray line must never break the client).
    """
    line = raw.decode('utf-8', 'replace').strip()
    if not line:
        return None
    try:
        obj = json.loads(line)
    except json.JSONDecodeError:
        return None
    if not isinstance(obj, dict):
        return None
    event = str(obj.get('event', 'message'))
    # A `rollover` into iter-001 is a queue auto-advance, not an in-PRD iter
    # bump — annotate it so the Flutter stream screen can render the
    # "✅ <prev> done → starting <next> 📋" banner (PRD §5.1 ralph-stream.md).
    if (
        event == 'rollover'
        and 'reason' not in obj
        and int(obj.get('next_iter', 0) or 0) == 1
    ):
        obj['reason'] = 'queue_advance'
    return _format_sse(event, obj)


async def _sse_event_stream(
    handle: AsyncIterator[bytes],
    *,
    heartbeat_sec: float = SSE_HEARTBEAT_SEC,
) -> AsyncIterator[str]:
    """Proxy a supervisor stream handle as SSE frames, with idle heartbeats.

    A background pump drains `handle` into a queue so the heartbeat timer is
    decoupled from the (unbounded) pane-capture cadence. On client disconnect
    the generator is cancelled — the `finally` cancels the pump and closes the
    handle, which SIGTERMs the underlying `ralph_stream.sh` subprocess.
    """
    line_queue: asyncio.Queue = asyncio.Queue()
    sentinel = object()

    async def _pump() -> None:
        try:
            async for raw in handle:
                await line_queue.put(raw)
        finally:
            await line_queue.put(sentinel)

    pump_task = asyncio.ensure_future(_pump())
    elapsed = 0.0
    try:
        while True:
            try:
                item = await asyncio.wait_for(
                    line_queue.get(), timeout=heartbeat_sec
                )
            except asyncio.TimeoutError:
                elapsed += heartbeat_sec
                yield _format_sse(
                    'heartbeat',
                    {'at': _utcnow_iso(), 'elapsed_sec': int(elapsed)},
                )
                continue
            if item is sentinel:
                break
            frame = _ndjson_to_sse(item)
            if frame is not None:
                yield frame
    finally:
        pump_task.cancel()
        with contextlib.suppress(BaseException):
            await pump_task
        close = getattr(handle, 'aclose', None)
        if close is not None:
            with contextlib.suppress(BaseException):
                await close()


__all__ = [
    'ralph_router',
    'configure_supervisor',
    'get_supervisor',
    'get_push_dispatcher',
]
