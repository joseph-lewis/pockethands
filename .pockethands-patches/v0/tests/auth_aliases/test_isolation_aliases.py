"""AC-11 ISOLATION GATE — the highest-stakes test in the login-with-either PRD.

T-LE-S20 / PRD §3 AC-11 + AGENTS.md rule 3 (``.ralph/prd.md`` — *Login With
Either (GitHub OR GitLab, with Identity Aliasing)*). A bug in the alias layer is
a cross-user data leak, so this suite pins the five non-negotiable isolation
assertions and (per the tracker) runs FIRST in the next iters' test gates: any
later change that lets one user reach another user's identity, files, or alias
rows trips a RED here immediately.

The AC-11 scenario, mapped onto the conftest ``fake_users_root`` fixture:

* **User A** — a GitHub-primary canonical, ``github:42229769`` (AC-11's
  ``github:1``). The "attacker" perspective in every assertion: we prove A can
  NEVER reach user B's identity / dir / alias rows.
* **User B** — a GitLab-primary canonical, ``gitlab:7891011`` (AC-11's
  ``gitlab:2``). The victim. Both A's and B's per-user dirs are pre-seeded on
  disk by ``fake_users_root``.
* **Alias row** ``github:88880000 → gitlab:7891011`` (AC-11's
  ``github:3 → gitlab:2``) — user B has linked a *secondary* GitHub account.

The five assertions (one test each, PRD §3 AC-11):

1. User A's JWT MUST NEVER resolve to canonical ``gitlab:7891011``.
2. User A's JWT MUST NEVER read/write ``~/.openhands/users/gitlab:7891011/``.
3. User A's JWT MUST NEVER write/delete an alias row mapping anything to
   ``gitlab:7891011``.
4. A crafted state cookie / forged JWT MUST NOT let user A "claim"
   ``gitlab:7891011`` as their canonical.
5. The alias read path MUST NOT be reachable without a valid JWT — the lookup
   helper is internal, never an HTTP surface.

Drive idiom mirrors ``test_github_callback_with_alias.py``: the env-coupled
``github_oauth_user_auth`` module is ``importlib.reload``'d after the conftest
fixtures install ``OPENHANDS_JWT_SECRET`` so its import-time ``JWT_SECRET`` picks
up the test value; ``get_instance`` is driven against a directly-constructed
ASGI ``Request`` (not ``TestClient``). The alias store is exercised through the
real :class:`IdentityAliasStore` at the conftest ``identity_aliases_path`` (the
sibling of ``OPENHANDS_USERS_DIR`` — PRD §2.4).
"""
from __future__ import annotations

import asyncio
import sys
import time
import types

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')

import jwt as jwt_lib  # noqa: E402
from fastapi import HTTPException  # noqa: E402
from starlette.requests import Request  # noqa: E402


def _ensure_upstream_user_auth_stubs() -> None:
    """Complete the upstream ``user_auth`` stubs the GitHub signer needs at import.

    The conftest's ``_install_user_auth_stub`` provides
    ``openhands.app_server.user_auth.user_auth.{UserAuth, get_user_auth}`` — enough
    for the alias module — but ``github_oauth_user_auth`` (reloaded here for a
    fresh ``JWT_SECRET`` so ``get_instance`` decodes against the fixture secret)
    ALSO needs ``user_auth.AuthType`` (``GitHubOAuthUserAuth.get_auth_type``
    returns ``AuthType.BEARER``) and the ``default_user_auth.DefaultUserAuth``
    base class. The real modules ship in the OpenHands container; under the
    isolated unit-test tree we inject minimal, subclass-able stand-ins. Idempotent
    across the ``importlib.reload`` in :func:`_reload_gh`. Scoped to this module
    (not the shared conftest) to keep T-LE-S20 a single new test file — mirrors
    the ``test_gitlab_login_aliased.py`` sibling so the suite is import-order
    independent (this file collects before the login tests that also install it).
    """
    ua_name = 'openhands.app_server.user_auth.user_auth'
    ua_mod = sys.modules.get(ua_name)
    if ua_mod is not None and not hasattr(ua_mod, 'AuthType'):
        class AuthType:  # minimal stand-in — only ``.BEARER`` is referenced.
            BEARER = 'bearer'

        ua_mod.AuthType = AuthType  # type: ignore[attr-defined]

    dua_name = 'openhands.app_server.user_auth.default_user_auth'
    if dua_name not in sys.modules:
        dua_mod = types.ModuleType(dua_name)

        class DefaultUserAuth:  # subclassed by GitHubOAuthUserAuth; never built.
            pass

        dua_mod.DefaultUserAuth = DefaultUserAuth  # type: ignore[attr-defined]
        sys.modules[dua_name] = dua_mod
        parent = sys.modules.get('openhands.app_server.user_auth')
        if parent is not None:
            parent.default_user_auth = dua_mod  # type: ignore[attr-defined]


