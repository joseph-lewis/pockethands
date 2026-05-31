"""Learned-Oracle prediction endpoint (PRD §5.2 / §5.3).

Exposes the hybrid confidence engine (:mod:`openhands.server.oracle.engine`)
over HTTP so the §5.3 Ralph oracle driver can ask "what would THIS user pick,
and how confident are we" before deciding auto-answer vs escalate against
``oracle_autoanswer_confidence_threshold`` (default 0.85).

``POST /api/v1/oracle/predict`` — body is a Ralph clarifying-question round
(``question_text`` + ``options`` [+ optional ``category``/``prd_text``/``stack``]
and any precomputed ``features``); it returns the §5.3 contract
``{predicted, confidence, nearest_refs}``.

``POST /api/v1/oracle/record`` — body is a *resolved* clarifying question
(oracle-auto-answered OR human-answered). It builds the §5.1 decision record
(deriving ``category``/``features`` when not supplied), appends it to the
caller's append-only ``decisions.jsonl``, and folds it into the rolling
``calibration.json`` (``calibration.update``). This is the learning side of
the loop: it is what grows the per-user recall history + recalibrates the
confidence the ``/predict`` engine emits.

**Per-user isolation (PRD §5 / §0.1).** The acting ``user_id`` is taken from
the authenticated JWT ``sub`` ONLY (via :func:`get_user_auth`) — never from the
request body or query string. A ``user_id`` supplied in the body is rejected
with 400 so a caller can't read another user's learned store. The engine and
its on-disk store re-validate the id against a traversal-safe regex, so user A's
predict never touches user B's ``oracle/`` tree.

``/predict`` only READS the user's oracle store; ``/record`` is the only
write side, and both derive the acting ``user_id`` from the JWT ``sub`` ONLY.
This router is wired into the live app in a later task
(``app.include_router(oracle_router)`` in ``app_server/app.py``).
"""

from __future__ import annotations

import uuid
from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.oracle import calibration as oracle_calibration
from openhands.server.oracle import engine
from openhands.server.oracle import features as oracle_features
from openhands.server.oracle import store as oracle_store

oracle_router = APIRouter(prefix='/api/v1/oracle', tags=['oracle'])


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's canonical ``user_id`` from the JWT ``sub`` ONLY.

    Mirrors the pattern used by ``server/routes/ralph.py``: pull the per-request
    :class:`UserAuth`, read its ``get_user_id()`` (the validated JWT ``sub``),
    and reject an unauthenticated/identity-less caller with 401. The returned id
    is the ONLY thing that selects which per-user oracle store is read.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status_code=401, detail='Missing user identity')
    return user_id


class OraclePredictRequest(BaseModel):
    """A single clarifying question to predict an answer for (PRD §5.1 shape).

    Extra fields on an incoming question round (``round_id``, ``type``, …) are
    ignored, so the §5.3 driver can post a fuller round object verbatim. The
    deterministic ``features`` block is recomputed by the engine from the
    question text/options regardless of any client-supplied ``features`` (kept
    in the schema only so posting "question round + features" does not 422).
    """

    question_text: str = ''
    options: Optional[list] = None
    category: Optional[str] = None
    prd_text: Optional[str] = None
    stack: Optional[str] = None
    features: Optional[dict] = None
    # Accepted only to be explicitly REJECTED — the acting identity is the JWT
    # sub, never a body value (PRD §5 isolation). See the handler's 400 below.
    user_id: Optional[str] = None


@oracle_router.post('/predict')
async def oracle_predict(request: Request, body: OraclePredictRequest) -> dict:
    """Predict the user's answer + a calibrated confidence for one question.

    Returns the §5.3 contract ``{predicted, confidence, nearest_refs}``. The
    confidence is the engine's blended/calibrated score (PRD §5.2); the §5.3
    driver compares it to the user's auto-answer threshold to decide whether to
    auto-answer with ``predicted`` or escalate. ``nearest_refs`` are the user's
    K most-similar past decisions (PRD §5.3) for the LLM-side prompt context.
    """
    user_id = await _require_user_id(request)

    # Isolation guard: the acting user is the JWT sub ONLY (PRD §5). A body
    # user_id is never honoured — reject it so it can't be mistaken for intent
    # to predict against another user's store.
    if body.user_id is not None:
        raise HTTPException(
            status_code=400,
            detail='user_id must not be supplied in the body; it is derived '
            'from the authenticated token',
        )

    question: dict = {
        'question_text': body.question_text,
        'options': body.options,
    }
    if body.category:
        question['category'] = body.category

    try:
        result = engine.predict(
            user_id,
            question,
            prd_text=body.prd_text,
            stack=body.stack,
        )
    except engine.InvalidUserId as exc:
        # The store rejected the (token-derived) id as malformed/unsafe.
        raise HTTPException(status_code=400, detail=f'invalid user identity: {exc}')

    return {
        'predicted': result['predicted'],
        'confidence': result['confidence'],
        'nearest_refs': result['nearest_refs'],
    }


#: Permitted ground-truth sources for a resolved decision (PRD §5.1
#: ``answered_by``). ``oracle`` = the engine auto-answered above its threshold;
#: ``human`` = a person supplied the answer (the gold training signal).
_ANSWERED_BY = ('oracle', 'human')


