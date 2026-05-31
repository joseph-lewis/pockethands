"""Hybrid confidence engine for the Learned Oracle (PRD §5.2).

Given a Ralph clarifying question and a ``user_id`` (the JWT ``sub``), this
module predicts the answer the user would pick AND a **calibrated confidence**
that the prediction is right, so the §5.3 driver can decide auto-answer vs
escalate against ``oracle_autoanswer_confidence_threshold`` (default 0.85)::

    predict(user_id, question) -> {
        "predicted":    "<option label / free-text guess>",
        "confidence":   0.0-1.0,        # blended, clamped, calibrated
        "nearest_refs": [ {...}, ... ], # K nearest past decisions (§5.3)
        "meta":         { ... },        # explainable breakdown (feature/recall/…)
    }

The confidence is ``w_f * feature_score + w_r * recall_score`` (PRD §5.2),
clamped to ``[0, 1]`` and then **calibrated** against how often the oracle has
historically agreed with this user (so a stated 0.85 reflects a real ~85%
hit-rate). The two scores:

* **feature_score** — an explainable weighted combination of the deterministic
  §5.1 features from :mod:`server.oracle.features`: ``reversibility`` ↑ →
  confidence ↑ (cheap-to-undo is safe to auto-answer), ``scope`` ↑ →
  confidence ↓ (wide blast radius → ask), ``prd_constrained`` / a
  ``stack_idiomatic_choice`` → ↑, ``risk_reward`` framing → ↓ (the question
  itself flags stakes → ask). Folded with the per-category historical
  agreement rate (the "category base-rate" signal, §5.2) when evidence exists.

* **recall_score** — semantic recall over the user's K nearest past decisions
  (:func:`server.oracle.store.read_decisions`). The new question is embedded,
  each past question is embedded, and the K most-similar are weighted-voted:
  tight + consistent neighbours (high similarity, same chosen option) →
  ``recall_score`` ↑ and ``predicted`` = that consistent choice; sparse or
  contradictory neighbours → ``recall_score`` ↓ (PRD §5.2).

**Cold start** — with ``< COLD_START_MIN`` decisions for a user there is no
recall evidence, so ``recall_score`` is 0 (the blend can never clear the 0.85
gate) AND a conservative :data:`COLD_START_CEILING` caps the confidence. The
``predicted`` falls back to the stateless ``prompts/oracle.md`` resolution
ladder — PRD-implied option, then the stack-idiomatic choice, then the
least-surface-area (first) option — encoded here as deterministic feature
heuristics. This is exactly the "asks MORE while learning" behaviour the user
wanted: the named 0.85 knob is untouched; the ceiling delivers more questions
early and lifts automatically as ``calibration.json`` accrues evidence.

Determinism / dependencies: NOTHING here reads the network or the clock, and
the default embedding is a content-hashed bag-of-tokens (via :mod:`hashlib`,
NOT the salted built-in ``hash()``) so two runs on two hosts produce the same
vectors and the same prediction. An ``embed_fn`` hook lets the Phase-4
embeddings task (PRD: "user's active LLM-profile embedding endpoint if
available, else a local deterministic embedding") inject a real embedder + a
persistent ``oracle/index/`` later WITHOUT touching this engine. Per-user
isolation is inherited from :mod:`server.oracle.store`: ``user_id`` is the JWT
``sub`` ONLY and is re-validated against a traversal-safe regex before any
filesystem read — user A's predict never touches user B's store.
"""
from __future__ import annotations

import hashlib
import math
from typing import Callable, Mapping, Optional, Sequence

from . import calibration as _calibration
from . import features as _features
from .store import InvalidUserId, read_decisions

__all__ = [
    'InvalidUserId',
    'DEFAULT_K',
    'COLD_START_MIN',
    'COLD_START_CEILING',
    'DEFAULT_THRESHOLD',
    'EMBED_DIM',
    'predict',
    'feature_score',
    'recall',
    'local_embed',
    'cosine',
]

# ─── Tunable constants (explainable; safe defaults) ──────────────────────────

#: How many nearest past decisions the semantic recall weighs (PRD §5.2 "K").
DEFAULT_K = 5

#: Below this many recorded decisions for a user, the engine is in COLD START:
#: no recall evidence + a capped ceiling, so it asks more while learning (§5.2).
COLD_START_MIN = 5

