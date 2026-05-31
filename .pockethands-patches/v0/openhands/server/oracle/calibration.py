"""Rolling confidence-calibration stats for the Learned Oracle (PRD §5.2).

The hybrid confidence engine (``engine.py``, PRD §5.2) blends a feature
score with a semantic-recall score and then **calibrates** the raw blend
against how well the oracle has historically agreed with the human for
THIS user, so that "0.85" actually means "~85% likely the answer the human
would have picked". This module owns that historical record::

    <users_root>/<user_id>/oracle/calibration.json

It tracks, per user and per §5.1 ``category``:

* **agreement rate** — of the resolutions where the oracle made a
  prediction AND a human supplied the ground-truth answer, the fraction
  where the oracle's prediction matched the human (i.e. ``human_overrode``
  was false). This is the per-category base-rate signal §5.2 feeds back
  into the feature score (``naming`` questions the user agrees with 95% of
  the time → high base confidence).
* **Brier score** — the mean of ``(oracle_confidence - outcome)**2`` over
  those same scorable resolutions, where ``outcome`` is 1 when the oracle
  was correct and 0 when the human overrode it. Brier is the calibration
  yard-stick: it is low only when the confidences the oracle *emitted* lined
  up with the rate it was *actually* right, so the engine can tighten or
  loosen its ceiling from real evidence rather than a guess.

It also persists the tunable blend **weights** (``w_f`` / ``w_r``, PRD §5.2)
so an operator (or a future self-tuning step) can adjust the feature-vs-recall
mix without touching code; ``update`` / ``recompute`` NEVER clobber
operator-set weights — they only ever recompute the count-derived stats.

Isolation (PRD §5, §1.1, AGENTS.md rule 3) is inherited from
:mod:`server.oracle.store`: the per-user path is derived from
:func:`store.decisions_path` (which validates the JWT-``sub``-shaped
``user_id`` against a traversal-safe regex BEFORE any path concatenation),
so two users never share a ``calibration.json`` and a malformed id fails
fast with :class:`store.InvalidUserId`.

Concurrency / durability: a read-modify-write of ``calibration.json`` is
serialised under ``LOCK_EX`` held on a sidecar ``calibration.json.lock``
(locking the data file directly would race the atomic rename below), and the
new contents are written to a temp file, ``fsync``'d, then ``os.replace``'d
into place — an atomic swap, so a crash mid-write leaves the prior stats
intact and the file is never observed half-written. The persisted
``/.openhands`` bind-mount holds it across container restarts.

This module is the only writer of ``calibration.json``; nothing here reads
the network or imports a wire schema. ``update`` accepts a plain decision
``dict`` (the §5.1 record :mod:`store` persists) and is tolerant of missing
or malformed fields — a learning log must never crash the loop that feeds it.
"""
from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
from typing import Iterable, Mapping, Optional

from .features import CATEGORIES
from .store import InvalidUserId, decisions_path

__all__ = [
    'InvalidUserId',
    'DEFAULT_WEIGHTS',
    'CALIBRATION_FILENAME',
    'CALIBRATION_VERSION',
    'calibration_path',
    'default_calibration',
    'load',
    'update',
    'recompute',
    'category_agreement_rate',
    'overall_agreement_rate',
]

#: File-name of the rolling calibration stats inside each user's ``oracle/``.
CALIBRATION_FILENAME = 'calibration.json'

#: Schema version stamped into the file so a future migration can detect old
#: shapes. Bump only on a breaking layout change.
CALIBRATION_VERSION = 1

#: Default blend weights for ``confidence = w_f*feature_score + w_r*recall_score``
#: (PRD §5.2). Seeded on first write; preserved verbatim across updates so an
#: operator's tuning is never silently reset by a recompute.
DEFAULT_WEIGHTS = {'w_f': 0.5, 'w_r': 0.5}

#: Owner-only perms on first-time creation (mirrors ``store``).
_USER_DIR_MODE = 0o700
_FILE_MODE = 0o600

#: Round derived floats so the serialised JSON is byte-stable across hosts.
_ROUND = 6


# ─── Paths ──────────────────────────────────────────────────────────────────

