"""Corruption tests for :class:`IdentityAliasStore` — hard-fail, never silent.

T-LE-S6 / PRD §1.3 + §2.4 + §9 + AC-12 (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*). Covers the corruption contract of
the storage layer implemented in T-LE-S3
(``openhands/server/auth/identity_aliases.py``).

PRD §1.3 mandates a HARD error when ``identity_aliases.json`` is unreadable:

> Alias table corrupted / unparseable → JWT mint returns **503** … NEVER fall
> through to "treat the auth as canonical" — that's the silent-merge landmine.

So a malformed alias file MUST raise :class:`IdentityAliasCorruptedError` out of
the read path, NEVER return ``None`` / ``[]`` as if the table were empty. A
silent empty would let a returning user fall through to a brand-new account
under their auth-provider id, severing them from their canonical identity (and,
worse, would be the mechanism by which a corrupted table silently re-points
sign-ins). These tests pin every malformed-input branch the store guards:

* **syntactically invalid JSON** — the core T-LE-S6 case.
* **a valid-JSON but non-object root** (e.g. a top-level array).
* **a valid-JSON object whose ``aliases`` value is not an object.**
* **a well-formed table whose individual alias entry is missing ``canonical``.**

…and asserts the hard-fail is uniform across the read surface that touches it
(``lookup`` — the T-LE-S6 deliverable — plus ``resolve_canonical`` and
``all_for_canonical``, which the sign-in / linked-providers paths call and which
PRD §1.3 equally forbids from silently swallowing corruption).

Uses the ``identity_aliases_path`` conftest fixture (a not-yet-created file under
the tmp ``$HOME``), so the tests seed deliberately-broken content and never touch
the real ``~/.openhands/identity_aliases.json``.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from openhands.server.auth.identity_aliases import (
    IdentityAliasCorruptedError,
    IdentityAliasStore,
)


# ─── syntactically invalid JSON (the core T-LE-S6 case) ──────────────────────


def test_lookup_raises_on_malformed_json(identity_aliases_path: Path) -> None:
    """A garbage (non-JSON) alias file makes ``lookup`` raise, not return ``None``.

    The headline T-LE-S6 / AC-12 contract: malformed content is a HARD error
    (PRD §1.3 silent-merge landmine), never a silent empty. We assert the
    *exception*, not merely "not a row" — returning ``None`` here would be the
    bug this test exists to catch.
    """
    identity_aliases_path.write_text('{not valid json', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.lookup('gitlab:7891011')


def test_lookup_on_corruption_never_returns_none_silently(
    identity_aliases_path: Path,
) -> None:
    """Make the "NOT a silent empty" guarantee explicit (PRD §1.3).

    A bug that swallowed the parse error and fell back to the empty document
    would return ``None`` here (the key is absent from an empty table). Pinning
    that it raises instead is the whole point of the corruption contract.
    """
    identity_aliases_path.write_text('}{ totally broken', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    result: object = 'sentinel-untouched'
    with pytest.raises(IdentityAliasCorruptedError):
        result = store.lookup('gitlab:7891011')
    # The call raised before binding a return value — no silent ``None`` slipped
    # through.
    assert result == 'sentinel-untouched'


# ─── valid JSON, wrong shape ────────────────────────────────────────────────


def test_lookup_raises_on_non_object_root(identity_aliases_path: Path) -> None:
    """A top-level JSON array (valid JSON, wrong shape) is corruption.

    The document root must be a JSON object per PRD §2.4; anything else can't be
    an alias table, so the store refuses it rather than guessing.
    """
    identity_aliases_path.write_text('[1, 2, 3]', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.lookup('gitlab:7891011')


def test_lookup_raises_on_aliases_not_object(
    identity_aliases_path: Path,
) -> None:
    """An ``aliases`` value that is not an object is corruption (PRD §2.4 shape).

    The keys of ``aliases`` are the provider-id → canonical map; a list (or any
    non-object) can't carry that, so it's a hard error, not an empty table.
    """
    identity_aliases_path.write_text(
        json.dumps({'version': 1, 'aliases': [], 'last_modified': None}),
        encoding='utf-8',
    )

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.lookup('gitlab:7891011')


def test_lookup_raises_on_entry_missing_canonical(
    identity_aliases_path: Path,
) -> None:
    """An alias row missing its ``canonical`` field is corruption when read.

    The wire shape (PRD §2.4) requires every entry to carry ``canonical``; a row
    without it can't be resolved to a JWT ``sub``, so :meth:`lookup` of that key
    raises rather than fabricating a row (or silently dropping it).
    """
    identity_aliases_path.write_text(
        json.dumps(
            {
                'version': 1,
                'aliases': {
                    'gitlab:7891011': {
                        # 'canonical' deliberately absent
                        'linked_at': '2026-05-27T22:30:00Z',
                        'linked_via_jwt_iat': 1779876543,
                    }
                },
                'last_modified': '2026-05-27T22:30:00Z',
            }
        ),
        encoding='utf-8',
    )

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.lookup('gitlab:7891011')


# ─── corruption is hard across the whole read surface ───────────────────────


def test_resolve_canonical_propagates_corruption(
    identity_aliases_path: Path,
) -> None:
    """``resolve_canonical`` propagates corruption — never mints under the wrong sub.

    The sign-in path calls ``resolve_canonical`` before ``_mint_jwt`` (PRD §2.2).
    If it swallowed corruption and returned the candidate id, a returning user
    would be minted a JWT under their auth-provider id instead of their canonical
    — the exact silent-merge landmine PRD §1.3 forbids. So it must raise.
    """
    identity_aliases_path.write_text('not json at all', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.resolve_canonical('gitlab:7891011')


def test_all_for_canonical_raises_on_malformed_json(
    identity_aliases_path: Path,
) -> None:
    """``all_for_canonical`` also hard-fails on corruption — no silent ``[]``.

    The ``/linked-providers`` + ``/whoami`` surfaces (PRD §1.2) read through this
    method; an empty list on a corrupt table would mislead the UI into "no linked
    providers" rather than surfacing the outage, so it raises too.
    """
    identity_aliases_path.write_text('{ "version": 1, ', encoding='utf-8')

    store = IdentityAliasStore(identity_aliases_path)

    with pytest.raises(IdentityAliasCorruptedError):
        store.all_for_canonical('github:42229769')
