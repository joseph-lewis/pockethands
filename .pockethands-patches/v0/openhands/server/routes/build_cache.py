"""build_cache.py — In-process lockfile-hash incremental build cache (PRD §6.E4).

Cache key: (user_id, repo_url, module_dir, lockfile_hash, builder_image)
Scope: process lifetime (cleared on restart). Never shared across users/repos.
"""
from __future__ import annotations

import threading
from typing import Dict, Optional, Tuple

CacheKey = Tuple[str, str, str, str, str]

_lock = threading.Lock()
_cache: Dict[CacheKey, bool] = {}


def _make_key(
    user_id: str,
    repo_url: str,
    module_dir: str,
    lockfile_hash: str,
    builder_image: str,
) -> CacheKey:
    return (user_id, repo_url, module_dir, lockfile_hash, builder_image)


def check_install_cache(
    user_id: str,
    repo_url: str,
    module_dir: str,
    lockfile_hash: Optional[str],
    builder_image: str,
) -> bool:
    """Return True iff we have a prior successful install for this exact key."""
    if not lockfile_hash:
        return False
    key = _make_key(user_id, repo_url, module_dir, lockfile_hash, builder_image)
    with _lock:
        return _cache.get(key, False)


def record_install_done(
    user_id: str,
    repo_url: str,
    module_dir: str,
    lockfile_hash: Optional[str],
    builder_image: str,
) -> None:
    """Record that a successful install completed for this key."""
    if not lockfile_hash:
        return
    key = _make_key(user_id, repo_url, module_dir, lockfile_hash, builder_image)
    with _lock:
        _cache[key] = True


def clear_cache() -> None:
    """Wipe all entries — used in tests to ensure isolation."""
    with _lock:
        _cache.clear()
