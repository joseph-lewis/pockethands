"""Deterministic feature extraction for the Learned Oracle (PRD §5.1/§5.2).

Pure, side-effect-free functions that turn a Ralph clarifying question into
the §5.1 ``features`` block the hybrid confidence engine (PRD §5.2) weights,
plus a ``category`` classifier. NOTHING here reads the filesystem, the clock,
or the network and NOTHING is random — given the same inputs every function
returns the same output, so the whole module is trivially unit-testable
(the Phase-4 tests task asserts the math against fixed inputs).

The §5.1 ``features`` block this produces::

    {
      "reversibility": 0.0-1.0,        # 1 = trivially reversible (cheap to undo)
      "scope": 0.0-1.0,                # blast radius (1 = wide / system-wide)
      "risk_reward": 0.0-1.0,          # how much risk/reward framing is present
      "prd_constrained": true|false,   # PRD text already implies an answer
      "stack_idiomatic_choice": "..."  # the stack-idiomatic option label, or ""
    }

``category`` is a sibling field on the decision record (§5.1), one of
``naming | dependency | architecture | scope | ux | data | other`` — the
engine uses it for the per-category base-rate signal (§5.2).

Design notes:

* All scoring is an explainable weighted keyword count clamped to ``[0, 1]``
  — no opaque model, so a reviewer can predict every score by hand. The
  weights are intentionally gentle (each keyword nudges, never saturates on a
  single word) so a one-word coincidence can't dominate.
* Inputs are plain ``str`` / ``list`` so this module has ZERO dependency on
  the pydantic question models (``server/questions/models.py``) — the engine
  may call it with a parsed ``Question`` flattened to text, or with raw
  strings, without importing wire schemas. Options may be passed as a list of
  strings OR a list of ``{"id","label","description"}`` dicts.
"""
from __future__ import annotations

import re
from typing import Iterable, Mapping, Sequence

# ─── Output bounds / category vocabulary ────────────────────────────────────

#: The §5.1 category set. ``other`` is the deterministic fallback when no
#: category's keyword signal beats the threshold.
CATEGORIES = (
    'naming',
    'dependency',
    'architecture',
    'scope',
    'ux',
    'data',
    'other',
)

#: Tie-break / fallback priority when two categories score equally — earlier
#: wins. Order reflects PRD §3's resolution ladder bias (data/architecture
#: decisions are the consequential ones, so they outrank a coincidental
#: naming/ux keyword on a tie). ``other`` is never tie-broken TO; it is only
#: the no-signal fallback.
_CATEGORY_PRIORITY = (
    'data',
    'architecture',
    'dependency',
    'scope',
    'ux',
    'naming',
)

# ─── Keyword lexicons (lowercase, matched against word tokens) ───────────────
#
# Kept as module-level frozensets so they are easy to inspect, easy to extend,
# and shared by both the category classifier and the float metrics.

_CATEGORY_KEYWORDS: Mapping[str, frozenset] = {
    'naming': frozenset({
        'name', 'named', 'naming', 'rename', 'identifier', 'label',
        'variable', 'symbol', 'key', 'slug', 'title', 'call', 'spelling',
        'casing', 'snake_case', 'camelcase',
    }),
    'dependency': frozenset({
        'dependency', 'dependencies', 'library', 'libraries', 'package',
        'packages', 'import', 'framework', 'sdk', 'plugin', 'vendor',
        'version', 'pin', 'pubspec', 'requirements', 'pip', 'npm',
    }),
    'architecture': frozenset({
        'architecture', 'architectural', 'pattern', 'structure', 'design',
        'module', 'layer', 'service', 'abstraction', 'interface', 'class',
        'refactor', 'boundary', 'coupling', 'overlay', 'router', 'endpoint',
        'provider', 'singleton', 'state',
    }),
    'scope': frozenset({
        'scope', 'include', 'exclude', 'cover', 'subset', 'extent',
        'boundary', 'whether', 'should', 'support', 'handle', 'phase',
        'mvp', 'feature', 'requirement',
    }),
    'ux': frozenset({
        'ux', 'ui', 'user', 'button', 'screen', 'layout', 'color', 'colour',
        'icon', 'copy', 'wording', 'tooltip', 'placement', 'toggle', 'badge',
        'tab', 'dialog', 'snackbar', 'theme', 'a11y', 'accessibility',
    }),
    'data': frozenset({
        'schema', 'migration', 'database', 'db', 'table', 'column', 'field',
        'model', 'record', 'persist', 'persistence', 'store', 'storage',
        'serialize', 'serialise', 'format', 'jsonl', 'index', 'key',
        'on-disk', 'wire',
    }),
}

