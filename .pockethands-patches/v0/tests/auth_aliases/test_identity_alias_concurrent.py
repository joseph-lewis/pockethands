"""Concurrency tests for :class:`IdentityAliasStore` — fcntl-serialised writes.

T-LE-S5 / PRD §2.4 (write protocol) + §3 AC-14 + §9 ("Two phones racing to
first-sign-up of the same provider id") (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*).

The alias table is the highest-risk module in the PRD (a lost or mangled row is
a cross-user data leak), so the write path holds ``fcntl.flock(LOCK_EX)`` across
the WHOLE read-mutate-write critical section and writes in place
(``seek(0)+truncate+write+fsync``) rather than ``tmp + rename`` — an atomic
rename swaps the inode and silently voids the ``flock`` held on the original fd,
so two concurrent linkers would lose a row. These tests are the regression that
forbids that: each :class:`~threading.Thread` calls ``link`` independently (its
own ``os.open`` inside ``_locked_fd``), so the kernel lock queue must serialise
them. Without the lock the read→modify→write cycle races and the assertions
below fail intermittently.

Two scenarios, mirroring ``tests/gitlab_oauth/test_provider_token_store.py``:

* **different keys, both land** — the tracker's "no row is lost, both rows
  present" assertion, plus a pre-seeded sentinel row that must never be
  clobbered by a sibling write.
* **same key, exactly one row** — AC-14: two sign-ins racing on the same
  ``<provider>:<id>`` serialise to ONE valid alias row (last-write-wins), never
  a half-applied merge or a corrupt document.
"""
from __future__ import annotations

import json
import threading
from pathlib import Path

from openhands.server.auth.identity_aliases import (
    AliasRow,
    IdentityAliasStore,
)


def _read_doc(alias_path: Path) -> dict:
    """Parse the on-disk alias document — raises if a write left a half tail."""
    return json.loads(alias_path.read_text(encoding='utf-8'))


# ─── different keys → both land (no row is lost) ─────────────────────────────


def test_concurrent_writes_different_keys_both_land(
    identity_aliases_path: Path,
) -> None:
    """Two threads writing DISTINCT alias keys both end up in the document.

    The tracker's "assert no row is lost, both rows present" contract. Without
    the read-mutate-write lock, thread A could read the pre-B state and write
    back after B, overwriting B's key with stale data (or vice-versa). With the
    lock each thread reads the other's already-committed row, so both compose.

    A pre-seeded sentinel row (written before the race) must also survive
    untouched — a concurrent write to a different key never clobbers a sibling.
    """
    store = IdentityAliasStore(identity_aliases_path)
    # Sentinel: present before the race; neither racing thread touches this key,
    # so it must still be readable verbatim afterwards.
    store.link('gitlab:111', 'github:999', linked_via_jwt_iat=1700000000)

    iterations = 25
    barrier = threading.Barrier(2)
    errors: list[BaseException] = []

    def link_loop(provider_id: str, canonical: str) -> None:
        try:
            barrier.wait()  # maximise critical-section overlap
            for _ in range(iterations):
                store.link(provider_id, canonical)
        except BaseException as exc:  # pragma: no cover - assertion path
            errors.append(exc)

    t1 = threading.Thread(
        target=link_loop, args=('gitlab:7891011', 'github:42229769')
    )
    t2 = threading.Thread(
        target=link_loop, args=('github:8889111', 'gitlab:7777777')
    )
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    assert errors == [], f'thread raised: {errors[0]!r}'

    # On-disk document is parseable (no half-written tail from a torn write).
    doc = _read_doc(identity_aliases_path)
    assert doc['version'] == 1

    # Both racing rows landed — neither was lost to a read-modify-write race.
    fresh = IdentityAliasStore(identity_aliases_path)
    row_a = fresh.lookup('gitlab:7891011')
    row_b = fresh.lookup('github:8889111')
    assert isinstance(row_a, AliasRow) and row_a.canonical == 'github:42229769'
    assert isinstance(row_b, AliasRow) and row_b.canonical == 'gitlab:7777777'

    # The pre-seeded sentinel survived both concurrent writes untouched.
    sentinel = fresh.lookup('gitlab:111')
    assert isinstance(sentinel, AliasRow)
    assert sentinel.canonical == 'github:999'
    assert sentinel.linked_via_jwt_iat == 1700000000

    # Exactly the three keys exist — no phantom/duplicate entries.
    assert set(doc['aliases']) == {
        'gitlab:111',
        'gitlab:7891011',
        'github:8889111',
    }


# ─── same key → exactly one row (AC-14) ──────────────────────────────────────


def test_concurrent_writes_same_key_serialise_to_one_row(
    identity_aliases_path: Path,
) -> None:
    """Two sign-ins racing on the SAME provider id produce ONE valid row (AC-14).

    PRD §9 — "two phones racing to first-sign-up of the same provider id": the
    fcntl lock serialises the writers, one wins the last write, the other's
    write composes cleanly. We cannot predict which thread writes last (the
    scheduler decides), so we assert the provable properties:

    * the on-disk JSON parses (no torn write),
    * there is EXACTLY ONE alias entry for the contended key, and
    * its canonical is one of the two written values — never a mix of fields.
    """
    store = IdentityAliasStore(identity_aliases_path)
    contended = 'gitlab:7891011'
    canonical_alpha = 'github:42229769'
    canonical_beta = 'github:55555555'

    iterations = 25
    barrier = threading.Barrier(2)
    errors: list[BaseException] = []

    def link_loop(canonical: str) -> None:
        try:
            barrier.wait()
            for _ in range(iterations):
                store.link(contended, canonical)
        except BaseException as exc:  # pragma: no cover - assertion path
            errors.append(exc)

    t1 = threading.Thread(target=link_loop, args=(canonical_alpha,))
    t2 = threading.Thread(target=link_loop, args=(canonical_beta,))
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    assert errors == [], f'thread raised: {errors[0]!r}'

    doc = _read_doc(identity_aliases_path)
    # Dict semantics + serialised writes ⇒ exactly one entry for the key.
    assert list(doc['aliases']) == [contended]

    row = IdentityAliasStore(identity_aliases_path).lookup(contended)
    assert isinstance(row, AliasRow)
    # Last-write-wins: canonical is one of the two, never a half-applied merge.
    assert row.canonical in (canonical_alpha, canonical_beta)