def calibration_path(user_id: str) -> Path:
    """Absolute path to this user's ``calibration.json`` (validated).

    Derived from :func:`store.decisions_path` so the ``user_id`` passes the
    same traversal-safe validation and the file lands in the SAME per-user
    ``oracle/`` directory as ``decisions.jsonl``. Raises
    :class:`store.InvalidUserId` for a malformed ``user_id``.
    """
    return decisions_path(user_id).parent / CALIBRATION_FILENAME


def _lock_path(user_id: str) -> Path:
    return decisions_path(user_id).parent / (CALIBRATION_FILENAME + '.lock')


# ─── Blank / default structures ──────────────────────────────────────────────

def _blank_bucket() -> dict:
    """A fresh per-category (or overall) stats bucket with no data yet.

    ``agreement_rate`` / ``brier`` are ``None`` (not ``0.0``) until at least
    one *scorable* resolution lands, so the engine can tell "no evidence yet →
    use the cold-start ceiling" apart from "measured 0% agreement".
    """
    return {
        'resolved': 0,        # every resolution folded in (scorable or not)
        'n': 0,               # scorable resolutions (oracle predicted + human truth)
        'agreements': 0,      # scorable resolutions where the oracle was right
        'agreement_rate': None,
        'brier_sum': 0.0,
        'brier': None,
    }


def default_calibration(user_id: str, ts: Optional[str] = None) -> dict:
    """Return a fresh, zeroed calibration document for ``user_id``.

    Validates ``user_id`` (via :func:`calibration_path`) so callers get the
    same fail-fast behaviour whether or not the file exists yet. Pre-seeds a
    bucket for every :data:`~server.oracle.features.CATEGORIES` entry so the
    serialised shape is predictable.
    """
    calibration_path(user_id)  # validation side-effect only
    return {
        'version': CALIBRATION_VERSION,
        'user_id': user_id,
        'updated_at': ts,
        'weights': dict(DEFAULT_WEIGHTS),
        'overall': _blank_bucket(),
        'per_category': {cat: _blank_bucket() for cat in CATEGORIES},
    }


# ─── Record scoring (pure) ───────────────────────────────────────────────────

def _clamp01(value: float) -> float:
    if value < 0.0:
        return 0.0
    if value > 1.0:
        return 1.0
    return value


def _category_of(record: Mapping) -> str:
    """The record's §5.1 ``category``, falling back to ``other``."""
    cat = record.get('category')
    return cat if cat in CATEGORIES else 'other'


def _scorable(record: Mapping) -> bool:
    """True when this resolution carries BOTH an oracle prediction and human
    ground truth, i.e. it can be scored for agreement / Brier.

    A pure oracle auto-answer (``answered_by == "oracle"`` with no human in
    the loop) has no ground truth to compare against, so it is folded into
    ``resolved`` only — never into ``n``/``agreements``/``brier``. The signal
    we calibrate on is exactly the oracle-vs-human pairs (§5.1: ``human_overrode``
    is the gold training signal).
    """
    pred = record.get('oracle_predicted')
    if not isinstance(pred, str) or not pred:
        return False
    if record.get('answered_by') == 'human':
        return True
    # ``human_overrode`` is only meaningful when a human supplied the answer;
    # accept it as evidence of a human comparison even if ``answered_by`` is
    # absent (older / partial records).
    return isinstance(record.get('human_overrode'), bool)


def _oracle_correct(record: Mapping) -> bool:
    """Whether the oracle's prediction matched the human's answer.

    Prefers the explicit ``human_overrode`` flag (``correct = not overrode``);
    falls back to comparing ``oracle_predicted`` against ``answer.chosen`` when
    the flag is absent.
    """
    overrode = record.get('human_overrode')
    if isinstance(overrode, bool):
        return not overrode
    pred = record.get('oracle_predicted')
    answer = record.get('answer')
    chosen = answer.get('chosen') if isinstance(answer, Mapping) else None
    return chosen is not None and pred == chosen


def _confidence(record: Mapping) -> float:
    """The oracle's emitted confidence at decision time, clamped to [0, 1].

    Defaults to ``0.5`` (maximally uninformative) when missing or non-numeric,
    so a malformed record degrades Brier gracefully instead of raising.
    """
    conf = record.get('oracle_confidence')
    if isinstance(conf, bool) or not isinstance(conf, (int, float)):
        return 0.5
    return _clamp01(float(conf))


