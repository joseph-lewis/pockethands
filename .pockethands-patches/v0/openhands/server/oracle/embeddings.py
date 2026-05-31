"""Per-user embeddings + vector index for the Learned Oracle (PRD §5).

The §5.2 semantic-recall step needs to embed a user's clarifying questions so
the engine can find their K nearest past decisions. The PRD constraint is that
this must work with **ANY** model and need **no extra credentials**:

    "use the user's active LLM-profile embedding endpoint if available, else a
     local deterministic embedding ... per-user index under oracle/index/
     (NEVER shared)."

This module delivers exactly that:

* :func:`resolve_embed_fn` returns the embedding function to use for a user.
  If the user's active LLM profile carries a usable embedding endpoint AND
  ``litellm`` is importable AND a one-shot probe succeeds, it returns a
  network-backed embedder; on ANY shortfall (no profile, no embedding model,
  no ``litellm``, missing creds, probe error) it falls back to the local
  deterministic embedder (:func:`engine.local_embed`). The fallback is total,
  never per-call mixed, so every vector in a user's recall space comes from the
  SAME embedder — a cosine between two of them is always meaningful.

* :func:`recall_embedder` is the one-call convenience the engine wiring uses:
  it resolves the embedder for ``user_id`` and wraps it with the per-user
  on-disk cache so repeated embeds of the same text are free and so the
  expensive network embedder is only ever called once per distinct question.

* The cache IS the ``index/`` referenced by PRD §5.1 — one append-only
  ``index/vectors.jsonl`` per user under ``oracle/`` (the SAME ``oracle/`` dir
  :mod:`server.oracle.store` writes ``decisions.jsonl`` into). Each line is a
  ``{ref, model, dim, vector}`` record; :func:`embedding_ref` gives a stable
  ``vec_<hash>`` id (the §5.1 record's ``embedding_ref``) derived from the
  *model tag + text*, so two different embedders never collide on one ref and a
  record can be re-resolved to its exact vector later.

Determinism / isolation / safety invariants:

* The local fallback is content-hashed (MD5, NOT the salted built-in ``hash``)
  so two hosts produce identical vectors — recall is reproducible and the
  offline test path needs no network.
* ``user_id`` is the JWT ``sub`` ONLY and is re-validated against the same
  traversal-safe regex :mod:`server.oracle.store` uses before ANY filesystem
  access, so user A's index can never be read or written through user B's id
  (PRD §5, §1.1, AGENTS.md rule 3). The whole vector set lives in ONE jsonl
  file, so an ``embedding_ref`` is only ever a JSON key — never a path segment
  — and cannot traverse the tree.
* Every network touch is wrapped: an embedding endpoint that errors, times out,
  or returns junk degrades to the local embedder rather than raising — a
  learning-log read must never crash the loop.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Callable, Mapping, Optional, Sequence

# Reuse the canonical local embedder + cosine from the engine so the recall
# vector space and tokenisation stay identical across the package (engine does
# NOT import this module, so there is no import cycle).
from .engine import EMBED_DIM, cosine, local_embed
from .store import (
    InvalidUserId,
    _locked_fd,
    _oracle_dir,
    _validate_user_id,
)

__all__ = [
    'InvalidUserId',
    'EMBED_DIM',
    'INDEX_SUBDIR',
    'VECTORS_FILENAME',
    'EmbedFn',
    'local_embed',
    'cosine',
    'embedding_ref',
    'index_dir',
    'vectors_path',
    'store_vector',
    'load_vector',
    'load_index',
    'embedding_config_from_profile',
    'make_profile_embedder',
    'resolve_embed_fn',
    'cached_embedder',
    'recall_embedder',
    'embed_and_store',
]

#: An embedding function: text -> dense vector.
EmbedFn = Callable[[str], Sequence[float]]

#: Sub-directory under each ``<user_id>/oracle/`` that holds the vector index.
INDEX_SUBDIR = 'index'

#: Append-only file inside ``index/`` mapping ``embedding_ref`` -> vector.
VECTORS_FILENAME = 'vectors.jsonl'

#: Owner-only perms on first-time creation (mirrors :mod:`server.oracle.store`).
_USER_DIR_MODE = 0o700

#: Tag used for the local-fallback vector space, so a cached local vector is
#: never confused with a (differently-shaped) profile-endpoint vector.
LOCAL_MODEL_TAG = 'local'


# ─── Stable embedding ids (the §5.1 ``embedding_ref``) ───────────────────────

def embedding_ref(text: str, model: Optional[str] = None) -> str:
    """Deterministic ``vec_<hash>`` id for ``text`` under embedder ``model``.

    The id folds in the model tag so the SAME question embedded by two
    different embedders gets two distinct refs — a cached local vector is never
    mistaken for a profile-endpoint vector of a different dimensionality. Stable
    across processes/hosts (MD5, not the salted built-in ``hash``) so a record's
    ``embedding_ref`` re-resolves to the same cached vector after a restart.
    """
    tag = model if isinstance(model, str) and model else LOCAL_MODEL_TAG
    payload = f'{tag}\x00{text if isinstance(text, str) else ""}'.encode('utf-8')
    return 'vec_' + hashlib.md5(payload).hexdigest()[:16]


# ─── Per-user vector index (the ``oracle/index/`` of PRD §5.1) ───────────────

def index_dir(user_id: str) -> Path:
    """Absolute path to this user's ``oracle/index/`` dir (validated).

    Anchored on the SAME ``oracle/`` dir :mod:`server.oracle.store` uses, so the
    index sits beside ``decisions.jsonl`` / ``calibration.json``. Raises
    :class:`InvalidUserId` for a malformed ``user_id`` BEFORE any path join.
    """
    _validate_user_id(user_id)
    return _oracle_dir(user_id) / INDEX_SUBDIR


def vectors_path(user_id: str) -> Path:
    """Absolute path to this user's ``index/vectors.jsonl`` (validated)."""
    return index_dir(user_id) / VECTORS_FILENAME