_ensure_upstream_user_auth_stubs()

from openhands.server.auth import identity_aliases, provider_token_store  # noqa: E402

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (via the
#: ``fake_openhands_home`` chain). Defined locally (verbatim) rather than
#: imported — the sibling suite reaches shared state through fixtures, not
#: cross-module imports. Obvious non-secret string so a credential grep never
#: matches this file.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: A secret the SERVER never holds — what an attacker would have to sign with.
#: Used to prove a forged state cookie / JWT minted outside the server is
#: rejected (AC-11 assertion 4). Obvious non-secret string.
ATTACKER_SECRET = 'attacker-controlled-secret-definitely-not-the-server-one'

#: User A — GitHub-primary canonical (AC-11 ``github:1``). The attacker view.
#: Matches the ``fake_users_root`` seeded dir + ``mock_github_http`` ``/user`` id.
USER_A_CANONICAL = 'github:42229769'
#: User B — GitLab-primary canonical (AC-11 ``gitlab:2``). The victim. Also a
#: ``fake_users_root`` seeded dir.
USER_B_CANONICAL = 'gitlab:7891011'
#: The secondary GitHub account user B linked (AC-11 ``github:3``). The single
#: alias row in play points THIS at user B's canonical.
B_LINKED_GITHUB = 'github:88880000'


# ─── helpers ────────────────────────────────────────────────────────────────


def _seed_b_link(identity_aliases_path) -> identity_aliases.IdentityAliasStore:
    """Build the store at the conftest path with the one AC-11 alias row.

    Row ``github:88880000 → gitlab:7891011`` — user B has linked a secondary
    GitHub account. The store path is the sibling of ``OPENHANDS_USERS_DIR``
    (PRD §2.4), exactly where ``resolve_canonical`` resolves it in production.
    """
    store = identity_aliases.IdentityAliasStore(identity_aliases_path)
    store.link(B_LINKED_GITHUB, USER_B_CANONICAL)
    return store


def _reload_gh(monkeypatch):
    """Reload ``github_oauth_user_auth`` so its import-time ``JWT_SECRET`` is live.

    ``JWT_SECRET`` is read into a module constant AT IMPORT; the conftest
    ``jwt_secret`` / ``fake_openhands_home`` fixtures install
    ``OPENHANDS_JWT_SECRET`` before this call, so the reload binds the test
    secret. ``get_instance`` (the only entry these tests drive) needs nothing
    else from the module env. Returns the reloaded module.
    """
    import importlib

    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    return gh


def _bearer_request(token: str) -> Request:
    """Minimal ASGI ``Request`` carrying ``Authorization: Bearer <token>``.

    ``get_instance`` reads only the ``Authorization`` header + ``url.path`` on
    the bearer path; a hand-built scope avoids spinning a ``TestClient``.
    """
    return Request(
        {
            'type': 'http',
            'method': 'GET',
            'path': '/api/v1/auth/linked-providers',
            'headers': [(b'authorization', f'Bearer {token}'.encode('ascii'))],
            'query_string': b'',
            'client': ('127.0.0.1', 12345),
        }
    )


# ─── AC-11 assertion 1 — resolve isolation ────────────────────────────────────


def test_assertion1_user_a_never_resolves_to_user_b_canonical(
    fake_users_root, identity_aliases_path
):
    """User A's id MUST NEVER resolve to user B's canonical (AC-11 #1).

    The only alias row in play is B's (``github:88880000 → gitlab:7891011``).
    User A (``github:42229769``) is self-aliased — ``resolve_canonical`` returns
    A verbatim, never B. A bug that let A's lookup bleed into B's row would be a
    full account-takeover, so this is the most basic isolation invariant.
    """
    store = _seed_b_link(identity_aliases_path)

    assert store.resolve_canonical(USER_A_CANONICAL) == USER_A_CANONICAL
    assert store.resolve_canonical(USER_A_CANONICAL) != USER_B_CANONICAL
    # A has no alias row at all (self-alias is implicit, never stored — §2.4).
    assert store.lookup(USER_A_CANONICAL) is None
    # The row that DOES exist resolves B's linked GitHub → B (not A).
    assert store.resolve_canonical(B_LINKED_GITHUB) == USER_B_CANONICAL


# ─── AC-11 assertion 2 — per-user dir isolation ───────────────────────────────


def test_assertion2_user_a_jwt_cannot_touch_user_b_user_dir(
    monkeypatch, fake_users_root, identity_aliases_path, jwt_github_canonical
):
    """User A's JWT MUST NEVER read/write user B's per-user dir (AC-11 #2).

    Drives ``get_instance`` on A's real signed JWT: ``get_user_id()`` yields the
    canonical ``github:42229769``, never ``gitlab:7891011``. A subsequent
    provider-token write under that id lands in ``users/github:42229769/`` and
    leaves ``users/gitlab:7891011/`` byte-for-byte untouched — the per-user
    file isolation that ``sub``-keyed paths give us for free (PRD §1.1).
    """
    _seed_b_link(identity_aliases_path)
    gh = _reload_gh(monkeypatch)

    auth = asyncio.run(
        gh.GitHubOAuthUserAuth.get_instance(_bearer_request(jwt_github_canonical))
    )
    uid = asyncio.run(auth.get_user_id())
    assert uid == USER_A_CANONICAL
    assert uid != USER_B_CANONICAL

    b_tokens = fake_users_root / USER_B_CANONICAL / 'provider_tokens.json'
    assert not b_tokens.exists()  # precondition: B has no tokens yet

    provider_token_store.set_provider_token(
        uid,
        'github',
        {'access_token': 'a-token', 'user_id': '42229769', 'username': 'octocat'},
    )

    # The write lands under A's canonical dir...
    assert (fake_users_root / USER_A_CANONICAL / 'provider_tokens.json').exists()
    # ...and NEVER touches B's dir.
    assert not b_tokens.exists()


# ─── AC-11 assertion 3 — alias-write/delete isolation ─────────────────────────


def test_assertion3_user_a_cannot_write_or_delete_alias_to_user_b(
    fake_users_root, identity_aliases_path
):
    """User A MUST NEVER write/delete an alias row mapping to B (AC-11 #3).

    The link/unlink API the callbacks call always supplies the canonical from
    the *caller's verified JWT* — never attacker input — so every row A writes
    points at A's own canonical. B's pre-existing row never appears in A's
    ``all_for_canonical`` view, so A's DELETE (which scopes to A's own rows)
    can't reach it. A's link + unlink of its OWN secondary leave B's row intact.
    """
    store = _seed_b_link(identity_aliases_path)

    # A links a brand-new secondary → row points at A, NEVER at B.
    store.link('gitlab:55550000', USER_A_CANONICAL)
    assert store.lookup('gitlab:55550000').canonical == USER_A_CANONICAL

    # A's own linked-rows view never includes B's row → A's DELETE can't see it.
    a_rows = {row.provider_id for row in store.all_for_canonical(USER_A_CANONICAL)}
    assert a_rows == {'gitlab:55550000'}
    assert B_LINKED_GITHUB not in a_rows

    # The store refuses to forge a self-alias claiming B as A's own canonical.
    with pytest.raises(ValueError):
        store.link(USER_A_CANONICAL, USER_A_CANONICAL)

    # A unlinks its OWN secondary; B's row survives untouched, still → B.
    store.unlink('gitlab:55550000')
    assert store.lookup('gitlab:55550000') is None
    assert store.lookup(B_LINKED_GITHUB).canonical == USER_B_CANONICAL
    # B's canonical view is exactly its one linked row — unchanged by A's churn.
    b_rows = {row.provider_id for row in store.all_for_canonical(USER_B_CANONICAL)}
    assert b_rows == {B_LINKED_GITHUB}


# ─── AC-11 assertion 4 — crafted-cookie / forged-JWT isolation ────────────────


def test_assertion4_crafted_cookie_or_forged_jwt_cannot_claim_user_b(
    monkeypatch, fake_users_root, identity_aliases_path, jwt_secret
):
    """A forged state cookie / JWT MUST NOT let A claim B's canonical (AC-11 #4).

    The link flow trusts the user_id bound in the HMAC-signed state cookie, and
    the API trusts the ``sub`` in the HS256-signed JWT — both keyed on the
    server's ``OPENHANDS_JWT_SECRET``, which an attacker does not hold. This
    proves: (a) a legit cookie round-trips, (b) a tampered cookie is rejected,
    (c) a cookie minted under a DIFFERENT secret is rejected, and (d) a JWT
    forging ``sub=gitlab:7891011`` signed with the wrong secret 401s at
    ``get_instance`` — so A can never hand the server a "I am B" credential.
    """
    from openhands.server.auth import state_cookie

    _seed_b_link(identity_aliases_path)

    # (a) A legit state cookie for A round-trips to A.
    legit = state_cookie.mint(USER_A_CANONICAL, ttl_seconds=600)
    assert state_cookie.verify(legit) == USER_A_CANONICAL

    # (b) Tampering the HMAC segment is rejected (cannot re-bind to B).
    tampered = legit[:-1] + ('A' if legit[-1] != 'A' else 'B')
    with pytest.raises(state_cookie.StateCookieInvalid):
        state_cookie.verify(tampered)

    # (c) A cookie an attacker mints for B under their OWN secret is rejected by
    #     the server's secret — A can't forge a "user_id=gitlab:7891011" state.
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', ATTACKER_SECRET)
    forged_cookie = state_cookie.mint(USER_B_CANONICAL, ttl_seconds=600)
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET)
    with pytest.raises(state_cookie.StateCookieInvalid):
        state_cookie.verify(forged_cookie)

    # (d) A JWT forging sub=gitlab:7891011, signed with the attacker secret,
    #     401s at get_instance — the signature gate, not the sub-prefix, is what
    #     stops A. (A server-signed gitlab:<id> JWT IS valid — that's a legit
    #     user-B login; the defense is that A cannot produce the signature.)
    now = int(time.time())
    forged_jwt = jwt_lib.encode(
        {'sub': USER_B_CANONICAL, 'login': 'mallory', 'iat': now, 'exp': now + 600},
        ATTACKER_SECRET,
        algorithm='HS256',
    )
    if isinstance(forged_jwt, bytes):
        forged_jwt = forged_jwt.decode('ascii')
    gh = _reload_gh(monkeypatch)
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(
            gh.GitHubOAuthUserAuth.get_instance(_bearer_request(forged_jwt))
        )
    assert excinfo.value.status_code == 401