#: Conservative confidence ceiling applied during cold start. Sits well below
#: the 0.85 auto-answer default so a cold oracle escalates to the human even
#: when the deterministic features look favourable (PRD §5.2 "asks more early").
COLD_START_CEILING = 0.6

#: ``oracle_autoanswer_confidence_threshold`` default (PRD §0.1). The engine
#: does NOT gate on it itself (the §5.3 driver owns that decision) — it is used
#: only to populate ``meta.would_autoanswer`` for diagnostics/tests.
DEFAULT_THRESHOLD = 0.85

#: Dimensionality of the default local hashing embedding. Small is fine: the
#: signal is "do two questions share vocabulary", not a learned semantic space.
EMBED_DIM = 64

#: Evidence-strength constant for the calibration shrink. The agreement-rate
#: discount is trusted in proportion to ``n / (n + _CALIB_PRIOR_STRENGTH)`` so a
#: handful of scorable resolutions barely adjusts confidence and a long history
#: adjusts it fully. ~10 ≈ "trust the measured hit-rate once we have ~dozens".
_CALIB_PRIOR_STRENGTH = 10.0

# ─── Feature-score weights (each term is a gentle, hand-checkable nudge) ──────

_FEATURE_BASE = 0.40       # neutral starting point before signals move it
_W_REVERSIBILITY = 0.30    # cheap-to-undo → safer to auto-answer (↑)
_W_SCOPE = 0.30            # wide blast radius → ask (↓)
_W_PRD = 0.20             # PRD already implies an answer (↑)
_W_RISK = 0.15            # question flags risk/reward stakes → ask (↓)
_W_IDIOMATIC = 0.10       # a clear stack-idiomatic option exists (↑)

#: How much the per-category historical agreement rate pulls the feature score
#: when evidence for that category exists (the §5.2 "category base-rate" mix).
_BASE_RATE_MIX = 0.40

_ROUND = 4

# Type alias for an embedding function: text -> dense vector.
EmbedFn = Callable[[str], Sequence[float]]


# ─── Small numeric helpers ───────────────────────────────────────────────────

def _clamp01(value: float) -> float:
    if value < 0.0:
        return 0.0
    if value > 1.0:
        return 1.0
    return value


_WORD_RE = _features._WORD_RE  # reuse the exact tokenisation the features use


def _tokens(text: object) -> list[str]:
    if not isinstance(text, str) or not text:
        return []
    return _WORD_RE.findall(text.lower())


def local_embed(text: str, dim: int = EMBED_DIM) -> list[float]:
    """Deterministic, dependency-free bag-of-tokens embedding of ``text``.

    Each token is hashed (MD5, so the bucket is stable across processes/hosts —
    the built-in ``hash()`` is per-process salted and would make recall
    non-reproducible) into one of ``dim`` buckets and contributes a unit of
    term-frequency; the resulting vector is L2-normalised so a dot product with
    another :func:`local_embed` vector is a cosine similarity in ``[0, 1]``.
    An empty / non-string input returns the zero vector (similarity 0 to all).

    This is the fallback embedder. The Phase-4 embeddings task swaps in the
    user's LLM-profile embedding endpoint via the ``embed_fn`` hook on
    :func:`predict` without changing any engine logic.
    """
    vec = [0.0] * dim
    for tok in _tokens(text):
        h = int(hashlib.md5(tok.encode('utf-8')).hexdigest(), 16)
        vec[h % dim] += 1.0
    norm = math.sqrt(sum(v * v for v in vec))
    if norm == 0.0:
        return vec
    return [v / norm for v in vec]


def cosine(a: Sequence[float], b: Sequence[float]) -> float:
    """Cosine similarity of two vectors; 0.0 if either is empty/zero/mismatched.

    Robust to vectors of differing length (compares the shared prefix) and to
    a non-normalised ``embed_fn`` output (it normalises here), so a custom
    embedder injected via :func:`predict` need not pre-normalise.
    """
    n = min(len(a), len(b))
    if n == 0:
        return 0.0
    dot = na = nb = 0.0
    for i in range(n):
        av = float(a[i])
        bv = float(b[i])
        dot += av * bv
        na += av * av
        nb += bv * bv
    if na == 0.0 or nb == 0.0:
        return 0.0
    return dot / (math.sqrt(na) * math.sqrt(nb))