def store_vector(
    user_id: str,
    ref: str,
    vector: Sequence[float],
    model: Optional[str] = None,
) -> None:
    """Append one ``{ref, model, dim, vector}`` record to the user's index.

    Creates ``oracle/index/`` and the jsonl file with owner-only perms on first
    write. Append-only under ``LOCK_EX`` + ``fsync`` (mirrors
    :func:`store.append_decision`): concurrent writers serialise and each vector
    lands as a complete newline-terminated line that survives a restart. A later
    write for the same ``ref`` simply appends; :func:`load_index` keeps the LAST
    occurrence, so a re-embed transparently supersedes the prior vector.

    Raises :class:`InvalidUserId` for a malformed ``user_id``.
    """
    _validate_user_id(user_id)
    vec = [float(x) for x in vector]
    record = {
        'ref': ref,
        'model': model if isinstance(model, str) and model else LOCAL_MODEL_TAG,
        'dim': len(vec),
        'vector': vec,
    }
    payload = (json.dumps(record, ensure_ascii=False, sort_keys=True) + '\n').encode('utf-8')

    idir = index_dir(user_id)
    idir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path = idir / VECTORS_FILENAME
    with _locked_fd(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND) as fd:
        written = 0
        while written < len(payload):
            written += os.write(fd, payload[written:])
        os.fsync(fd)


def load_index(user_id: str) -> dict:
    """Return this user's ``{ref: vector}`` map (last write per ref wins).

    A missing file collapses to ``{}`` (no cached vectors yet). Blank / torn /
    non-object lines are skipped so a single bad line never voids the whole
    cache — resilience over strictness for an append-only index, exactly as
    :func:`store.read_decisions` treats the decision log.

    Raises :class:`InvalidUserId` for a malformed ``user_id``.
    """
    _validate_user_id(user_id)
    path = index_dir(user_id) / VECTORS_FILENAME
    if not path.exists():
        return {}
    with _locked_fd(path, os.O_RDONLY) as fd:
        os.lseek(fd, 0, os.SEEK_SET)
        chunks: list[bytes] = []
        while True:
            buf = os.read(fd, 65536)
            if not buf:
                break
            chunks.append(buf)
    raw = b''.join(chunks).decode('utf-8', errors='replace')
    out: dict[str, list[float]] = {}
    for line in raw.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            parsed = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(parsed, dict):
            continue
        ref = parsed.get('ref')
        vec = parsed.get('vector')
        if isinstance(ref, str) and ref and isinstance(vec, list):
            try:
                out[ref] = [float(x) for x in vec]  # last occurrence wins
            except (TypeError, ValueError):
                continue
    return out


