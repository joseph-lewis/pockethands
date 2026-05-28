"""Unit tests for ``openhands.server.auth.provider_token_store`` (T-GL-S11).

PRD §2.3 + §3 mandate four invariants on this module:

1. **Never-clobber-other-keys** — writing the ``gitlab`` provider key
   MUST NOT clear an existing ``github`` key (and vice-versa). The
   document is multi-tenant across providers; the upstream GitHub OAuth
   callback owns ``github`` and this PRD's GitLab callback owns
   ``gitlab``. A clobber would silently log the user out of GitHub.
2. **Per-user isolation** — the on-disk path is constructed server-side
   ONLY from a sanitised JWT-derived ``user_id``. The regex
   ``^[a-z]+:[0-9]+$`` rejects anything that could path-traverse
   (``../``), reference an absolute path, or otherwise escape
   ``~/.openhands/users/<sub>/``. AGENTS.md rule 3 treats this as the
   highest-priority invariant.
3. **Concurrency safety** — two writers racing on the SAME provider key
   must serialise (last-write-wins) without producing a corrupted JSON
   document. Writers racing on DIFFERENT provider keys must both land.
   ``fcntl.flock(LOCK_EX)`` is the implementation's guarantee.
4. **Idempotent delete** — deleting a missing key (or a missing file)
   returns ``False`` rather than raising; the linked-providers DELETE
   handler (T-GL-S7) maps the return to HTTP 204 either way.

The tests use the ``temp_openhands_home`` fixture from
``conftest.py`` so ``Path.home()`` resolves to a tmp dir with two
pre-seeded user state directories (``github:111`` + ``github:222``).
The store creates the user dir on-demand if absent — the pre-seeding
just lets the isolation tests assert "user B's directory is untouched".
"""
from __future__ import annotations

import json
import os
import threading
from pathlib import Path

import pytest

from openhands.server.auth import provider_token_store
from openhands.server.auth.provider_token_store import (
    InvalidProvider,
    InvalidUserId,
    PROVIDER_TOKENS_FILENAME,
    ProviderTokenStoreCorrupted,
    delete_provider_token,
    read,
    set_provider_token,
)

#: Canonical user_id used across the happy-path tests. Matches PRD §2.3
#: shape ``^[a-z]+:[0-9]+$`` and is one of the two dirs pre-seeded by
#: ``temp_openhands_home`` (see conftest ``USER_ID_A``).
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: Payload shapes match the wire format documented in the module
#: docstring — ``token`` + ``user_id`` + ``host`` are the upstream
#: ``Secrets`` core fields; GitLab adds the PocketHands extras
#: (``refresh_token``, ``username``, ``linked_at``) which must round-trip
#: verbatim.
GITHUB_PAYLOAD = {
    'token': 'gho_test_github_token',
    'user_id': '12345',
    'host': 'github.com',
}
GITLAB_PAYLOAD = {
    'token': 'glab-test-gitlab-token',
    'refresh_token': 'glab-refresh-fixture',
    'user_id': '9001',
    'host': 'gitlab.com',
    'username': 'octocat-gl',
    'linked_at': '2026-05-25T20:00:00Z',
}


# ─── Round-trip happy path ──────────────────────────────────────────────