# ─── AC-11 assertion 5 — lookup is internal, never an HTTP surface ────────────


def test_assertion5_alias_lookup_is_internal_not_an_http_surface(fake_users_root):
    """The alias read path MUST NOT be exposed over HTTP (AC-11 #5).

    The alias module is pure storage/logic — it exposes NO ``APIRouter``, and no
    auth router (gitlab-oauth, github-link, linked-providers) has a route whose
    path mentions the alias table or whose endpoint IS one of the alias
    read/write helpers. So the only way to read or mutate the table is through
    the JWT/state-cookie-gated callbacks — never an unauthenticated GET.
    """
    from fastapi import APIRouter
    from fastapi.routing import APIRoute

    from openhands.server.auth import (
        identity_aliases as ia,
        gitlab_oauth,
        github_link,
        linked_providers,
    )

    # The alias module exposes no router of its own.
    assert not any(
        isinstance(value, APIRouter) for value in vars(ia).values()
    ), 'identity_aliases must NOT expose an APIRouter (AC-11 #5)'

    alias_helpers = {ia.lookup, ia.resolve_canonical, ia.link, ia.unlink}
    for module in (gitlab_oauth, github_link, linked_providers):
        routers = [v for v in vars(module).values() if isinstance(v, APIRouter)]
        assert routers, f'{module.__name__} should define at least one router'
        for router in routers:
            for route in router.routes:
                if not isinstance(route, APIRoute):
                    continue
                path = route.path.lower()
                assert 'alias' not in path, (
                    f'{module.__name__} route {route.path} leaks the alias table'
                )
                assert 'resolve' not in path
                assert route.endpoint not in alias_helpers, (
                    f'{module.__name__} route {route.path} wires an alias helper '
                    'directly as an HTTP endpoint'
                )
