"""Unit tests for :class:`IdentityAliasStore` — the file-backed alias table.

T-LE-S4 / PRD §2.4 + §3 AC-15 (``.ralph/prd.md`` — *Login With Either (GitHub
OR GitLab, with Identity Aliasing)*). Covers the storage layer implemented in
T-LE-S3 (``openhands/server/auth/identity_aliases.py``):

* **empty-file initialization** — a store pointed at a missing or zero-byte file
  reads as the empty document (no row, no crash).
* **lookup of a missing key returns ``None``** — an un-aliased provider id is its
  own canonical (the implicit self-alias rule, PRD §2.4), surfaced as ``None``.
* **``link`` writes the row** — the row round-trips through disk with the
  PRD §2.4 field shape, and a fresh store over the same path sees it.
* **``unlink`` removes the row** — and is idempotent for an absent key.
* **``all_for_canonical`` returns multiple rows** — every alias pointing at one
  canonical, in support of the ``/linked-providers`` + ``/whoami`` surfaces.
* **a ``.bak.<ts>`` backup is created on each write** — the AC-15 durability
  contract (PRD §2.4 step 4): every mutation snapshots the pre-write state.

The store takes a ``path`` in its constructor (PRD §2.4 — "tests can pass a
tmpdir"), so these tests use the ``identity_aliases_path`` conftest fixture (a
not-yet-created file under the tmp ``$HOME``) and never touch the real
``~/.openhands/identity_aliases.json``.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from openhands.server.auth.identity_aliases import (
    AliasRow,
    IdentityAliasStore,
)


# ─── helpers ──────────────────────────────────────────────────────────────


def _backup_files(alias_path: Path) -> list[Path]:
    """Return the ``<file>.bak.<ts>`` snapshots sitting beside ``alias_path``."""
    return sorted(alias_path.parent.glob(f'{alias_path.name}.bak.*'))


# ─── empty-file initialization ──────────────────────────────────────────────


def test_missing_file_initializes_empty(identity_aliases_path: Path) -> None:
    """A store over a path that does not exist yet reads as the empty document.

    PRD §2.4 — "(or ``{version:1, aliases:{}, last_modified:null}`` if missing)".
    No file is created merely by reading; lookups return ``None`` and
    ``all_for_canonical`` returns ``[]``.
    """
    assert not identity_aliases_path.exists()

    store = IdentityAliasStore(identity_aliases_path)

    assert store.lookup('gitlab:7891011') is None
    assert store.all_for_canonical('github:42229769') == []
    # A read must not have materialised the file.
    assert not identity_aliases_path.exists()


def test_empty_file_initializes_empty(identity_aliases_path: Path) -> None:
    """A zero-byte file is treated as the empty document, not as corruption.

    PRD §1.3 reserves the hard ``IdentityAliasCorruptedError`` for *malformed*
    content (T-LE-S6); a freshly ``touch``-ed empty file is benign.
    """
    identity_aliases_path.write_text('', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    assert store.lookup('gitlab:7891011') is None
    assert store.all_for_canonical('github:42229769') == []


# ─── lookup of a missing key ─────────────────────────────────────────────────


def test_lookup_missing_key_returns_none(identity_aliases_path: Path) -> None:
    """Looking up an un-aliased provider id returns ``None`` (implicit self-alias).

    PRD §2.4 — the table stores only NON-identity mappings; an absent key means
    the id is its own canonical, surfaced here as ``None`` (NEVER an error for a
    well-formed file). With one unrelated row present, a different key still
    returns ``None``.
    """
    store = IdentityAliasStore(identity_aliases_path)
    store.link('gitlab:7891011', 'github:42229769')

    assert store.lookup('gitlab:0000000') is None
    assert store.lookup('github:42229769') is None  # the canonical itself


# ─── link writes the row ─────────────────────────────────────────────────────


def test_link_writes_the_row(identity_aliases_path: Path) -> None:
    """``link`` persists a row that round-trips with the PRD §2.4 field shape.

    The returned :class:`AliasRow` carries ``provider_id`` (the key),
    ``canonical``, an ISO-8601 ``linked_at``, and the ``linked_via_jwt_iat``
    audit field. A *fresh* store over the same path reads it back — proving the
    write hit the disk, not just the in-memory dict.
    """
    store = IdentityAliasStore(identity_aliases_path)
    store.link('gitlab:7891011', 'github:42229769', linked_via_jwt_iat=1779876543)

    row = store.lookup('gitlab:7891011')
    assert isinstance(row, AliasRow)
    assert row.provider_id == 'gitlab:7891011'
    assert row.canonical == 'github:42229769'
    assert row.linked_via_jwt_iat == 1779876543
    assert row.linked_at.endswith('Z') and 'T' in row.linked_at

    # Round-trips through a brand-new store instance (disk-backed, not cached).
    reread = IdentityAliasStore(identity_aliases_path).lookup('gitlab:7891011')
    assert reread == row

    # On-disk wire format matches PRD §2.4 (keys under "aliases", versioned).
    doc = json.loads(identity_aliases_path.read_text(encoding='utf-8'))
    assert doc['version'] == 1
    assert doc['aliases']['gitlab:7891011']['canonical'] == 'github:42229769'
    assert doc['last_modified'] is not None


def test_link_refuses_self_alias(identity_aliases_path: Path) -> None:
    """``link`` rejects a self-alias — self-aliases are implicit (PRD §2.4).

    Storing ``github:1 → github:1`` would invite the circular-alias bug, so the
    storage layer refuses it rather than relying on every caller to guard.
    """
    store = IdentityAliasStore(identity_aliases_path)
    with pytest.raises(ValueError):
        store.link('github:42229769', 'github:42229769')


# ─── unlink removes the row ──────────────────────────────────────────────────


def test_unlink_removes_the_row(identity_aliases_path: Path) -> None:
    """``unlink`` deletes the row; a subsequent lookup returns ``None``."""
    store = IdentityAliasStore(identity_aliases_path)
    store.link('gitlab:7891011', 'github:42229769')
    assert store.lookup('gitlab:7891011') is not None

    store.unlink('gitlab:7891011')

    assert store.lookup('gitlab:7891011') is None
    # The deletion is durable: a fresh store agrees.
    assert IdentityAliasStore(identity_aliases_path).lookup('gitlab:7891011') is None


def test_unlink_absent_key_is_idempotent(identity_aliases_path: Path) -> None:
    """Unlinking an absent key — or against a missing file — is a no-op, not error.

    PRD §1.2 ``DELETE /linked-providers`` semantics. A no-op must NOT rotate a
    spurious backup (no write happened).
    """
    store = IdentityAliasStore(identity_aliases_path)

    # File does not exist yet — unlink is a silent no-op.
    store.unlink('gitlab:7891011')
    assert not identity_aliases_path.exists()
    assert _backup_files(identity_aliases_path) == []

    # Now with a real row present, unlinking a *different* key writes nothing.
    store.link('gitlab:7891011', 'github:42229769')
    backups_before = len(_backup_files(identity_aliases_path))
    store.unlink('gitlab:0000000')
    assert len(_backup_files(identity_aliases_path)) == backups_before
    assert store.lookup('gitlab:7891011') is not None


# ─── all_for_canonical returns multiple rows ─────────────────────────────────


def test_all_for_canonical_returns_multiple_rows(
    identity_aliases_path: Path,
) -> None:
    """Every alias pointing at one canonical is returned; others are excluded.

    Powers the ``/linked-providers`` + ``/whoami`` surfaces (PRD §1.2). A
    canonical with zero linked rows returns ``[]`` (valid, not an error —
    PRD §2.4 invariants).
    """
    store = IdentityAliasStore(identity_aliases_path)
    store.link('gitlab:7891011', 'github:42229769')
    store.link('gitlab:8888888', 'github:42229769')
    store.link('github:9999999', 'gitlab:7777777')  # different canonical

    rows = store.all_for_canonical('github:42229769')
    assert {r.provider_id for r in rows} == {'gitlab:7891011', 'gitlab:8888888'}
    assert all(r.canonical == 'github:42229769' for r in rows)

    # The unrelated canonical surfaces only its own row.
    other = store.all_for_canonical('gitlab:7777777')
    assert [r.provider_id for r in other] == ['github:9999999']

    # A canonical with no rows is empty, not an error.
    assert store.all_for_canonical('github:00000') == []


# ─── backup file is created on each write ────────────────────────────────────


def test_backup_created_on_each_write(identity_aliases_path: Path) -> None:
    """Every mutating write snapshots a ``.bak.<ts>`` of the pre-write state.

    PRD §2.4 step 4 / AC-15. The first ``link`` (against a missing file) still
    produces a backup (the empty-document default), and each subsequent write
    adds another snapshot.
    """
    store = IdentityAliasStore(identity_aliases_path)

    store.link('gitlab:7891011', 'github:42229769')
    assert len(_backup_files(identity_aliases_path)) == 1

    store.link('gitlab:8888888', 'github:42229769')
    assert len(_backup_files(identity_aliases_path)) == 2

    store.unlink('gitlab:7891011')
    assert len(_backup_files(identity_aliases_path)) == 3

    # The earliest backup is the empty-document snapshot from the first write.
    earliest = _backup_files(identity_aliases_path)[0]
    snap = json.loads(earliest.read_text(encoding='utf-8'))
    assert snap['aliases'] == {}