def test_write_gitlab_then_read_returns_payload(temp_openhands_home: Path):
    """``set_provider_token`` followed by ``read`` round-trips the payload.

    The first invariant: a value written for ``gitlab`` is recoverable
    by ``read()`` against the same ``user_id``. Validates the basic
    write→serialise→deserialise→read pipeline end-to-end.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    result = read(USER_ID_A)

    assert result == {'gitlab': GITLAB_PAYLOAD}


def test_read_missing_file_returns_empty_dict(temp_openhands_home: Path):
    """``read()`` on a user with no ``provider_tokens.json`` returns ``{}``.

    The linked-providers GET handler (T-GL-S7) relies on this — a user
    who has only just signed in (GitHub OAuth landed the JWT but the
    callback didn't write tokens yet) must read as "no providers" not
    raise FileNotFoundError. ``temp_openhands_home`` seeds the dir but
    not the file.
    """
    assert read(USER_ID_A) == {}


def test_read_missing_user_dir_returns_empty_dict(
    temp_openhands_home: Path, tmp_path: Path
):
    """``read()`` returns ``{}`` even if the per-user dir doesn't exist.

    A user_id whose dir was never created (e.g. a JWT for a fresh
    install before any OAuth callback fired) MUST NOT raise — the
    handler treats absent state as "no providers linked", same as an
    empty file.
    """
    fresh_user_id = 'github:9999'
    home = Path(os.environ['HOME'])
    # Confirm the dir really is absent (conftest seeded only ``github:111``
    # and ``github:222`` — anything else is a clean slate).
    assert not (home / '.openhands' / 'users' / fresh_user_id).exists()

    assert read(fresh_user_id) == {}


def test_set_creates_user_dir_and_file_with_owner_only_perms(
    temp_openhands_home: Path,
):
    """First-time write creates the per-user dir + file with 0o700/0o600.

    Per the module docstring: dirs are mkdir'd with ``0o700`` and the
    file with ``0o600``. We test this on POSIX only (skip on Windows
    where the bits don't map cleanly). The pre-seeded ``github:111``
    dir in the fixture was created by ``mkdir`` without mode, so we
    use a fresh user_id that exercises the on-demand path.
    """
    fresh_user_id = 'github:7777'
    set_provider_token(fresh_user_id, 'gitlab', GITLAB_PAYLOAD)

    home = Path(os.environ['HOME'])
    user_dir = home / '.openhands' / 'users' / fresh_user_id
    token_file = user_dir / PROVIDER_TOKENS_FILENAME

    assert user_dir.is_dir()
    assert token_file.is_file()
    # POSIX-only — Windows lacks meaningful mode bits.
    if os.name == 'posix':
        assert (user_dir.stat().st_mode & 0o777) == 0o700
        assert (token_file.stat().st_mode & 0o777) == 0o600


# ─── Never-clobber invariant (PRD §2.3) ─────────────────────────────────


def test_write_two_providers_keeps_both(temp_openhands_home: Path):
    """Writing ``gitlab`` after ``github`` preserves ``github``.

    This is THE never-clobber test. If a future refactor accidentally
    truncates the document before writing, ``github`` would disappear
    and the user would silently lose their primary login. The store's
    contract is read→merge→write under one lock.
    """
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    result = read(USER_ID_A)

    assert result == {'github': GITHUB_PAYLOAD, 'gitlab': GITLAB_PAYLOAD}


def test_write_two_providers_reverse_order_keeps_both(
    temp_openhands_home: Path,
):
    """Same as above but ``gitlab`` first — order-independence guard.

    The merge step uses dict assignment which is order-insensitive, but
    explicitly testing the other ordering catches any future code that
    accidentally special-cases "github goes first".
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)

    result = read(USER_ID_A)

    assert result == {'github': GITHUB_PAYLOAD, 'gitlab': GITLAB_PAYLOAD}


def test_overwriting_same_provider_key_replaces_payload(
    temp_openhands_home: Path,
):
    """A second write to ``gitlab`` REPLACES (not merges) the prior payload.

    The merge happens at the top-level only — writing ``gitlab`` with a
    new payload swaps the whole object, it does not deep-merge the
    contained fields. This matches upstream ``Secrets`` semantics: a
    re-link replaces the token entirely.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    new_payload = {**GITLAB_PAYLOAD, 'token': 'glab-rotated-token'}

    set_provider_token(USER_ID_A, 'gitlab', new_payload)

    assert read(USER_ID_A) == {'gitlab': new_payload}


def test_delete_gitlab_preserves_github(temp_openhands_home: Path):
    """Deleting ``gitlab`` MUST leave ``github`` intact.

    The other half of the never-clobber invariant. T-GL-S7's DELETE
    handler unlinks GitLab; the user's GitHub login MUST survive.
    """
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    removed = delete_provider_token(USER_ID_A, 'gitlab')

    assert removed is True
    assert read(USER_ID_A) == {'github': GITHUB_PAYLOAD}


def test_delete_missing_provider_returns_false(temp_openhands_home: Path):
    """Deleting a key not in the file returns ``False`` (no raise).

    The DELETE handler treats this as 204-idempotent — second DELETE
    after a successful first one MUST return cleanly.
    """
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)

    removed = delete_provider_token(USER_ID_A, 'gitlab')

    assert removed is False
    assert read(USER_ID_A) == {'github': GITHUB_PAYLOAD}


def test_delete_missing_file_returns_false(temp_openhands_home: Path):
    """Deleting from a user with no ``provider_tokens.json`` returns False.

    Bare-fresh-user case: no file on disk, idempotent DELETE still
    returns 204. The store short-circuits on ``path.exists()`` before
    acquiring the lock.
    """
    removed = delete_provider_token(USER_ID_A, 'gitlab')
    assert removed is False


def test_delete_last_provider_leaves_empty_dict_on_disk(
    temp_openhands_home: Path,
):
    """Deleting the only key leaves a valid empty-object JSON document.

    Not strictly required by the API contract (``read`` returns ``{}``
    either way), but documents the on-disk state — a future operator
    inspecting the file should see ``{}``, not a stale single-key
    document or an empty file.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    delete_provider_token(USER_ID_A, 'gitlab')

    home = Path(os.environ['HOME'])
    token_file = home / '.openhands' / 'users' / USER_ID_A / PROVIDER_TOKENS_FILENAME
    raw = token_file.read_text(encoding='utf-8')
    assert json.loads(raw) == {}


# ─── Per-user isolation ─────────────────────────────────────────────────


def test_write_to_user_a_does_not_touch_user_b(temp_openhands_home: Path):
    """Writing under user A's id does NOT mutate user B's directory.

    Cross-user isolation: a token write for ``github:111`` MUST land in
    ``.openhands/users/github:111/`` and nowhere else. We probe user
    B's path directly to confirm no file was ever created there.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)

    home = Path(os.environ['HOME'])
    user_b_file = (
        home / '.openhands' / 'users' / USER_ID_B / PROVIDER_TOKENS_FILENAME
    )
    assert not user_b_file.exists()
    assert read(USER_ID_B) == {}


def test_delete_under_user_a_does_not_touch_user_b(
    temp_openhands_home: Path,
):
    """User A's DELETE leaves user B's tokens intact.

    The companion to the write-isolation test — if A unlinks GitLab,
    B's GitLab link is undisturbed. This invariant is also tested at
    the route level (T-GL-S20) but the store is the lowest layer that
    can prove it, so we assert it here too.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    set_provider_token(USER_ID_B, 'gitlab', GITLAB_PAYLOAD)

    delete_provider_token(USER_ID_A, 'gitlab')

    assert read(USER_ID_A) == {}
    assert read(USER_ID_B) == {'gitlab': GITLAB_PAYLOAD}


# ─── Concurrent writes (fcntl.flock serialisation) ──────────────────────


def test_concurrent_writes_same_provider_no_corruption(
    temp_openhands_home: Path,
):
    """Two threads racing on the same key produce a valid JSON document.

    Last-write-wins is what the lock guarantees; we cannot determine
    which thread wrote last (the scheduler decides), so we assert two
    weaker but provable properties:

    * The on-disk JSON is parseable (no half-written tail).
    * The final value for ``gitlab`` is ONE OF the two payloads written
      — not a mix-and-match of fields from both.

    ``fcntl.flock`` is advisory and operates on the open-file
    description level, so the two threads — which each call
    ``os.open`` independently inside ``_locked_fd`` — serialise via
    the kernel lock queue. Without the lock, the read→modify→write
    cycle would race and the assertion below would fail
    intermittently.
    """
    payload_alpha = {**GITLAB_PAYLOAD, 'token': 'glab-thread-alpha'}
    payload_beta = {**GITLAB_PAYLOAD, 'token': 'glab-thread-beta'}
    # Pre-create the user dir so neither thread has to mkdir under contention
    # — that's an OS-level race we don't want to conflate with the JSON one.
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)

    iterations = 25
    errors: list[BaseException] = []

    def write_loop(payload: dict) -> None:
        try:
            for _ in range(iterations):
                set_provider_token(USER_ID_A, 'gitlab', payload)
        except BaseException as exc:  # pragma: no cover - assertion path
            errors.append(exc)

    t1 = threading.Thread(target=write_loop, args=(payload_alpha,))
    t2 = threading.Thread(target=write_loop, args=(payload_beta,))
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    assert errors == [], f'thread raised: {errors[0]!r}'

    final = read(USER_ID_A)
    # ``github`` must still be present — concurrent ``gitlab`` writes
    # never clobber a sibling key.
    assert final.get('github') == GITHUB_PAYLOAD
    # ``gitlab`` is exactly one of the two written payloads — never a
    # half-applied merge of fields from both.
    assert final.get('gitlab') in (payload_alpha, payload_beta)