def _fold_record(cal: dict, record: Mapping) -> None:
    """Fold ONE resolution into ``cal`` in place (sums only; rates via finalize).

    Increments the ``resolved`` counter on both the overall and per-category
    buckets always; for a :func:`_scorable` record it also accumulates ``n``,
    ``agreements`` and the running ``brier_sum`` (``(confidence - outcome)**2``).
    A non-dict record is ignored — the log is resilient to torn lines.
    """
    if not isinstance(record, Mapping):
        return
    cat = _category_of(record)
    overall = cal['overall']
    bucket = cal['per_category'].setdefault(cat, _blank_bucket())

    overall['resolved'] += 1
    bucket['resolved'] += 1

    if not _scorable(record):
        return

    correct = _oracle_correct(record)
    outcome = 1.0 if correct else 0.0
    conf = _confidence(record)
    sq_err = (conf - outcome) ** 2

    for b in (overall, bucket):
        b['n'] += 1
        if correct:
            b['agreements'] += 1
        b['brier_sum'] += sq_err


def _finalize_bucket(bucket: dict) -> None:
    n = bucket['n']
    if n > 0:
        bucket['agreement_rate'] = round(bucket['agreements'] / n, _ROUND)
        bucket['brier'] = round(bucket['brier_sum'] / n, _ROUND)
    else:
        bucket['agreement_rate'] = None
        bucket['brier'] = None
    bucket['brier_sum'] = round(bucket['brier_sum'], _ROUND)


def _finalize(cal: dict) -> None:
    """Recompute every bucket's derived ``agreement_rate`` / ``brier``."""
    _finalize_bucket(cal['overall'])
    for bucket in cal['per_category'].values():
        _finalize_bucket(bucket)


# ─── Persistence (locked, atomic) ────────────────────────────────────────────

def _read_file(path: Path) -> Optional[dict]:
    """Best-effort read of an existing calibration document.

    Returns ``None`` when the file is absent or unreadable/corrupt — the caller
    then starts from :func:`default_calibration`, so a damaged stats file is
    self-healing on the next resolution rather than fatal.
    """
    if not path.exists():
        return None
    try:
        with path.open('r', encoding='utf-8') as fh:
            parsed = json.load(fh)
    except (OSError, json.JSONDecodeError):
        return None
    return parsed if isinstance(parsed, dict) else None


def _normalise_loaded(cal: Optional[dict], user_id: str) -> dict:
    """Coerce a loaded document into the current shape, preserving weights.

    Ensures every required key + every category bucket exists so an older or
    partial file can be folded into without ``KeyError``. Operator-tuned
    ``weights`` are carried through verbatim (only missing keys are defaulted).
    """
    base = default_calibration(user_id)
    if not isinstance(cal, dict):
        return base
    if isinstance(cal.get('updated_at'), str):
        base['updated_at'] = cal['updated_at']
    weights = cal.get('weights')
    if isinstance(weights, Mapping):
        merged = dict(DEFAULT_WEIGHTS)
        for k, v in weights.items():
            if isinstance(v, (int, float)) and not isinstance(v, bool):
                merged[k] = v
        base['weights'] = merged
    # carry forward existing buckets where present + valid
    if isinstance(cal.get('overall'), Mapping):
        base['overall'] = _coerce_bucket(cal['overall'])
    loaded_cats = cal.get('per_category')
    if isinstance(loaded_cats, Mapping):
        for name, bucket in loaded_cats.items():
            if isinstance(bucket, Mapping):
                base['per_category'][name] = _coerce_bucket(bucket)
    # Re-derive agreement_rate / brier from the carried counts so the returned
    # document is always internally consistent (and self-heals a stale file)
    # without the read path having to trust persisted derived fields.
    _finalize(base)
    return base


def _coerce_bucket(bucket: Mapping) -> dict:
    out = _blank_bucket()
    for key in ('resolved', 'n', 'agreements'):
        val = bucket.get(key)
        if isinstance(val, int) and not isinstance(val, bool) and val >= 0:
            out[key] = val
    bsum = bucket.get('brier_sum')
    if isinstance(bsum, (int, float)) and not isinstance(bsum, bool) and bsum >= 0:
        out['brier_sum'] = float(bsum)
    return out