#: Words that signal a decision is CHEAP to undo → reversibility ↑.
_REVERSIBLE_KEYWORDS = frozenset({
    'internal', 'private', 'local', 'comment', 'log', 'logging', 'message',
    'variable', 'helper', 'formatting', 'style', 'rename', 'refactor',
    'wording', 'copy', 'tooltip', 'label', 'default', 'temporary', 'draft',
    'in-memory', 'cache', 'cosmetic',
})

#: Words that signal a decision is HARD to undo → reversibility ↓.
_IRREVERSIBLE_KEYWORDS = frozenset({
    'schema', 'migration', 'database', 'public', 'exported', 'api', 'wire',
    'format', 'protocol', 'persistent', 'persisted', 'on-disk', 'delete',
    'drop', 'destroy', 'production', 'breaking', 'irreversible', 'release',
    'contract', 'endpoint', 'serialized', 'serialised', 'data',
})

#: Words signalling a WIDE blast radius → scope ↑.
_WIDE_SCOPE_KEYWORDS = frozenset({
    'all', 'every', 'entire', 'whole', 'global', 'system', 'system-wide',
    'across', 'everywhere', 'project-wide', 'architecture', 'breaking',
    'public', 'shared', 'cross-cutting', 'widespread', 'many', 'multiple',
})

#: Words signalling a NARROW blast radius → scope ↓.
_NARROW_SCOPE_KEYWORDS = frozenset({
    'single', 'one', 'only', 'local', 'isolated', 'internal', 'private',
    'this', 'helper', 'minor', 'small', 'specific', 'lone',
})

#: Words signalling explicit risk / reward framing → risk_reward ↑.
_RISK_REWARD_KEYWORDS = frozenset({
    'risk', 'risky', 'danger', 'dangerous', 'irreversible', 'careful',
    'caution', 'safe', 'safety', 'security', 'secure', 'breaking', 'cost',
    'expensive', 'performance', 'tradeoff', 'trade-off', 'benefit',
    'reward', 'gain', 'loss', 'lose', 'critical', 'production', 'downside',
})

#: Markers that an option is the stack-idiomatic / conventional choice.
_IDIOMATIC_KEYWORDS = frozenset({
    'idiomatic', 'conventional', 'convention', 'standard', 'official',
    'built-in', 'builtin', 'existing', 'native', 'canonical', 'recommended',
    'riverpod', 'provider', 'go_router', 'gorouter', 'pydantic', 'fastapi',
    'overlay', 'pattern',
})

#: Trivial stop-words excluded from PRD-overlap matching so a common word
#: ("the", "a") in an option label can't spuriously mark the PRD as
#: constraining the answer.
_STOPWORDS = frozenset({
    'the', 'a', 'an', 'of', 'to', 'in', 'on', 'for', 'and', 'or', 'with',
    'use', 'using', 'add', 'new', 'option', 'other', 'yes', 'no', 'it',
    'is', 'be', 'as', 'at', 'by', 'this', 'that', 'value', 'default',
})

_WORD_RE = re.compile(r"[a-z0-9_]+(?:[-/][a-z0-9_]+)*")


# ─── Tokenisation helpers ───────────────────────────────────────────────────

def _tokens(text: object) -> list[str]:
    """Lowercase word tokens of ``text`` (``[]`` for non-strings/empty)."""
    if not isinstance(text, str) or not text:
        return []
    return _WORD_RE.findall(text.lower())


def _token_set(text: object) -> set[str]:
    return set(_tokens(text))


def _clamp01(value: float) -> float:
    """Clamp ``value`` to the inclusive ``[0.0, 1.0]`` range."""
    if value < 0.0:
        return 0.0
    if value > 1.0:
        return 1.0
    return value