class OracleRecordRequest(BaseModel):
    """A *resolved* clarifying question to append to the user's store (§5.1).

    Mirrors the §5.1 decision-record shape. ``question_text`` (+ optional
    ``options_presented``) is required to derive ``category``/``features`` when
    the caller does not supply them; everything else is optional so both the
    auto-answer path (``answered_by='oracle'``) and the human-answer path
    (``answered_by='human'``) can post the same envelope. ``id``/``ts`` are
    generated server-side when omitted. ``prd_text``/``stack`` are read only to
    derive features and are NOT persisted verbatim.
    """

    question_text: str = ''
    options_presented: Optional[list] = None
    category: Optional[str] = None
    features: Optional[dict] = None
    answer: Optional[dict] = None  # {chosen, free_text}
    answered_by: str = ''
    oracle_predicted: Optional[str] = None
    oracle_confidence: Optional[float] = None
    human_overrode: Optional[bool] = None
    project_id: Optional[str] = None
    embedding_ref: Optional[str] = None
    id: Optional[str] = None
    ts: Optional[str] = None
    # Feature-derivation context only (used when ``features`` is absent).
    prd_text: Optional[str] = None
    stack: Optional[str] = None
    # Accepted only to be explicitly REJECTED (PRD §5 isolation) — see handler.
    user_id: Optional[str] = None


def _normalise_answer(answer: object) -> dict:
    """Coerce the request ``answer`` into the §5.1 ``{chosen, free_text}`` shape.

    ``chosen`` is the selected option label (a string) or ``None``; ``free_text``
    is the always-available "Other" free-text row (§4) or ``None``. A non-dict
    body collapses to both-``None`` so an oracle auto-answer that only carried a
    prediction still records a well-formed (if empty) answer block.
    """
    if not isinstance(answer, dict):
        return {'chosen': None, 'free_text': None}
    chosen = answer.get('chosen')
    free_text = answer.get('free_text')
    return {
        'chosen': chosen if isinstance(chosen, str) else None,
        'free_text': free_text if isinstance(free_text, str) else None,
    }


@oracle_router.post('/record')
async def oracle_record(request: Request, body: OracleRecordRequest) -> dict:
    """Append a resolved decision + fold it into the user's calibration (§5.1/§5.2).

    Called by the §5.3 oracle driver after EVERY resolution (auto OR human):
    it persists the §5.1 record to the caller's append-only ``decisions.jsonl``
    (growing the recall history ``/predict`` reads) and runs
    ``calibration.update`` so the per-category agreement rate + Brier score —
    and thus the calibrated confidence the engine emits — reflect the new
    oracle-vs-human outcome. ``answered_by``, ``oracle_predicted``,
    ``oracle_confidence`` and ``human_overrode`` are persisted verbatim; the
    last is the gold training signal (§5.1).

    Returns ``{ok, id, calibration}`` where ``calibration`` is a small summary
    of the just-updated stats for this record's category.
    """
    user_id = await _require_user_id(request)

    # Isolation guard (PRD §5): the acting user is the JWT sub ONLY. A body
    # user_id is never honoured — reject it so a caller can't write into
    # another user's learned store.
    if body.user_id is not None:
        raise HTTPException(
            status_code=400,
            detail='user_id must not be supplied in the body; it is derived '
            'from the authenticated token',
        )

    if body.answered_by not in _ANSWERED_BY:
        raise HTTPException(
            status_code=400,
            detail=f'answered_by must be one of {_ANSWERED_BY}; '
            f'got {body.answered_by!r}',
        )

    options = body.options_presented if isinstance(body.options_presented, list) else []

    # Derive category/features deterministically when the caller omits them so
    # calibration buckets + recall are populated even for a thin record.
    category = body.category
    if not category:
        category = oracle_features.classify_category(body.question_text, options)
    features_block = body.features
    if not isinstance(features_block, dict):
        features_block = oracle_features.extract_features(
            body.question_text, options, body.prd_text, body.stack
        )

    ts = body.ts or datetime.now(timezone.utc).isoformat()
    record_id = body.id or f'dec_{uuid.uuid4().hex}'

    # For an oracle auto-answer the *resolved* answer IS the oracle's pick, so
    # if the caller didn't echo it back in ``answer.chosen`` fall back to
    # ``oracle_predicted``. Without this an auto-path record would persist a
    # null answer and contribute nothing to recall/calibration (PRD §5.1: the
    # record must carry the resolved decision for BOTH auto and human paths).
    answer_block = _normalise_answer(body.answer)
    if (
        body.answered_by == 'oracle'
        and answer_block['chosen'] is None
        and isinstance(body.oracle_predicted, str)
        and body.oracle_predicted
    ):
        answer_block['chosen'] = body.oracle_predicted

    record: dict = {
        'id': record_id,
        'ts': ts,
        'project_id': body.project_id,
        'question_text': body.question_text,
        'category': category,
        'options_presented': [str(o) for o in options],
        'features': features_block,
        'answer': answer_block,
        'answered_by': body.answered_by,
        'oracle_predicted': body.oracle_predicted,
        'oracle_confidence': body.oracle_confidence,
        'human_overrode': body.human_overrode,
        'embedding_ref': body.embedding_ref,
    }

    try:
        oracle_store.append_decision(user_id, record)
        cal = oracle_calibration.update(user_id, record, ts=ts)
    except oracle_store.InvalidUserId as exc:
        # The store rejected the (token-derived) id as malformed/unsafe.
        raise HTTPException(status_code=400, detail=f'invalid user identity: {exc}')

    overall = cal.get('overall', {}) if isinstance(cal, dict) else {}
    per_cat = cal.get('per_category', {}) if isinstance(cal, dict) else {}
    cat_bucket = per_cat.get(category, {}) if isinstance(per_cat, dict) else {}

    return {
        'ok': True,
        'id': record_id,
        'calibration': {
            'category': category,
            'overall_agreement_rate': overall.get('agreement_rate'),
            'category_agreement_rate': cat_bucket.get('agreement_rate'),
            'overall_brier': overall.get('brier'),
            'resolved': overall.get('resolved'),
        },
    }