def test_concurrent_writes_different_providers_both_land(
    temp_openhands_home: Path,
):
    """Threads writing distinct provider keys both end up in the document.

    The never-clobber invariant under concurrency. Without the
    read→modify→write lock, thread A's read could happen before thread
    B's write but A's write could happen after B's — A would overwrite
    B's key with stale data. With the lock, B's write composes with
    A's because A reads the post-B state.
    """
    iterations = 25
    errors: list[BaseException] = []

    def write_github() -> None:
        try:
            for _ in range(iterations):
                set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)
        except BaseException as exc:  # pragma: no cover - assertion path
            errors.append(exc)

    def write_gitlab() -> None:
        try:
            for _ in range(iterations):
                set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
        except BaseException as exc:  # pragma: no cover - assertion path
            errors.append(exc)

    t1 = threading.Thread(target=write_github)
    t2 = threading.Thread(target=write_gitlab)
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    assert errors == [], f'thread raised: {errors[0]!r}'
    final = read(USER_ID_A)
    assert final == {'github': GITHUB_PAYLOAD, 'gitlab': GITLAB_PAYLOAD}


# ─── user_id validation (AGENTS.md rule 3 — path-traversal guard) ───────


@pytest.mark.parametrize(
    'bad_user_id',
    [
        # Path-traversal attempts — the explicit malicious case from the PRD.
        '../../../etc/passwd',
        '../escape',
        # Absolute paths — must never be interpreted as such.
        '/etc/passwd',
        '/tmp/whatever',
        # Wrong character classes in the id half.
        'github:abc',
        'github:111a',
        'github:',
        # Wrong character classes in the provider half.
        'GitHub:111',
        'GIT:111',
        'git-hub:111',
        '1github:111',
        ':111',
        # Missing separator entirely.
        'github111',
        'github_111',
        # Empty / whitespace.
        '',
        ' ',
        'github:111 ',
        ' github:111',
        # Trailing newline — the ``\A``/``\Z`` anchoring docstring calls this
        # out explicitly as a foot-gun if ``^``/``$`` were used instead.
        'github:111\n',
        # Multi-segment / extra colons.
        'github:111:extra',
        # Non-string types.
        None,
        12345,
        b'github:111',
        ['github:111'],
        {'sub': 'github:111'},
    ],
)
def test_invalid_user_id_rejected(
    temp_openhands_home: Path, bad_user_id
):
    """All non-canonical ``user_id`` shapes raise :class:`InvalidUserId`.

    The regex is the ONLY defence against path-traversal at this layer.
    Every code path (``read``, ``set_provider_token``,
    ``delete_provider_token``) validates BEFORE touching the
    filesystem, so a malicious id can never construct a Path outside
    ``~/.openhands/users/``.
    """
    with pytest.raises(InvalidUserId):
        read(bad_user_id)
    with pytest.raises(InvalidUserId):
        set_provider_token(bad_user_id, 'gitlab', GITLAB_PAYLOAD)
    with pytest.raises(InvalidUserId):
        delete_provider_token(bad_user_id, 'gitlab')


