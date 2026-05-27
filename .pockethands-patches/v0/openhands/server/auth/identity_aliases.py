"""Identity-alias table — the "login with either GitHub or GitLab" core.

T-LE-S2 / PRD §1.1 + §2.3 + §2.4 (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*).

This module owns the GLOBAL ``~/.openhands/identity_aliases.json`` file
(NOT under any per-user dir — PRD §2.4). It maps an
``<authenticated_provider_id>`` (e.g. ``gitlab:7891011``) to the
``<canonical_user_id>`` the user first signed up with (e.g.
``github:42229769``). The JWT ``sub`` claim ALWAYS carries the canonical
id, so every downstream per-user path-construction call
(``~/.openhands/users/<sub>/...``) keeps working unchanged — that single
rule is what makes "sign in with either provider, land in the same
account" work (PRD §1.1).

**This file is the highest-risk module in the PRD** (PRD header + §9): a
bug here is a cross-user data leak. The AGENTS.md rule 3 isolation
invariants (AC-11 / T-LE-S20) gate every change from Phase 4 onward:

* The alias table NEVER stores self-aliases — a canonical id is
  implicitly aliased to itself. Storing ``github:1 → github:1`` would
  invite the circular-alias bug (PRD §2.4 invariants).
* A read failure (corrupt / unparseable file) is a HARD error, NEVER a
  silent fall-through to "treat the auth-provider id as canonical" —
  that is the silent-merge landmine (PRD §1.3, §7 oracle guidance).
* The lookup helper is INTERNAL — never exposed as an HTTP surface
  (AC-11, fifth assertion).

**This is the T-LE-S2 stub.** It pins the public API surface and the
:class:`AliasRow` shape so the Phase 1 storage tasks (T-LE-S3 …) and the
Phase 2 sign-in callbacks (T-LE-S8 …) can import against a stable
contract. Every body raises :class:`NotImplementedError` until T-LE-S3
implements :class:`IdentityAliasStore` and T-LE-S7 implements the
module-level :func:`resolve_canonical` lazy-singleton helper.

Wire format (PRD §2.4 — keys are NEVER canonical identities themselves)::

    {
      "version": 1,
      "aliases": {
        "gitlab:7891011": {
          "canonical": "github:42229769",
          "linked_at": "2026-05-27T22:30:00Z",
          "linked_via_jwt_iat": 1779876543
        }
      },
      "last_modified": "2026-05-27T22:30:00Z"
    }
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Optional


@dataclass(frozen=True)
class AliasRow:
    """One row of the identity-alias table.

    Models a single ``aliases`` entry from ``identity_aliases.json``
    (PRD §2.4). ``provider_id`` is the table KEY — the non-canonical
    ``<provider>:<numeric-id>`` the user authenticated with (e.g.
    ``gitlab:7891011``). The remaining fields are the entry's value.

    Frozen so a row handed back from :meth:`IdentityAliasStore.lookup`
    can't be mutated in place and accidentally written back out of sync
    with the on-disk document — all mutation goes through
    :meth:`IdentityAliasStore.link` / :meth:`IdentityAliasStore.unlink`
    under the file lock (PRD §2.4 write protocol).
    """

    #: The authenticated (non-canonical) ``<provider>:<numeric-id>`` —
    #: the dict key in ``aliases``. NEVER equal to ``canonical`` (the
    #: table stores only NON-identity mappings; self-aliases are
    #: implicit — PRD §2.4 invariants).
    provider_id: str
    #: The canonical ``<provider>:<numeric-id>`` this row points at —
    #: the value the JWT ``sub`` claim carries (PRD §1.1).
    canonical: str
    #: ISO-8601 UTC timestamp the alias row was written (link time).
    linked_at: str
    #: The ``iat`` of the JWT in effect when the link was performed —
    #: audit trail for "who linked this and when" (PRD §2.4 shape).
    linked_via_jwt_iat: int


class IdentityAliasStore:
    """File-backed identity-alias table (``identity_aliases.json``).

    Wraps a single JSON file at the path given to the constructor (tests
    pass a tmpdir; production uses ``~/.openhands/identity_aliases.json``
    via the :func:`resolve_canonical` lazy-singleton helper). All reads
    take ``fcntl.LOCK_SH`` and all writes take ``LOCK_EX`` on the file
    itself, with backup rotation on write (PRD §2.4 write protocol).

    T-LE-S2 stub: constructor records the path; every operation raises
    :class:`NotImplementedError` until T-LE-S3 implements the bodies.
    """

    def __init__(self, path: Path) -> None:
        #: Absolute path to the alias JSON file this store owns. Held as
        #: a :class:`~pathlib.Path` so T-LE-S3's ``_load`` / ``_save``
        #: can lock + atomically-rename against it.
        self.path = Path(path)

    def lookup(self, provider_id: str) -> Optional[AliasRow]:
        """Return the :class:`AliasRow` for ``provider_id``, or ``None``.

        ``None`` means ``provider_id`` is not aliased — i.e. it IS its
        own canonical (self-alias is implicit; the table stores only
        non-identity mappings — PRD §2.4). A corrupt/unparseable file
        MUST raise (T-LE-S6's ``IdentityAliasCorruptedError``), NEVER
        return ``None`` silently (PRD §1.3 silent-merge landmine).
        """
        raise NotImplementedError

    def resolve_canonical(self, candidate_id: str) -> str:
        """Resolve ``candidate_id`` to its canonical user id.

        Returns the aliased canonical if a row exists, else
        ``candidate_id`` itself (the implicit self-alias / first
        sign-in case — PRD §2.3 SIGN-IN PATH step 3).
        """
        raise NotImplementedError

    def link(self, provider_id: str, canonical: str) -> None:
        """Write the alias row ``provider_id → canonical`` (PRD §2.3 LINK).

        Refuses to store a self-alias (``provider_id == canonical``) —
        that invariant lives here so neither the link callback nor the
        merge endpoint can corrupt the table (PRD §2.4 invariants).
        Takes ``LOCK_EX`` and rotates a ``.bak.<ts>`` snapshot.
        """
        raise NotImplementedError

    def unlink(self, provider_id: str) -> None:
        """Remove the alias row for ``provider_id`` if present.

        Idempotent (PRD §1.2 ``DELETE /linked-providers`` semantics):
        unlinking an absent provider id is not an error.
        """
        raise NotImplementedError

    def all_for_canonical(self, canonical: str) -> list[AliasRow]:
        """Return every alias row pointing at ``canonical``.

        Powers the ``GET /api/v1/auth/linked-providers`` and
        ``/whoami`` surfaces (PRD §1.2). A canonical with zero linked
        secondary providers returns ``[]`` — that's valid, not an error
        (PRD §2.4 invariants).
        """
        raise NotImplementedError


def resolve_canonical(candidate_id: str) -> str:
    """Module-level lazy-singleton convenience for the OAuth callbacks.

    Constructs (once) the :class:`IdentityAliasStore` over the global
    ``~/.openhands/identity_aliases.json`` and delegates to its
    :meth:`~IdentityAliasStore.lookup`, returning the canonical user id
    (or ``candidate_id`` itself when not aliased). This is the single
    call the GitHub/GitLab login callbacks make before ``_mint_jwt``
    (PRD §2.2). T-LE-S7 implements the lazy-singleton body.
    """
    raise NotImplementedError