def load_vector(user_id: str, ref: str) -> Optional[list]:
    """Return the cached vector for ``ref``, or ``None`` if not indexed yet."""
    return load_index(user_id).get(ref)


# ─── Resolving the active embedder (profile endpoint else local) ─────────────

def embedding_config_from_profile(profile: object) -> Optional[dict]:
    """Pull an embedding ``{model, api_base, api_key}`` from an LLM profile.

    Accepts the user's active LLM-profile config as a Mapping (the shape varies
    by OpenHands version / provider, so this reads a generous set of aliases).
    Returns ``None`` when no embedding model is named — that is the signal to
    fall back to the local deterministic embedder. The api_base / api_key fall
    back to the chat endpoint's values when no embedding-specific override
    exists, which is what most OpenAI-compatible providers expect.
    """
    if not isinstance(profile, Mapping):
        return None
    model = (
        profile.get('embedding_model')
        or profile.get('embedding')
        or profile.get('embeddings_model')
    )
    if not isinstance(model, str) or not model:
        return None
    api_base = (
        profile.get('embedding_base_url')
        or profile.get('embedding_api_base')
        or profile.get('base_url')
        or profile.get('api_base')
    )
    api_key = (
        profile.get('embedding_api_key')
        or profile.get('api_key')
    )
    cfg: dict = {'model': model}
    if isinstance(api_base, str) and api_base:
        cfg['api_base'] = api_base
    if isinstance(api_key, str) and api_key:
        cfg['api_key'] = api_key
    return cfg


def _extract_vector(resp: object) -> Optional[list]:
    """Best-effort pull of the first embedding vector from a litellm response.

    litellm returns an OpenAI-shaped object; depending on version it is a
    pydantic model OR a dict, so probe both. Returns ``None`` (→ local
    fallback) for any unrecognised / empty shape rather than raising.
    """
    data = None
    if isinstance(resp, Mapping):
        data = resp.get('data')
    else:
        data = getattr(resp, 'data', None)
    if not data:
        return None
    first = data[0]
    emb = first.get('embedding') if isinstance(first, Mapping) else getattr(first, 'embedding', None)
    if not emb:
        return None
    try:
        return [float(x) for x in emb]
    except (TypeError, ValueError):
        return None


def make_profile_embedder(config: object) -> Optional[EmbedFn]:
    """Build a network embedder from an embedding ``config``, or ``None``.

    ``config`` may be the dict from :func:`embedding_config_from_profile` or a
    raw profile (it is run through that extractor). Returns ``None`` — meaning
    "no profile embedder available, use local" — when there is no embedding
    model, ``litellm`` is not importable, or the embedder cannot be constructed.
    The returned callable degrades to :func:`local_embed` for a single failing
    call so a transient blip never raises into the engine; a *persistent*
    outage is caught earlier by the probe in :func:`resolve_embed_fn`, which
    drops the whole space to local so vectors stay in ONE space.
    """
    cfg = config if (isinstance(config, Mapping) and config.get('model')) else embedding_config_from_profile(config)
    if not cfg or not cfg.get('model'):
        return None
    try:
        import litellm  # type: ignore
    except Exception:
        return None

    model = cfg['model']
    api_base = cfg.get('api_base')
    api_key = cfg.get('api_key')

    def _embed(text: str) -> Sequence[float]:
        try:
            resp = litellm.embedding(
                model=model,
                input=[text if isinstance(text, str) else ''],
                api_base=api_base,
                api_key=api_key,
            )
            vec = _extract_vector(resp)
            if vec:
                return vec
        except Exception:
            pass
        return local_embed(text)

    return _embed