def test_invalid_user_id_does_not_create_files(temp_openhands_home: Path):
    """A rejected ``user_id`` MUST NOT have any filesystem side-effect.

    Belt-and-braces: even if the regex caught the input, a buggy
    implementation might validate-then-write. Confirm the path-traversal
    candidate ``../../../etc/passwd`` leaves the home tree pristine.
    """
    home = Path(os.environ['HOME'])
    snapshot_before = sorted(p.relative_to(home) for p in home.rglob('*'))

    with pytest.raises(InvalidUserId):
        set_provider_token(
            '../../../etc/passwd', 'gitlab', GITLAB_PAYLOAD
        )

    snapshot_after = sorted(p.relative_to(home) for p in home.rglob('*'))
    assert snapshot_after == snapshot_before


# ─── provider validation ────────────────────────────────────────────────


@pytest.mark.parametrize(
    'bad_provider',
    [
        '',
        'GitLab',
        'gitlab-ce',  # hyphen disallowed
        'gitlab1',  # digit disallowed
        'gitlab ',
        ' gitlab',
        'gitlab\n',
        '../etc',
        '/etc',
        None,
        12345,
        b'gitlab',
        ['gitlab'],
    ],
)
def test_invalid_provider_rejected(
    temp_openhands_home: Path, bad_provider
):
    """Non-canonical provider keys raise :class:`InvalidProvider`.

    The provider regex ``^[a-z_]+$`` matches upstream's
    ``ProviderType.value`` set (``github``, ``gitlab``,
    ``bitbucket_data_center``, ``azure_devops``). Anything else is a
    contract violation — fail loud rather than write a corrupt
    document.
    """
    with pytest.raises(InvalidProvider):
        set_provider_token(USER_ID_A, bad_provider, GITLAB_PAYLOAD)
    with pytest.raises(InvalidProvider):
        delete_provider_token(USER_ID_A, bad_provider)