def _hits(tokens: Iterable[str], lexicon: frozenset) -> int:
    """Count how many DISTINCT lexicon words appear in ``tokens``.

    Distinct (set-intersection) rather than total occurrences so a question
    that repeats one keyword five times doesn't outweigh one that names five
    different signals — keeps every metric bounded and predictable.
    """
    return len(set(tokens) & lexicon)


def _normalize_options(options: object) -> list[dict]:
    """Coerce ``options`` to a list of ``{"id","label","description"}`` dicts.

    Accepts ``None``, a list of plain strings, or a list of mapping/objects
    exposing ``id``/``label``/``description``. Anything else collapses to an
    empty list so callers never have to pre-validate.
    """
    if not options or not isinstance(options, Sequence) or isinstance(options, str):
        return []
    out: list[dict] = []
    for opt in options:
        if isinstance(opt, str):
            out.append({'id': opt, 'label': opt, 'description': ''})
        elif isinstance(opt, Mapping):
            out.append({
                'id': str(opt.get('id', opt.get('label', ''))),
                'label': str(opt.get('label', opt.get('id', ''))),
                'description': str(opt.get('description') or ''),
            })
        else:  # pydantic model / namespace-like
            label = getattr(opt, 'label', None)
            oid = getattr(opt, 'id', None)
            if label is None and oid is None:
                continue
            out.append({
                'id': str(oid if oid is not None else label),
                'label': str(label if label is not None else oid),
                'description': str(getattr(opt, 'description', '') or ''),
            })
    return out


def _option_text(options: list[dict]) -> str:
    """Flatten normalized options into one searchable text blob."""
    return ' '.join(
        f"{o['label']} {o['description']}".strip() for o in options
    )


# ─── Category classifier ────────────────────────────────────────────────────

def classify_category(question_text: str, options: object = None) -> str:
    """Classify a question into one of :data:`CATEGORIES` (PRD §5.1).

    Scores each candidate category by the number of distinct lexicon words it
    matches across the question text and the option labels, then returns the
    top scorer. Ties break by :data:`_CATEGORY_PRIORITY` (consequential
    categories win). No category clearing the bar (>0 hits) returns
    ``"other"`` — the deterministic fallback.
    """
    tokens = set(_tokens(question_text)) | set(_tokens(_option_text(_normalize_options(options))))
    best_cat = 'other'
    best_score = 0
    for cat in _CATEGORY_PRIORITY:  # iterate in priority order so ties keep the earlier
        score = len(tokens & _CATEGORY_KEYWORDS[cat])
        if score > best_score:
            best_score = score
            best_cat = cat
    return best_cat


# ─── Individual feature metrics ─────────────────────────────────────────────

def reversibility(question_text: str, options: object = None) -> float:
    """Estimate how cheap the decision is to undo (1 = trivially reversible).

    Neutral baseline 0.5; each distinct "reversible" keyword nudges up, each
    "irreversible" keyword nudges down. Cheap-to-undo decisions are the ones
    PRD §5.2 says are safe to auto-answer (the risk/reward axis).
    """
    tokens = set(_tokens(question_text)) | set(_tokens(_option_text(_normalize_options(options))))
    easy = _hits(tokens, _REVERSIBLE_KEYWORDS)
    hard = _hits(tokens, _IRREVERSIBLE_KEYWORDS)
    return _clamp01(0.5 + 0.15 * easy - 0.18 * hard)


def scope(question_text: str, options: object = None) -> float:
    """Estimate blast radius (1 = wide / system-wide, PRD §5.2 → confidence ↓).

    Baseline 0.3 (most clarifications are modest in scope); wide-scope
    keywords push up, narrow-scope keywords push down.
    """
    tokens = set(_tokens(question_text)) | set(_tokens(_option_text(_normalize_options(options))))
    wide = _hits(tokens, _WIDE_SCOPE_KEYWORDS)
    narrow = _hits(tokens, _NARROW_SCOPE_KEYWORDS)
    return _clamp01(0.3 + 0.15 * wide - 0.12 * narrow)


