"""Learned-Oracle prediction endpoint (PRD §5.2 / §5.3).

Exposes the hybrid confidence engine (:mod:`openhands.server.oracle.engine`)
over HTTP so the §5.3 Ralph oracle driver can ask "what would THIS user pick,
and how confident are we" before deciding auto-answer vs escalate against
``oracle_autoanswer_confidence_threshold`` (default 0.85).

``POST /api/v1/oracle/predict`` — body is a Ralph clarifying-question round
(``question_text`` + ``options`` [+ optional ``category``/``prd_text``/``stack``]
and any precomputed ``features``); it returns the §5.3 contract
``{predicted, confidence, nearest_refs}``.

**Per-user isolation (PRD §5 / §0.1).** The acting ``user_id`` is taken from
the authenticated JWT ``sub`` ONLY (via :func:`get_user_auth`) — never from the
request body or query string. A ``user_id`` supplied in the body is rejected
with 400 so a caller can't read another user's learned store. The engine and
its on-disk store re-validate the id against a traversal-safe regex, so user A's
predict never touches user B's ``oracle/`` tree.

This router only READS the user's oracle store (it does not record anything);
the resolution/record side lives in the companion ``/api/v1/oracle/record``
endpoint (next tracker task). It is wired into the live app in a later task
(``app.include_router(oracle_router)`` in ``app_server/app.py``).
"""

from __future__ import annotations

from typing import Optional

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.oracle import engine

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