# ─── Question-input normalisation ────────────────────────────────────────────

def _question_fields(question: object) -> tuple[str, object, Optional[str]]:
    """Pull ``(question_text, options, category)`` from a flexible input.

    Accepts a Mapping (the §5.1 record shape, or a parsed question round) or a
    bare string. Recognises ``question_text`` | ``text`` | ``prompt`` |
    ``question`` for the text and ``options`` | ``options_presented`` for the
    options; ``category`` is read if present, else classified downstream.
    """
    if isinstance(question, Mapping):
        text = (
            question.get('question_text')
            or question.get('text')
            or question.get('prompt')
            or question.get('question')
            or ''
        )
        options = question.get('options')
        if options is None:
            options = question.get('options_presented')
        category = question.get('category')
        return (text if isinstance(text, str) else str(text)), options, (
            category if isinstance(category, str) else None
        )
    return (question if isinstance(question, str) else str(question or '')), None, None


def _option_labels(options: object) -> list[str]:
    """Ordered list of option labels (for the least-surface-area fallback)."""
    return [o['label'] for o in _features._normalize_options(options) if o.get('label')]


def _chosen_of(record: Mapping) -> Optional[str]:
    """The human/oracle-chosen option of a past decision record, or ``None``.

    Prefers ``answer.chosen`` (the §5.1 schema); falls back to a top-level
    ``chosen``. Empty / non-string choices collapse to ``None`` so a record
    with no usable ground truth simply doesn't vote.
    """
    answer = record.get('answer')
    chosen = answer.get('chosen') if isinstance(answer, Mapping) else None
    if not isinstance(chosen, str) or not chosen:
        chosen = record.get('chosen')
    return chosen if isinstance(chosen, str) and chosen else None


# ─── Feature score (PRD §5.2 feature signals) ────────────────────────────────

def feature_score(
    features_block: Mapping,
    category_agreement_rate: Optional[float] = None,
) -> float:
    """Blend the deterministic §5.1 ``features`` into a ``[0, 1]`` confidence.

    Each signal is a small, hand-verifiable nudge off :data:`_FEATURE_BASE`:
    reversibility/PRD-constrained/idiomatic raise it (safe to auto-answer),
    scope/risk-reward lower it (ask). When a per-category historical agreement
    rate is supplied (evidence exists), it is mixed in as the §5.2 "category
    base-rate" — a category the user agrees with 95% of the time lifts the
    base confidence. ``None`` means no evidence yet → feature signals alone.
    """
    rev = _as_float(features_block.get('reversibility'), 0.5)
    sc = _as_float(features_block.get('scope'), 0.3)
    rr = _as_float(features_block.get('risk_reward'), 0.0)
    prd = 1.0 if features_block.get('prd_constrained') else 0.0
    idiom = 1.0 if features_block.get('stack_idiomatic_choice') else 0.0

    raw = (
        _FEATURE_BASE
        + _W_REVERSIBILITY * rev
        - _W_SCOPE * sc
        + _W_PRD * prd
        - _W_RISK * rr
        + _W_IDIOMATIC * idiom
    )
    score = _clamp01(raw)
    if category_agreement_rate is not None:
        score = _clamp01(
            _BASE_RATE_MIX * float(category_agreement_rate)
            + (1.0 - _BASE_RATE_MIX) * score
        )
    return score


def _as_float(value: object, default: float) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return default
    return float(value)


def _safe_rate(value: object) -> Optional[float]:
    """Coerce a persisted agreement-rate to a ``[0, 1]`` float, else ``None``.

    ``calibration.json`` is loaded from disk; a corrupt / partially-written
    file could carry a non-numeric ``agreement_rate``. This guards the
    ``float(rate)`` casts in :func:`feature_score` / :func:`_calibrate` so a
    malformed rate degrades to "no evidence" (``None``) instead of raising at
    prediction time — a learning-log read must never crash the loop.
    """
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return _clamp01(float(value))


def _safe_count(value: object) -> int:
    """Coerce a persisted count (``n``) to a non-negative int, else ``0``."""
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return 0
    return value


# ─── Semantic recall (PRD §5.2) ──────────────────────────────────────────────