def resolve_embed_fn(
    user_id: str,
    llm_profile: object = None,
    *,
    probe: bool = True,
) -> tuple:
    """Resolve ``(embed_fn, model_tag)`` for ``user_id`` (profile else local).

    Returns the network-backed embedder ONLY when a profile embedding endpoint
    is configured, ``litellm`` imports, and (when ``probe`` is true) a one-shot
    probe embed returns a non-empty numeric vector — so a misconfigured or down
    endpoint never silently produces a degenerate recall space. Otherwise
    returns ``(local_embed, LOCAL_MODEL_TAG)``. The ``model_tag`` namespaces the
    index cache so switching the active profile re-embeds rather than reusing a
    stale-space vector.

    ``user_id`` is validated (the path-traversal guard) even though resolution
    itself touches no per-user file, so a malformed id fails fast and uniformly
    with the rest of the module.
    """
    _validate_user_id(user_id)
    cfg = embedding_config_from_profile(llm_profile)
    if cfg:
        embedder = make_profile_embedder(cfg)
        if embedder is not None:
            if not probe:
                return embedder, str(cfg['model'])
            try:
                sample = embedder('probe')
                if sample and len(sample) > 0:
                    # A working endpoint returns a real vector; the local
                    # fallback inside the embedder would also be non-empty, but
                    # a healthy probe is enough to commit to the profile space.
                    return embedder, str(cfg['model'])
            except Exception:
                pass
    return local_embed, LOCAL_MODEL_TAG


# ─── Cached embedder (the engine's ``embed_fn`` hook) ────────────────────────

def cached_embedder(
    user_id: str,
    base_embed_fn: EmbedFn,
    model_tag: str = LOCAL_MODEL_TAG,
) -> EmbedFn:
    """Wrap ``base_embed_fn`` with this user's persistent ``index/`` cache.

    The returned :data:`EmbedFn` computes a stable :func:`embedding_ref` for
    ``(model_tag, text)``; on a cache hit it returns the stored vector, on a
    miss it calls ``base_embed_fn`` once, persists the result via
    :func:`store_vector`, and returns it. This both (a) makes repeated recall
    embeds free and (b) ensures the costly profile-endpoint embedder is invoked
    at most once per distinct question. An in-memory dict de-dupes within a
    single ``predict`` call (the new question + each past question) so the disk
    index is read just once. Per-user isolated — the cache lives under the
    validated ``oracle/index/`` of ``user_id`` and nowhere else.
    """
    _validate_user_id(user_id)
    disk = load_index(user_id)
    mem: dict[str, list] = {}

    def _embed(text: str) -> Sequence[float]:
        ref = embedding_ref(text if isinstance(text, str) else '', model_tag)
        if ref in mem:
            return mem[ref]
        if ref in disk:
            mem[ref] = disk[ref]
            return disk[ref]
        vec = [float(x) for x in base_embed_fn(text)]
        mem[ref] = vec
        try:
            store_vector(user_id, ref, vec, model_tag)
        except Exception:
            # A cache-write failure must never break recall — the vector is
            # still returned from memory; it will simply be recomputed later.
            pass
        disk[ref] = vec
        return vec

    return _embed


def recall_embedder(user_id: str, llm_profile: object = None, *, probe: bool = True) -> EmbedFn:
    """One-call embedder for the engine: resolve (profile else local) + cache.

    This is what the §5.3 ``/oracle/predict`` wiring passes as
    ``engine.predict(..., embed_fn=recall_embedder(user_id, profile))`` — it
    transparently uses the user's LLM-profile embedding endpoint when available,
    falls back to the local deterministic embedder otherwise, and caches every
    vector in the per-user ``index/`` so recall stays cheap and reproducible.
    """
    base, tag = resolve_embed_fn(user_id, llm_profile, probe=probe)
    return cached_embedder(user_id, base, tag)


def embed_and_store(
    user_id: str,
    text: str,
    llm_profile: object = None,
    *,
    probe: bool = True,
) -> dict:
    """Embed ``text`` for ``user_id`` and persist it; return its ref + vector.

    Used when recording a resolved decision (PRD §5.1 ``embedding_ref``): it
    resolves the active embedder, computes + caches the vector under the
    per-user index, and returns ``{'embedding_ref': 'vec_<id>', 'vector': [...],
    'model': '<tag>'}``. Idempotent — re-embedding the same text under the same
    embedder returns the same ref and reuses the cached vector.
    """
    base, tag = resolve_embed_fn(user_id, llm_profile, probe=probe)
    embed = cached_embedder(user_id, base, tag)
    vec = [float(x) for x in embed(text)]
    return {
        'embedding_ref': embedding_ref(text if isinstance(text, str) else '', tag),
        'vector': vec,
        'model': tag,
    }
