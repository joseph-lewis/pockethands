"""Identity-alias table — the "login with either GitHub or GitLab" core.

T-LE-S2 / T-LE-S3 / PRD §1.1 + §2.3 + §2.4 (``.ralph/prd.md`` — *Login
With Either (GitHub OR GitLab, with Identity Aliasing)*).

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

**T-LE-S3 implements :class:`IdentityAliasStore`** — the file-backed
storage class wrapping ``identity_aliases.json``. **T-LE-S7 wires the
module-level :func:`resolve_canonical` lazy-singleton** over the global
path (resolved beside the per-user ``users/`` tree — see
:func:`_default_alias_path`); it is the single call the GitHub/GitLab
login callbacks make before ``_mint_jwt`` (PRD §2.2).

Concurrency model (PRD §2.4 — "the lock is the file itself; no separate
lockfile"). Reads take ``fcntl.LOCK_SH`` (so concurrent lookups don't
block each other); writes take ``LOCK_EX`` and hold it across the ENTIRE
read-mutate-write critical section. The durable write is the in-place
``seek(0)+truncate+write+fsync`` pattern of the sibling
``provider_token_store.py`` (which PRD §2.4 cites "for the pattern"),
NOT ``tmp + rename``: an atomic rename replaces the inode and silently
voids the ``flock`` held on the original fd, so two concurrent linkers
would lose a row — exactly the failure the AC-14 / T-LE-S5 concurrent
test forbids. Keeping the lock on the persistent inode and writing in
place is what serialises racing writers cleanly (last-writer reads the
prior writer's row, so no row is lost). Each write first snapshots the
pre-write bytes to a ``.bak.<ts>`` file (PRD §2.4 step 4), keeping the
most recent :data:`_BACKUP_KEEP` backups.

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

import fcntl
import json
import os
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator, Optional

from . import provider_token_store

#: Wire-format schema version stamped into a freshly created document
#: (PRD §2.4 shape). Read back verbatim and preserved on write — never
#: downgraded — so a future migration can branch on it.
_SCHEMA_VERSION = 1

#: How many ``.bak.<ts>`` snapshots to retain per file (PRD §2.4 step 4:
#: "keep the last 10 backups; delete older").
_BACKUP_KEEP = 10

#: Owner-only permissions for the alias file and its backups (PRD §2.4
#: step 4 chmods backups 0o600; the live file holds the same isolation
#: data so it gets the same mode).
_FILE_MODE = 0o600

#: File name of the GLOBAL identity-alias document (PRD §2.4). It lives
#: at ``<openhands-root>/identity_aliases.json`` — a SIBLING of the
#: per-user ``users/`` tree, deliberately NOT inside any per-user dir.
_ALIAS_FILENAME = 'identity_aliases.json'


class IdentityAliasCorruptedError(RuntimeError):
    """``identity_aliases.json`` exists but is not a usable alias document.

    Raised when the file is syntactically invalid JSON, has a non-object
    root, an ``aliases`` value that is not an object, or an individual
    alias entry missing its ``canonical`` field. PRD §1.3 mandates a HARD
    error here (the OAuth callbacks translate it to HTTP 503): silently
    treating a corrupt table as empty would let a returning user fall
    through to a fresh account under their auth-provider id — the
    silent-merge landmine. Recovery is operator-side, from a
    ``identity_aliases.json.bak.<ts>`` snapshot. The T-LE-S6 / AC-12 test
    asserts :meth:`IdentityAliasStore.lookup` raises this, never returns
    ``None`` silently, on a malformed file.
    """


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


def _now_iso() -> str:
    """Return the current UTC time as ``YYYY-MM-DDTHH:MM:SSZ`` (PRD §2.4 shape)."""
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _empty_doc() -> dict[str, Any]:
    """Return a fresh empty alias document (PRD §2.4 "if missing" default)."""
    return {'version': _SCHEMA_VERSION, 'aliases': {}, 'last_modified': None}


class IdentityAliasStore:
    """File-backed identity-alias table (``identity_aliases.json``).

    Wraps a single JSON file at the path given to the constructor (tests
    pass a tmpdir; production uses ``~/.openhands/identity_aliases.json``
    via the :func:`resolve_canonical` lazy-singleton helper). All reads
    take ``fcntl.LOCK_SH`` and all writes take ``LOCK_EX`` on the file
    itself, with backup rotation on write (PRD §2.4 write protocol).
    """

    def __init__(self, path: Path) -> None:
        #: Absolute path to the alias JSON file this store owns. Held as
        #: a :class:`~pathlib.Path` so ``_load`` / ``_save`` can lock +
        #: write against it.
        self.path = Path(path)

    # ── public read surface (LOCK_SH) ────────────────────────────────

    def lookup(self, provider_id: str) -> Optional[AliasRow]:
        """Return the :class:`AliasRow` for ``provider_id``, or ``None``.

        ``None`` means ``provider_id`` is not aliased — i.e. it IS its
        own canonical (self-alias is implicit; the table stores only
        non-identity mappings — PRD §2.4). A corrupt/unparseable file
        MUST raise :class:`IdentityAliasCorruptedError` (T-LE-S6 / AC-12),
        NEVER return ``None`` silently (PRD §1.3 silent-merge landmine).
        """
        aliases = self._load()['aliases']
        entry = aliases.get(provider_id)
        if entry is None:
            return None
        return self._row(provider_id, entry)

    def resolve_canonical(self, candidate_id: str) -> str:
        """Resolve ``candidate_id`` to its canonical user id.

        Returns the aliased canonical if a row exists, else
        ``candidate_id`` itself (the implicit self-alias / first
        sign-in case — PRD §2.3 SIGN-IN PATH step 3). Propagates
        :class:`IdentityAliasCorruptedError` so a corrupt table fails
        the sign-in loudly (PRD §1.3) rather than minting a JWT under
        the wrong ``sub``.
        """
        row = self.lookup(candidate_id)
        return row.canonical if row is not None else candidate_id

    def all_for_canonical(self, canonical: str) -> list[AliasRow]:
        """Return every alias row pointing at ``canonical``.

        Powers the ``GET /api/v1/auth/linked-providers`` and
        ``/whoami`` surfaces (PRD §1.2). A canonical with zero linked
        secondary providers returns ``[]`` — that's valid, not an error
        (PRD §2.4 invariants).
        """
        aliases = self._load()['aliases']
        return [
            self._row(provider_id, entry)
            for provider_id, entry in aliases.items()
            if isinstance(entry, dict) and entry.get('canonical') == canonical
        ]

    # ── public write surface (LOCK_EX, read-mutate-write atomic) ──────

    def link(
        self,
        provider_id: str,
        canonical: str,
        *,
        linked_via_jwt_iat: Optional[int] = None,
    ) -> None:
        """Write the alias row ``provider_id → canonical`` (PRD §2.3 LINK).

        Refuses to store a self-alias (``provider_id == canonical``) —
        that invariant lives here so neither the link callback nor the
        merge endpoint can corrupt the table (PRD §2.4 invariants).
        Setting a row whose key already exists overwrites it (re-link
        after unlink is allowed — PRD §2.4 invariants).

        ``linked_via_jwt_iat`` records the ``iat`` of the JWT in effect
        when the link was performed (PRD §2.4 shape). It is keyword-only
        and optional so the storage layer keeps the two-positional
        ``link(provider_id, canonical)`` contract the T-LE-S16 callback
        calls with; when omitted it falls back to the current epoch
        second (the link time), which the callback can later override
        with the real JWT ``iat``.

        Holds ``LOCK_EX`` across read+mutate+backup+write and rotates a
        ``.bak.<ts>`` snapshot of the pre-write state.
        """
        if provider_id == canonical:
            raise ValueError(
                'refusing to store a self-alias '
                f'({provider_id!r} == {canonical!r}); self-aliases are '
                'implicit (PRD §2.4 invariants)'
            )
        iat = int(time.time()) if linked_via_jwt_iat is None else int(
            linked_via_jwt_iat
        )
        with self._locked_fd(exclusive=True, create=True) as fd:
            doc = self._read_fd(fd)
            doc['aliases'][provider_id] = {
                'canonical': canonical,
                'linked_at': _now_iso(),
                'linked_via_jwt_iat': iat,
            }
            self._save(fd, doc)

    def unlink(self, provider_id: str) -> None:
        """Remove the alias row for ``provider_id`` if present.

        Idempotent (PRD §1.2 ``DELETE /linked-providers`` semantics):
        unlinking an absent provider id — or against a file that does
        not exist yet — is not an error and writes nothing (so no
        spurious backup is rotated for a no-op). Holds ``LOCK_EX``
        across read+mutate+backup+write when a row is actually removed.
        """
        if not self.path.exists():
            return
        with self._locked_fd(exclusive=True, create=False) as fd:
            doc = self._read_fd(fd)
            if provider_id not in doc['aliases']:
                return
            del doc['aliases'][provider_id]
            self._save(fd, doc)

    # ── internal helpers ──────────────────────────────────────────────

    @contextmanager
    def _locked_fd(self, *, exclusive: bool, create: bool) -> Iterator[int]:
        """Open :attr:`path` and hold an advisory ``flock`` for the with-block.

        ``exclusive`` selects ``LOCK_EX`` (writers) vs ``LOCK_SH``
        (readers). ``create`` adds ``O_CREAT`` so a first-time writer
        need not pre-touch the file. The lock is acquired on a single
        ``os.open`` file description (unique fd), so the kernel's
        advisory ``flock`` queue serialises threads in this process AND
        processes / containers sharing the volume (mirrors
        ``provider_token_store._locked_fd``).
        """
        self.path.parent.mkdir(parents=True, exist_ok=True)
        flags = os.O_RDWR | (os.O_CREAT if create else 0)
        fd = os.open(str(self.path), flags, _FILE_MODE)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH)
            try:
                yield fd
            finally:
                fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)

    def _load(self) -> dict[str, Any]:
        """Shared-lock (``LOCK_SH``) read of the whole document.

        Returns the parsed document — with ``aliases`` guaranteed
        present as a dict — or a fresh :func:`_empty_doc` when the file
        is missing or empty. Raises :class:`IdentityAliasCorruptedError`
        on malformed content (PRD §1.3).
        """
        if not self.path.exists():
            return _empty_doc()
        with self._locked_fd(exclusive=False, create=False) as fd:
            return self._read_fd(fd)

    def _read_fd(self, fd: int) -> dict[str, Any]:
        """Decode the JSON document at the start of ``fd`` (caller holds the lock).

        An empty file yields a fresh :func:`_empty_doc`. Any non-object
        root, an ``aliases`` value that is not an object, or invalid JSON
        raises :class:`IdentityAliasCorruptedError` (PRD §1.3 — never a
        silent empty). The returned dict always has a dict ``aliases``
        key so the public methods can index it unconditionally.
        """
        raw = self._read_raw(fd)
        if not raw.strip():
            return _empty_doc()
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise IdentityAliasCorruptedError(
                f'identity_aliases.json is not valid JSON: {exc}'
            ) from exc
        if not isinstance(parsed, dict):
            raise IdentityAliasCorruptedError(
                'identity_aliases.json root must be a JSON object'
            )
        aliases = parsed.get('aliases', {})
        if not isinstance(aliases, dict):
            raise IdentityAliasCorruptedError(
                'identity_aliases.json "aliases" must be a JSON object'
            )
        parsed['aliases'] = aliases
        return parsed

    @staticmethod
    def _read_raw(fd: int) -> bytes:
        """Read the entire file behind ``fd`` from offset 0."""
        os.lseek(fd, 0, os.SEEK_SET)
        chunks: list[bytes] = []
        while True:
            buf = os.read(fd, 65536)
            if not buf:
                break
            chunks.append(buf)
        return b''.join(chunks)

    def _row(self, provider_id: str, entry: Any) -> AliasRow:
        """Build an :class:`AliasRow` from a stored ``aliases`` entry.

        Treats a non-object entry or a missing ``canonical`` field as
        corruption (PRD §1.3) rather than fabricating a row.
        """
        if not isinstance(entry, dict) or 'canonical' not in entry:
            raise IdentityAliasCorruptedError(
                f'alias entry for {provider_id!r} is malformed: {entry!r}'
            )
        return AliasRow(
            provider_id=provider_id,
            canonical=entry['canonical'],
            linked_at=entry.get('linked_at', ''),
            linked_via_jwt_iat=int(entry.get('linked_via_jwt_iat', 0) or 0),
        )

    def _save(self, fd: int, doc: dict[str, Any]) -> None:
        """Backup-rotate the pre-write bytes, then in-place write ``doc``.

        The caller MUST already hold ``LOCK_EX`` on ``fd`` (PRD §2.4
        step 1). Sequence: snapshot the current on-disk bytes to a
        ``.bak.<ts>`` file and prune to :data:`_BACKUP_KEEP` (step 4),
        then ``seek(0)+truncate+write+fsync`` the new document in place
        (the durable, lock-preserving variant of step 5 — see the module
        docstring on why ``tmp + rename`` is unsafe under ``flock``).
        ``version`` is stamped and ``last_modified`` refreshed on the way
        out.
        """
        self._backup(fd)
        doc.setdefault('version', _SCHEMA_VERSION)
        doc['last_modified'] = _now_iso()
        serialised = json.dumps(
            doc, indent=2, sort_keys=True, ensure_ascii=False
        ).encode('utf-8')
        os.lseek(fd, 0, os.SEEK_SET)
        os.ftruncate(fd, 0)
        written = 0
        while written < len(serialised):
            written += os.write(fd, serialised[written:])
        os.fsync(fd)

    def _backup(self, fd: int) -> None:
        """Snapshot the pre-write bytes to ``<path>.bak.<ts>`` (PRD §2.4 step 4).

        Captures the bytes currently behind ``fd`` (the pre-write state;
        a fresh empty file snapshots the empty-document default so every
        write produces a backup — the T-LE-S4 / AC-15 contract). Writes
        the snapshot owner-only (0o600) and prunes all but the newest
        :data:`_BACKUP_KEEP` snapshots.
        """
        raw = self._read_raw(fd)
        if not raw.strip():
            raw = json.dumps(
                _empty_doc(), indent=2, sort_keys=True, ensure_ascii=False
            ).encode('utf-8')
        bak_path = self.path.with_name(
            f'{self.path.name}.bak.{time.time_ns()}'
        )
        bak_fd = os.open(
            str(bak_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, _FILE_MODE
        )
        try:
            os.write(bak_fd, raw)
            os.fsync(bak_fd)
        finally:
            os.close(bak_fd)
        os.chmod(bak_path, _FILE_MODE)
        self._prune_backups()

    def _prune_backups(self) -> None:
        """Delete all but the newest :data:`_BACKUP_KEEP` ``.bak.<ts>`` files."""
        prefix = f'{self.path.name}.bak.'
        backups: list[tuple[int, Path]] = []
        for candidate in self.path.parent.glob(f'{self.path.name}.bak.*'):
            suffix = candidate.name[len(prefix):]
            try:
                ts = int(suffix)
            except ValueError:
                continue
            backups.append((ts, candidate))
        backups.sort(key=lambda item: item[0], reverse=True)
        for _, stale in backups[_BACKUP_KEEP:]:
            try:
                stale.unlink()
            except FileNotFoundError:
                pass


#: Lazily-built process singleton + its construction lock (mirrors the
#: ``oauth_state_store`` module-global idiom). Rebuilt only when the
#: resolved path changes — in production the path is fixed so the store
#: is constructed exactly once; the rebuild-on-change keeps the helper
#: correct under the ``$HOME`` / ``OPENHANDS_USERS_DIR`` monkeypatching
#: the Phase 1–5 test fixtures use between cases.
_store_singleton: Optional[IdentityAliasStore] = None
_store_lock = threading.Lock()


def _default_alias_path() -> Path:
    """Resolve the GLOBAL ``identity_aliases.json`` path (PRD §2.4).

    The alias file is a SIBLING of the per-user ``users/`` tree, so it
    rides the SAME ``OPENHANDS_USERS_DIR`` override
    :func:`provider_token_store._users_root` honours: the deploy points
    that env var at the persisted ``/.openhands/users`` volume, which
    lands the alias file at the persisted ``/.openhands/identity_aliases.json``
    rather than the ephemeral ``/root/.openhands`` (recon
    ``docs/test-reports/2026-05-28-login-with-either-recon.md`` §"roots").
    Resolved fresh on each call (the env may differ between processes /
    tests); :func:`_get_store` caches the resulting store.
    """
    return provider_token_store._users_root().parent / _ALIAS_FILENAME


def _get_store() -> IdentityAliasStore:
    """Return the process-singleton :class:`IdentityAliasStore`.

    Built once over :func:`_default_alias_path` and reused. The store is
    rebuilt only when the resolved path changes — in production the path
    is fixed so this constructs the store exactly once; the rebuild keeps
    the singleton correct when the test fixtures monkeypatch ``$HOME`` /
    ``OPENHANDS_USERS_DIR`` between cases. The lock serialises
    construction so concurrent OAuth callbacks cannot race two stores
    into existence (harmless — both point at the same file — but cheap to
    avoid). The store holds no open handles between calls; the fcntl lock
    on ``identity_aliases.json`` (PRD §2.4) is what actually serialises
    cross-thread / cross-process reads and writes.
    """
    global _store_singleton
    path = _default_alias_path()
    store = _store_singleton
    if store is not None and store.path == path:
        return store
    with _store_lock:
        if _store_singleton is None or _store_singleton.path != path:
            _store_singleton = IdentityAliasStore(path)
        return _store_singleton


def resolve_canonical(candidate_id: str) -> str:
    """Module-level lazy-singleton convenience for the OAuth callbacks.

    Resolves ``candidate_id`` to its canonical user id via the process
    singleton :class:`IdentityAliasStore` over the global
    ``~/.openhands/identity_aliases.json`` (see :func:`_default_alias_path`
    for the exact location + override). Returns the aliased canonical
    when a row exists, else ``candidate_id`` itself (the implicit
    self-alias / first sign-in case — PRD §2.3 SIGN-IN PATH step 3). This
    is the single call the GitHub/GitLab login callbacks make before
    ``_mint_jwt`` (PRD §2.2).

    Propagates :class:`IdentityAliasCorruptedError` so a corrupt table
    fails the sign-in loudly (PRD §1.3 — the callbacks translate it to
    HTTP 503) rather than silently minting a JWT under the wrong ``sub``,
    the silent-merge landmine.
    """
    return _get_store().resolve_canonical(candidate_id)


def lookup(provider_id: str) -> Optional[AliasRow]:
    """Module-level convenience: return ``provider_id``'s alias row or ``None``.

    Delegates to the process-singleton store (see :func:`resolve_canonical`).
    ``None`` means ``provider_id`` is not aliased — it IS its own canonical
    (implicit self-alias, PRD §2.4). Propagates
    :class:`IdentityAliasCorruptedError` so a corrupt table fails the caller
    loudly (PRD §1.3) rather than silently reporting "not linked". The GitLab
    link callback uses this for the already-linked-elsewhere guard (PRD §2.3
    LINK PATH step 3b) before it writes any row.
    """
    return _get_store().lookup(provider_id)


def link(
    provider_id: str,
    canonical: str,
    *,
    linked_via_jwt_iat: Optional[int] = None,
) -> None:
    """Module-level convenience: write the alias row ``provider_id → canonical``.

    Delegates to :meth:`IdentityAliasStore.link` on the process singleton
    (PRD §2.3 LINK PATH step 3d). Refuses a self-alias (``provider_id ==
    canonical``) with :class:`ValueError` — self-aliases are implicit (PRD
    §2.4), so callers guard ``provider_id != canonical`` first. Holds
    ``LOCK_EX`` across the read-mutate-backup-write; this is the single call
    the link callbacks make to persist a link (tracker T-LE-S16).
    """
    _get_store().link(
        provider_id, canonical, linked_via_jwt_iat=linked_via_jwt_iat
    )


def unlink(provider_id: str) -> None:
    """Module-level convenience: remove ``provider_id``'s alias row.

    Delegates to :meth:`IdentityAliasStore.unlink` on the process singleton
    (PRD §1.2 ``DELETE /linked-providers`` semantics). Idempotent — unlinking
    an absent row writes nothing. Also the compensating action when the link
    callback rolls back an alias row it wrote moments before a failed token
    write (tracker T-LE-S16 atomicity).
    """
    _get_store().unlink(provider_id)