def _write_atomic(path: Path, cal: dict) -> None:
    """Serialise ``cal`` to ``path`` via temp-file + ``fsync`` + ``os.replace``."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    tmp = path.with_name(path.name + '.tmp')
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, _FILE_MODE)
    try:
        payload = json.dumps(cal, ensure_ascii=False, sort_keys=True, indent=2)
        os.write(fd, (payload + '\n').encode('utf-8'))
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(str(tmp), str(path))


def load(user_id: str) -> dict:
    """Return this user's calibration document (a fresh default if none yet).

    A missing or corrupt file collapses to :func:`default_calibration`, so the
    engine's cold-start path always gets a well-formed document. Raises
    :class:`store.InvalidUserId` for a malformed ``user_id``.
    """
    path = calibration_path(user_id)
    return _normalise_loaded(_read_file(path), user_id)


def update(user_id: str, record: Mapping, ts: Optional[str] = None) -> dict:
    """Fold ONE resolved decision ``record`` into the user's calibration (§5.2).

    Called after every resolution (oracle-auto OR human-answered) — the
    companion to :func:`store.append_decision`. Performs a locked
    read-modify-write: loads the current stats, folds in ``record``, recomputes
    the derived agreement-rate / Brier fields, and atomically persists the
    result. Returns the new calibration document.

    ``ts`` (an ISO-8601 UTC string) stamps ``updated_at``; pass it for
    deterministic tests, otherwise it is left as whatever the prior document
    held (this function does NOT read the clock, keeping it test-friendly —
    the caller owns timestamps, as in the §5.1 records).

    Raises :class:`store.InvalidUserId` for a malformed ``user_id``.
    """
    path = calibration_path(user_id)
    lock = _lock_path(user_id)
    lock.parent.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    lock_fd = os.open(str(lock), os.O_WRONLY | os.O_CREAT, _FILE_MODE)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        cal = _normalise_loaded(_read_file(path), user_id)
        _fold_record(cal, record)
        if ts is not None:
            cal['updated_at'] = ts
        _finalize(cal)
        _write_atomic(path, cal)
        return cal
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def recompute(
    user_id: str,
    records: Iterable[Mapping],
    ts: Optional[str] = None,
) -> dict:
    """Rebuild the WHOLE calibration document from ``records`` (idempotent).

    Use this to repair / regenerate ``calibration.json`` from the full
    ``decisions.jsonl`` log (e.g. ``recompute(uid, store.read_decisions(uid))``)
    — folding every record from a zeroed default gives the same result no
    matter how many times it runs, so it is the safe recovery path if the
    incremental file is ever lost or suspected stale. Operator-tuned
    ``weights`` from the existing file are preserved; only the count-derived
    stats are recomputed. Persists and returns the rebuilt document.

    Raises :class:`store.InvalidUserId` for a malformed ``user_id``.
    """
    path = calibration_path(user_id)
    lock = _lock_path(user_id)
    lock.parent.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    lock_fd = os.open(str(lock), os.O_WRONLY | os.O_CREAT, _FILE_MODE)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        existing = _normalise_loaded(_read_file(path), user_id)
        cal = default_calibration(user_id, ts)
        cal['weights'] = existing['weights']  # preserve operator tuning
        for record in records:
            _fold_record(cal, record)
        _finalize(cal)
        _write_atomic(path, cal)
        return cal
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


# ─── Read-side convenience accessors (for the engine, PRD §5.2) ───────────────

def category_agreement_rate(user_id: str, category: str) -> Optional[float]:
    """Per-category historical agreement rate, or ``None`` if no scorable data.

    The §5.2 "per-category base-rate" signal: the engine adds this to its
    feature score (a category the user agrees with 95% of the time → high base
    confidence). ``None`` means "no evidence yet" → cold-start ceiling applies.
    """
    bucket = load(user_id)['per_category'].get(category)
    return bucket.get('agreement_rate') if isinstance(bucket, Mapping) else None


def overall_agreement_rate(user_id: str) -> Optional[float]:
    """Cross-category historical agreement rate, or ``None`` if no scorable data.

    Used to calibrate the blended confidence so a stated 0.85 reflects the
    user's real oracle-vs-human hit-rate (PRD §5.2 "calibrated against the
    user's historical agreement").
    """
    return load(user_id)['overall'].get('agreement_rate')