def risk_reward(question_text: str, options: object = None) -> float:
    """How much explicit risk/reward framing the question carries (§5.1).

    0.0 when the question is framed neutrally; rises 0.2 per distinct
    risk/reward keyword. This is the "user-mentioned risk/reward framing"
    signal — high values mean the question itself flags stakes, which the
    engine treats as a reason to be more cautious (ask).
    """
    tokens = set(_tokens(question_text)) | set(_tokens(_option_text(_normalize_options(options))))
    return _clamp01(0.2 * _hits(tokens, _RISK_REWARD_KEYWORDS))


def prd_constrained(
    question_text: str,
    options: object = None,
    prd_text: object = None,
) -> bool:
    """True when the PRD text already implies one of the offered answers (§5.1).

    Deterministic overlap test: if any option label shares a NON-stopword
    token with the PRD text, the PRD is treated as already pointing at an
    answer (PRD-wins is the top rung of the §3 resolution ladder, so this
    raises confidence). With no PRD text or no options, returns ``False`` —
    we never claim PRD constraint we can't see.
    """
    prd_tokens = _token_set(prd_text)
    if not prd_tokens:
        return False
    for opt in _normalize_options(options):
        opt_tokens = (_token_set(opt['label']) | _token_set(opt['description'])) - _STOPWORDS
        if opt_tokens & prd_tokens:
            return True
    return False


def stack_idiomatic_choice(
    question_text: str,
    options: object = None,
    stack: object = None,
) -> str:
    """Return the option label that is the stack-idiomatic choice, else ``""``.

    Scores each option by idiomatic markers in its label/description (and a
    bonus when it mentions the project ``stack`` hint, e.g. ``"flutter"`` /
    ``"python"``); the clear top scorer (>0) wins. No idiomatic signal, or a
    tie for the lead, returns ``""`` — we only name a choice when one option
    is unambiguously the conventional one (PRD §3 "stack-idioms" rung).
    """
    opts = _normalize_options(options)
    if not opts:
        return ''
    stack_tokens = _token_set(stack)
    best_label = ''
    best_score = 0
    tie = False
    for opt in opts:
        opt_tokens = _token_set(opt['label']) | _token_set(opt['description'])
        score = len(opt_tokens & _IDIOMATIC_KEYWORDS)
        if stack_tokens and (opt_tokens & stack_tokens):
            score += 1
        if score > best_score:
            best_score = score
            best_label = opt['label']
            tie = False
        elif score == best_score and score > 0:
            tie = True
    if best_score <= 0 or tie:
        return ''
    return best_label


# ─── Aggregate extractor ────────────────────────────────────────────────────

def extract_features(
    question_text: str,
    options: object = None,
    prd_text: object = None,
    stack: object = None,
) -> dict:
    """Build the §5.1 ``features`` block for a question (pure / deterministic).

    Returns exactly the five §5.1 keys (``reversibility``, ``scope``,
    ``risk_reward``, ``prd_constrained``, ``stack_idiomatic_choice``). Floats
    are rounded to 4 decimal places so the serialised record is stable across
    runs and hosts.
    """
    opts = _normalize_options(options)
    return {
        'reversibility': round(reversibility(question_text, opts), 4),
        'scope': round(scope(question_text, opts), 4),
        'risk_reward': round(risk_reward(question_text, opts), 4),
        'prd_constrained': prd_constrained(question_text, opts, prd_text),
        'stack_idiomatic_choice': stack_idiomatic_choice(question_text, opts, stack),
    }


def extract(
    question_text: str,
    options: object = None,
    prd_text: object = None,
    stack: object = None,
) -> dict:
    """Convenience: ``{"category": ..., "features": {...}}`` for a question.

    Mirrors the §5.1 record shape the engine/record endpoints persist — the
    ``category`` sibling field plus the nested ``features`` block.
    """
    opts = _normalize_options(options)
    return {
        'category': classify_category(question_text, opts),
        'features': extract_features(question_text, opts, prd_text, stack),
    }


__all__ = [
    'CATEGORIES',
    'classify_category',
    'reversibility',
    'scope',
    'risk_reward',
    'prd_constrained',
    'stack_idiomatic_choice',
    'extract_features',
    'extract',
]