def recall(
    question_text: str,
    decisions: Sequence[Mapping],
    k: int = DEFAULT_K,
    embed_fn: Optional[EmbedFn] = None,
) -> dict:
    """Weighted K-nearest-neighbour recall over a user's past decisions.

    Embeds ``question_text`` and each past question, ranks by cosine
    similarity, and weighted-votes the top ``k`` neighbours' chosen options
    (weight = similarity). Returns::

        {
          "winner":       "<consistent neighbour choice>" | None,
          "recall_score": 0.0-1.0,   # mean_topk_similarity * winner_consistency
          "refs":         [ {id, ts, project_id, question_text, category,
                             chosen, similarity}, ... ],  # top-k, sim-desc
        }

    ``recall_score`` is high only when neighbours are BOTH tight (high mean
    similarity) AND consistent (most of the similarity mass agrees on one
    option); sparse or contradictory neighbours drive it toward 0 (PRD §5.2).
    With no decisions it returns ``winner=None, recall_score=0.0, refs=[]``.
    """
    embed = embed_fn or local_embed
    if not decisions:
        return {'winner': None, 'recall_score': 0.0, 'refs': []}

    qv = embed(question_text)
    scored: list[tuple[float, Mapping]] = []
    for rec in decisions:
        if not isinstance(rec, Mapping):
            continue
        qt = rec.get('question_text')
        if not isinstance(qt, str) or not qt:
            continue
        scored.append((cosine(qv, embed(qt)), rec))
    if not scored:
        return {'winner': None, 'recall_score': 0.0, 'refs': []}

    # Stable order: similarity desc, then question_text asc as a deterministic
    # tie-break so equal-similarity neighbours rank reproducibly.
    scored.sort(key=lambda sr: (-sr[0], str(sr[1].get('question_text', ''))))
    top = scored[: max(1, k)]

    tally: dict[str, float] = {}
    sim_mass = 0.0
    for sim, rec in top:
        w = max(sim, 0.0)
        sim_mass += w
        chosen = _chosen_of(rec)
        if chosen is not None and w > 0.0:
            tally[chosen] = tally.get(chosen, 0.0) + w

    mean_sim = sum(max(s, 0.0) for s, _ in top) / len(top)
    refs = [_make_ref(sim, rec) for sim, rec in top]

    if not tally or sim_mass <= 0.0:
        return {'winner': None, 'recall_score': 0.0, 'refs': refs}

    # Winner = most similarity-weighted choice; lexicographic tie-break for
    # determinism. Consistency = its share of the total similarity mass.
    winner = sorted(tally.items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
    consistency = tally[winner] / sim_mass
    recall_score = _clamp01(mean_sim * consistency)
    return {'winner': winner, 'recall_score': recall_score, 'refs': refs}


def _make_ref(similarity: float, record: Mapping) -> dict:
    """Project a past decision into a compact ``nearest_refs`` entry (§5.3).

    These are injected as ``<USER_PAST_DECISIONS>`` into ``prompts/oracle.md``
    so the LLM-side reasoning sees the user's style — keep the user-facing
    text fields, drop the heavy feature/embedding internals.
    """
    return {
        'id': record.get('id'),
        'ts': record.get('ts'),
        'project_id': record.get('project_id'),
        'question_text': record.get('question_text'),
        'category': record.get('category'),
        'chosen': _chosen_of(record),
        'similarity': round(max(0.0, float(similarity)), _ROUND),
    }


# ─── The engine entry point ──────────────────────────────────────────────────

def predict(
    user_id: str,
    question: object,
    *,
    prd_text: object = None,
    stack: object = None,
    embed_fn: Optional[EmbedFn] = None,
    k: int = DEFAULT_K,
    cold_start_min: int = COLD_START_MIN,
    threshold: float = DEFAULT_THRESHOLD,
) -> dict:
    """Predict the user's answer + a calibrated confidence (PRD §5.2).

    ``question`` may be the §5.1 question dict (``question_text`` + ``options``
    [+ ``category``]) or a bare string. ``prd_text`` / ``stack`` feed the
    deterministic feature extraction. ``embed_fn`` overrides the default local
    embedder (the hook for the Phase-4 embeddings task). Returns the §5.3
    contract ``{predicted, confidence, nearest_refs}`` plus a ``meta`` block
    that explains every term (feature/recall scores, weights, cold-start flag,
    calibration factor) for auditability and the §5.2 tests.

    The flow:

    1. Extract the §5.1 ``features`` + ``category`` (deterministic, pure).
    2. ``feature_score`` from those features + the per-category agreement rate.
    3. ``recall`` over this user's K nearest past decisions → ``recall_score``
       + a predicted neighbour choice.
    4. ``blended = w_f*feature_score + w_r*recall_score`` (weights from the
       user's ``calibration.json``), clamped to ``[0, 1]``.
    5. **Calibrate**: discount ``blended`` by the user's historical
       oracle-vs-human agreement rate, trusted in proportion to evidence, so a
       returned 0.85 reflects a real ~85% hit-rate.
    6. **Cold start** (``< cold_start_min`` decisions): cap at
       :data:`COLD_START_CEILING` and predict from the stateless oracle ladder.

    Raises :class:`store.InvalidUserId` for a malformed ``user_id`` (the path
    is re-validated inside :func:`store.read_decisions`).
    """
    question_text, options, given_category = _question_fields(question)

    # 1. Deterministic features + category (§5.1).
    extracted = _features.extract(question_text, options, prd_text, stack)
    fblock = extracted['features']
    category = given_category or extracted['category']

    # Per-user calibration (loaded once: weights + agreement evidence).
    cal = _calibration.load(user_id)
    weights = cal.get('weights') or {}
    w_f, w_r = _normalise_weights(weights.get('w_f'), weights.get('w_r'))
    overall = cal.get('overall') or {}
    n_scorable = _safe_count(overall.get('n'))
    overall_rate = _safe_rate(overall.get('agreement_rate'))
    cat_bucket = (cal.get('per_category') or {}).get(category) or {}
    cat_rate = _safe_rate(cat_bucket.get('agreement_rate'))

    # 2. Feature score (folds the per-category base rate when evidence exists).
    f_score = feature_score(fblock, cat_rate)

    # 3. Semantic recall over the user's own past decisions.
    decisions = read_decisions(user_id)
    n_decisions = len(decisions)
    rcl = recall(question_text, decisions, k=k, embed_fn=embed_fn)
    r_score = rcl['recall_score']

    # 4. Blend.
    blended = _clamp01(w_f * f_score + w_r * r_score)

    # 5. Calibrate: discount by the user's historical agreement, trusted in
    #    proportion to how much scorable evidence backs it.
    calibrated, calib_factor = _calibrate(blended, overall_rate, n_scorable)

    # 6. Cold start: cap + stateless-ladder prediction.
    cold_start = n_decisions < cold_start_min
    if cold_start:
        confidence = min(calibrated, COLD_START_CEILING)
        predicted = _cold_start_prediction(fblock, options, prd_text)
        recall_applicable: Optional[bool] = None
    else:
        confidence = calibrated
        predicted, recall_applicable = _resolve_warm_prediction(
            rcl['winner'], fblock, options, prd_text
        )

    confidence = round(_clamp01(confidence), _ROUND)
    return {
        'predicted': predicted,
        'confidence': confidence,
        'nearest_refs': rcl['refs'],
        'meta': {
            'category': category,
            'features': fblock,
            'feature_score': round(f_score, _ROUND),
            'recall_score': round(r_score, _ROUND),
            'blended': round(blended, _ROUND),
            'calibrated': round(calibrated, _ROUND),
            'calibration_factor': round(calib_factor, _ROUND),
            'weights': {'w_f': round(w_f, _ROUND), 'w_r': round(w_r, _ROUND)},
            'cold_start': cold_start,
            'recall_winner_applicable': recall_applicable,
            'n_decisions': n_decisions,
            'n_scorable': n_scorable,
            'overall_agreement_rate': overall_rate,
            'category_agreement_rate': cat_rate,
            'threshold': threshold,
            'would_autoanswer': confidence >= threshold,
        },
    }


# ─── Blend / calibration / cold-start internals ──────────────────────────────

def _normalise_weights(w_f: object, w_r: object) -> tuple[float, float]:
    """Coerce + normalise the blend weights to sum to 1 (defaults 0.5/0.5).

    A missing, non-numeric, or all-zero pair collapses to an even split so the
    blend is always a proper convex combination regardless of what an operator
    wrote into ``calibration.json``.
    """
    f = w_f if isinstance(w_f, (int, float)) and not isinstance(w_f, bool) else None
    r = w_r if isinstance(w_r, (int, float)) and not isinstance(w_r, bool) else None
    f = float(f) if f is not None and f >= 0 else 0.5
    r = float(r) if r is not None and r >= 0 else 0.5
    total = f + r
    if total <= 0.0:
        return 0.5, 0.5
    return f / total, r / total


def _calibrate(
    blended: float,
    overall_rate: Optional[float],
    n_scorable: int,
) -> tuple[float, float]:
    """Discount ``blended`` toward the user's empirical hit-rate (§5.2).

    The historical agreement rate IS the measured probability the oracle's
    prediction is correct, so a well-calibrated confidence should be scaled by
    it — but only as far as the evidence justifies. The discount factor
    interpolates from 1.0 (no adjustment) toward ``overall_rate`` with
    ``trust = n / (n + _CALIB_PRIOR_STRENGTH)``::

        factor = (1 - trust) * 1.0 + trust * overall_rate
        calibrated = clamp01(blended * factor)

    With no scorable evidence the factor is 1.0 (the cold-start ceiling does the
    conservative work instead); with a long history of, say, 90% agreement the
    confidence is shaved ~10%, and an oracle that has only agreed 50% of the
    time (i.e. is guessing) sees its confidence roughly halved — which forces
    it back under the auto-answer threshold until it earns trust. Returns
    ``(calibrated, factor)`` so callers/tests can see the adjustment.
    """
    if overall_rate is None or n_scorable <= 0:
        return blended, 1.0
    trust = n_scorable / (n_scorable + _CALIB_PRIOR_STRENGTH)
    factor = (1.0 - trust) * 1.0 + trust * _clamp01(float(overall_rate))
    return _clamp01(blended * factor), factor


def _cold_start_prediction(
    features_block: Mapping,
    options: object,
    prd_text: object = None,
) -> str:
    """Best-guess answer from the stateless ``prompts/oracle.md`` ladder.

    Encodes the oracle's documented resolution order (``prompts/oracle.md`` §
    "Decision principles") when there is no recall evidence, applied to the
    OFFERED options so the guess is always presentable for THIS question:

    1. **Stack idioms win** — a clear ``stack_idiomatic_choice`` (§3 rung 2).
    2. **PRD wins** — the first option the PRD text actually implies, found by
       running the deterministic :func:`features.prd_constrained` overlap test
       per option (§3 rung 1). (Idiom is checked first only because it names an
       exact option; when both fire they typically agree.)
    3. **Minimal scope wins** — the least-surface-area choice, i.e. the FIRST
       offered option (§3 rung 4), as the final tiebreak.

    Returns ``""`` when no options exist (the caller may still emit a
    low-confidence escalation with no concrete guess).
    """
    idiomatic = features_block.get('stack_idiomatic_choice')
    if isinstance(idiomatic, str) and idiomatic:
        return idiomatic
    norm = _features._normalize_options(options)
    if not norm:
        return ''
    if prd_text:
        for opt in norm:
            # prd_constrained tests whether an option's tokens overlap the PRD;
            # pass a single-option list to find the FIRST PRD-implied option.
            if _features.prd_constrained(opt['label'], [opt], prd_text):
                return opt['label']
    return norm[0]['label']


def _resolve_warm_prediction(
    winner: Optional[str],
    features_block: Mapping,
    options: object,
    prd_text: object = None,
) -> tuple[str, Optional[bool]]:
    """Resolve the warm-path prediction, keeping it applicable to ``options``.

    A recalled ``winner`` is the option label a tight, consistent set of past
    decisions agreed on — but a semantically-similar PAST question may have
    used different option labels than the CURRENT one. Returning such a label
    would hand the §5.3 driver a ``predicted`` it cannot present or apply. So:

    * no winner → fall back to the stateless ladder (``recall_applicable`` =
      ``None``: recall produced nothing to apply);
    * winner present and either there are no current options OR it matches one
      → use it (``True``);
    * winner present but NOT among the current options → discard it and fall
      back to the stateless ladder (``False``), so the prediction is always
      something the caller can actually act on.
    """
    if not winner:
        return _cold_start_prediction(features_block, options, prd_text), None
    labels = _option_labels(options)
    if labels and winner not in labels:
        return _cold_start_prediction(features_block, options, prd_text), False
    return winner, True