def test_set_rejects_non_dict_payload(temp_openhands_home: Path):
    """``payload`` must be a dict — anything else raises ``TypeError``.

    The on-disk shape is a JSON object of objects; allowing a list or
    string at the value level would break upstream ``Secrets``
    deserialisation. Validate at the boundary.
    """
    for bad_payload in (None, 'token-string', ['a', 'b'], 42, b'bytes'):
        with pytest.raises(TypeError):
            set_provider_token(USER_ID_A, 'gitlab', bad_payload)


# ─── Corrupted-file handling ────────────────────────────────────────────


def test_read_on_corrupted_json_raises(temp_openhands_home: Path):
    """Garbled JSON triggers :class:`ProviderTokenStoreCorrupted`.

    The store deliberately does NOT auto-recover by clobbering — an
    operator-triage error is preferable to silent token loss. The
    runbook (T-GL-D1) documents manual repair.
    """
    home = Path(os.environ['HOME'])
    token_file = (
        home / '.openhands' / 'users' / USER_ID_A / PROVIDER_TOKENS_FILENAME
    )
    token_file.write_text('{this is not valid json', encoding='utf-8')

    with pytest.raises(ProviderTokenStoreCorrupted):
        read(USER_ID_A)


def test_read_on_non_object_root_raises(temp_openhands_home: Path):
    """A JSON array (or any non-object root) is rejected as corrupted.

    The document contract is "object of provider→payload". A list at
    the root would break the merge logic — fail loud.
    """
    home = Path(os.environ['HOME'])
    token_file = (
        home / '.openhands' / 'users' / USER_ID_A / PROVIDER_TOKENS_FILENAME
    )
    token_file.write_text('["github", "gitlab"]', encoding='utf-8')

    with pytest.raises(ProviderTokenStoreCorrupted):
        read(USER_ID_A)


def test_read_on_empty_file_returns_empty_dict(temp_openhands_home: Path):
    """A zero-byte file reads as ``{}`` rather than raising.

    Edge case — a write that crashed between ``ftruncate(0)`` and the
    JSON write would leave an empty file. The store treats this as
    "no tokens" (same as the file-absent case) so the user can still
    re-link. The fsync in ``_write_fd`` makes this window vanishingly
    narrow in practice; we test it for completeness anyway.
    """
    home = Path(os.environ['HOME'])
    token_file = (
        home / '.openhands' / 'users' / USER_ID_A / PROVIDER_TOKENS_FILENAME
    )
    token_file.write_text('', encoding='utf-8')

    assert read(USER_ID_A) == {}


# ─── On-disk shape (operator inspection) ────────────────────────────────


def test_on_disk_json_is_human_readable_and_sorted(
    temp_openhands_home: Path,
):
    """The serialised document is indented + key-sorted.

    The module's ``_write_fd`` uses ``indent=2, sort_keys=True`` so an
    operator can ``cat provider_tokens.json`` to triage. Pin the shape
    so a future refactor that switches to compact JSON gets caught.
    """
    set_provider_token(USER_ID_A, 'gitlab', GITLAB_PAYLOAD)
    set_provider_token(USER_ID_A, 'github', GITHUB_PAYLOAD)

    home = Path(os.environ['HOME'])
    token_file = (
        home / '.openhands' / 'users' / USER_ID_A / PROVIDER_TOKENS_FILENAME
    )
    raw = token_file.read_text(encoding='utf-8')

    # Indented (newlines present, leading-space indent in the body).
    assert '\n' in raw
    assert '  ' in raw
    # Keys sorted at the top level — github comes before gitlab.
    parsed = json.loads(raw)
    assert list(parsed.keys()) == ['github', 'gitlab']
    # Round-trips equivalently through ``read``.
    assert read(USER_ID_A) == parsed
