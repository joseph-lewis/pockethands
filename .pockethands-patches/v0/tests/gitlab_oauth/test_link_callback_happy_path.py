"""Happy-path tests for ``/auth/gitlab/link/callback`` (T-GL-S16).

PRD §1.2 + §2.2 step 6 + §2.4 + T-GL-S16 mandate that, given a valid
state cookie + matching ``?state=`` query + a fresh ``?code=`` from
GitLab, the callback:

1. Successfully exchanges the code for an access token at
   ``<base>/oauth/token`` (mocked here by
   :class:`tests.gitlab_oauth.conftest.MockGitLabHTTP`).
2. Calls ``GET <base>/api/v4/user`` with the access token in the
   ``Authorization: Bearer`` header.
3. Writes the per-user ``provider_tokens.json`` at
   ``~/.openhands/users/<sub>/provider_tokens.json`` with the canonical
   GitLab payload shape — ``{token, refresh_token, user_id, username,
   host, linked_at}``. The ``user_id`` inside the payload is the
   *GitLab* numeric id (stringified) — distinct from the local
   ``user_id`` (the JWT ``sub``) that names the path. README §A.3
   pins this dual-meaning naming as deliberate (it matches upstream
   ``Secrets.gitlab.user_id``).
4. Redirects (302) the browser back to the saved ``oh://auth/linked``
   redirect URL with ``?provider=gitlab&link=ok&username=<u>`` —
   the Flutter ``flutter_web_auth_2`` client parses this and surfaces
   ``LinkResult.ok(username)`` (T-GL-F3).

The state cookie is the SOLE authority for the local ``user_id`` that
names the file path (PRD §2.3 isolation invariant + §2.4 part 2). The
``?state=`` query value is compared byte-for-byte against the cookie
value as a defence-in-depth check (PRD §2.4 part 4) — never used as the
user-id authority. The user-id-binding semantics live in T-GL-S17;
here we cover only the happy-path success contract.

Test plumbing mirrors ``test_link_start_redirects_to_gitlab.py``:

* Mount the router on a bare ``FastAPI`` app with the JWT-decoding fake
  ``get_user_auth`` dependency stub. The callback itself does NOT call
  ``get_user_auth`` (auth comes from the state cookie), but the module
  import binds the symbol at load time so we keep the patch for parity.
* Use ``temp_openhands_home`` so ``Path.home()`` resolves to a tmp dir
  with pre-seeded ``~/.openhands/users/github:111/`` (USER_ID_A) and
  ``~/.openhands/users/github:222/`` (USER_ID_B). The fixture also sets
  ``OPENHANDS_JWT_SECRET`` — the state-cookie HMAC secret.
* Use ``gitlab_oauth_env`` to populate the four ``GITLAB_OAUTH_*`` env
  vars so ``cfg.is_configured()`` is True (else 503 short-circuits the
  whole flow per PRD §1.5).
* Monkeypatch ``gitlab_oauth._http_client`` to return an
  ``httpx.AsyncClient`` bound to ``mock_gitlab_http.transport`` — the
  canned ``/oauth/token`` + ``/api/v4/user`` responses from conftest.
* Mint the state cookie via the production ``state_cookie.mint`` so the
  cookie value verifies under the same secret the callback uses (i.e.
  the test mirrors the real link/start → link/callback round-trip,
  minus the actual gitlab.com redirect in between).

Negative paths (state mismatch, expired state, user-id binding,
token-exchange failure, /user failure, network timeout, unconfigured
503) live in T-GL-S17 / T-GL-S18 / T-GL-S21 — out of scope for this
module which keeps the happy-path contract focused.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Optional
from urllib.parse import parse_qs, quote, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import gitlab_oauth  # noqa: E402
from openhands.server.auth.state_cookie import mint as mint_state  # noqa: E402


#: Canonical user id matching ``temp_openhands_home`` (the conftest
#: fixture pre-seeds ``~/.openhands/users/github:111/`` for this id).
#: Redeclared locally because ``tests/gitlab_oauth/`` is not a package
#: — sibling test modules follow the same redeclare-don't-import
#: convention (see ``test_link_start_redirects_to_gitlab.py``).
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: The default flow redirect URL — what the Flutter client passes via
#: ``?redirect=oh://auth/linked`` on ``link/start`` and what we expect
#: the callback to redirect back to with the ``link=ok`` query suffix.
#: Pinned as a constant so a refactor that splits the success path into
#: a different default surfaces here as a clear test failure rather
#: than as a silent UX change.
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: GitLab fixture payload values — sourced from conftest's
#: ``DEFAULT_TOKEN_RESPONSE`` / ``DEFAULT_USERINFO_RESPONSE`` so the
#: test asserts the exact wire values without recomputing them.
EXPECTED_ACCESS_TOKEN = 'glab-access-token-fixture'
EXPECTED_REFRESH_TOKEN = 'glab-refresh-token-fixture'
EXPECTED_GITLAB_USER_ID = '9001'  # stringified — README §A.3
EXPECTED_GITLAB_USERNAME = 'octocat-gl'
EXPECTED_HOST = 'gitlab.com'

#: Dummy authorization code echoed by GitLab. The callback doesn't
#: interpret it locally — it's posted as-is to ``/oauth/token``. The
#: value here is opaque; using a fixed string lets us assert that the
#: token-exchange request body contained exactly this value.
AUTH_CODE = 'gitlab-authcode-fixture-123'


# ─── Fakes / helpers (mirrors test_link_start_redirects_to_gitlab.py) ────


class _FakeUserAuth:
    """Minimal ``UserAuth`` stub — the callback never invokes this.

    Present only so the module-level ``get_user_auth`` symbol resolves
    if some future regression accidentally adds a Depends() to the
    callback route. The state cookie remains the sole authority for
    user_id resolution on the callback path (PRD §2.4 part 2).
    """

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


async def _never_called_get_user_auth(request):  # noqa: ANN001 - upstream shape
    """``get_user_auth`` stub that would 401 — the callback must not call it.

    The callback authenticates via the signed state cookie, not via
    ``Authorization`` headers. If this stub ever fires during a test
    (the route accidentally re-introduced a JWT dependency), the test
    will fail with a 401 redirect, surfacing the regression loudly.
    """
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router and wire in the mocked HTTP client.

    Two monkeypatches:

    * ``gitlab_oauth.get_user_auth`` → no-op (callback must never call
      it; surfaces a regression as a 401 redirect if it does).
    * ``gitlab_oauth._http_client`` → factory returning a fresh
      ``httpx.AsyncClient`` bound to the mock transport per call. The
      router uses ``async with _http_client() as client:`` blocks, so
      a single shared client would be closed after the first
      ``__aexit__``.
    """
    monkeypatch.setattr(gitlab_oauth, 'get_user_auth', _never_called_get_user_auth)
    monkeypatch.setattr(
        gitlab_oauth, '_http_client', lambda: mock_http.client()
    )
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    return TestClient(app)


def _do_callback(
    client: TestClient,
    *,
    code: str,
    state: str,
    cookies: dict[str, str],
):
    """Issue ``GET /auth/gitlab/link/callback`` with cookies + query.

    Cookies are set on the ``client`` instance (not passed per-request)
    because Starlette deprecates the per-request ``cookies=`` kwarg and
    each test already creates a fresh ``TestClient`` so there's no
    cross-test contamination to worry about.
    """
    # Clear any prior cookies on the client (defence-in-depth — every
    # test gets a fresh client so this should be a no-op, but it makes
    # the per-test isolation invariant explicit).
    client.cookies.clear()
    for name, value in cookies.items():
        client.cookies.set(name, value)
    return client.get(
        '/auth/gitlab/link/callback',
        params={'code': code, 'state': state},
        follow_redirects=False,
    )


def _make_cookies(state_value: str, redirect_url: str) -> dict[str, str]:
    """Build the cookie dict ``link/start`` would have set in production.

    The redirect cookie value is URL-encoded with ``quote(safe='')`` —
    matching the exact encoding ``link_start`` uses (see
    ``gitlab_oauth.link_start``), so the callback's ``unquote()`` round-
    trips back to the raw ``oh://...`` URL.
    """
    return {
        gitlab_oauth.STATE_COOKIE_NAME: state_value,
        gitlab_oauth.REDIRECT_COOKIE_NAME: quote(redirect_url, safe=''),
    }


def _provider_tokens_path(home: Path, user_id: str) -> Path:
    """Return the absolute path the store writes to for ``user_id``.

    Mirrors ``provider_token_store._token_path`` but takes ``home``
    explicitly so the test asserts the exact tmp-dir layout the
    ``temp_openhands_home`` fixture set up — catches a regression
    where the store accidentally writes outside ``$HOME`` (e.g. into
    the real ``~/.openhands/``).
    """
    return home / '.openhands' / 'users' / user_id / 'provider_tokens.json'


def _read_provider_tokens(home: Path, user_id: str) -> dict:
    """Decode the on-disk ``provider_tokens.json`` for ``user_id``.

    Reads directly (not via ``provider_token_store.read``) so the
    assertion proves the file on disk has the expected shape — not
    that the store's reader-side code happens to round-trip a wrong
    write. Belt-and-braces against a future refactor that hides a
    bug behind matching encode/decode symmetry.
    """
    path = _provider_tokens_path(home, user_id)
    return json.loads(path.read_text(encoding='utf-8'))


# ─── 1. Response shape (status + Location) ───────────────────────────────


def test_callback_returns_302(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The happy-path callback responds with HTTP 302 (redirect).

    GitLab's OAuth flow expects a browser redirect back to the saved
    Flutter callback URL — any non-302 status (e.g. a 200 JSON body
    we accidentally returned during a refactor) would dead-end the
    ``flutter_web_auth_2`` listener and the user would see a blank
    Chrome tab instead of the success state.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert resp.status_code == 302


def test_callback_location_targets_saved_redirect_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``Location`` scheme+host+path equal the saved redirect URL.

    The redirect cookie carries the original ``redirect=oh://auth/linked``
    value from ``link/start``. The callback MUST honour it verbatim
    (path + scheme + host) — query suffix is allowed because we layer
    ``provider``/``link``/``username`` on top, but a host/scheme drift
    would land the user on the wrong app surface (e.g. the sign-in
    callback instead of the link callback, breaking the controller's
    state machine in T-GL-F4).
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert parsed.scheme == 'oh'
    assert parsed.netloc == 'auth'
    assert parsed.path == '/linked'


def test_callback_location_query_has_provider_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Location query contains ``provider=gitlab``.

    The Flutter controller (T-GL-F4) uses this to discriminate between
    the GitHub sign-in callback (``oh://auth/callback``) and the
    GitLab link callback (``oh://auth/linked``) — even though the
    paths differ, the ``provider`` param is the authoritative tag the
    controller dispatches on.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('provider') == ['gitlab']


def test_callback_location_query_has_link_ok(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Location query contains ``link=ok`` on the happy path.

    PRD §1.2: success → ``?link=ok``; failure → ``?link=failed&reason=<…>``.
    The Flutter ``gitlab_link_service.dart`` (T-GL-F3) returns
    ``LinkResult.ok(username)`` when ``link == 'ok'`` and
    ``LinkResult.failed(reason)`` otherwise. A swap (``link=success``
    or no ``link`` param) would land every successful link in the
    failed-reason branch.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('link') == ['ok']


def test_callback_location_query_has_gitlab_username(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Location query carries the GitLab ``username`` from the /user response.

    The Flutter UI surfaces this in the linked-providers row (T-GL-F5)
    immediately on link completion, before the controller calls
    ``refresh()`` to read the canonical value from the server. A drift
    between the value redirected here and the value persisted to
    ``provider_tokens.json`` would produce a one-paint UI flicker
    where the wrong username appears briefly — annoying, surfaces here.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('username') == [EXPECTED_GITLAB_USERNAME]


def test_callback_location_full_template_matches(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Full ``Location`` matches the documented template.

    PRD §1.2 documents the exact wire shape:
    ``oh://auth/linked?provider=gitlab&link=ok&username=<u>``.
    The granular assertions above each check one piece; this one
    pins the whole template so an inadvertent reordering, an extra
    leaked param (e.g. ``state=`` echoed back into the redirect), or
    a missing one fails loudly here. Uses set comparison on the
    full querystring's parsed dict so attribute order doesn't matter
    — Flutter's URI parser doesn't care about order, and asserting
    on order would create churn for an unrelated reason.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL
    qs = parse_qs(parsed.query)
    assert qs == {
        'provider': ['gitlab'],
        'link': ['ok'],
        'username': [EXPECTED_GITLAB_USERNAME],
    }


# ─── 2. On-disk persistence — provider_tokens.json shape ─────────────────


def test_callback_creates_provider_tokens_file_for_user_a(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The callback writes ``provider_tokens.json`` for the cookie's user_id.

    Pre-condition: the conftest fixture pre-seeds the directory but NOT
    the file. After the callback, the file must exist at the canonical
    path. Asserting on file existence (not just contents) catches a
    regression where the callback succeeds at the HTTP layer but
    silently fails to persist — the user sees a green checkmark but
    their next conversation can't authenticate to GitLab.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_callback_does_not_touch_other_users_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A callback bound to user A does NOT write user B's file.

    Per-user isolation (AGENTS.md rule 3 + PRD §2.3 + §2.4 part 2):
    the state cookie is signed for ``USER_ID_A``; ``USER_ID_B``'s
    file must remain absent. The full isolation contract (cross-user
    state replay, state forgery) is exercised in T-GL-S20; this test
    pins the local "happy-path only writes one file" invariant so a
    bug that wrote to BOTH user dirs would surface here even before
    the dedicated isolation suite runs.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_B).exists()


def test_callback_persists_gitlab_key_under_root_object(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``provider_tokens.json`` root has a ``gitlab`` key (the PRD shape).

    The wire format (README §A.3, PRD §2.3) is a flat dict keyed by
    provider name. The upstream ``GitLabService`` reads
    ``provider_tokens[ProviderType.GITLAB]`` — a wrapping key
    (``{"providers": {"gitlab": ...}}``) or a list root would silently
    break the integration. T-GL-S12 covers the upstream-read contract;
    here we pin the write-side shape.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    document = _read_provider_tokens(temp_openhands_home, USER_ID_A)
    assert isinstance(document, dict)
    assert 'gitlab' in document


def test_callback_persists_full_payload_keyset(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab`` entry has exactly the six PRD-mandated keys.

    T-GL-S16 mandates the EXACT key set
    ``{token, refresh_token, user_id, username, host, linked_at}``.
    Using set equality (not subset) so:

    * A missing key (e.g. forgot to persist ``linked_at``) fails here
      rather than at the Flutter side's first parse attempt.
    * An EXTRA key (e.g. accidentally persisting ``access_token`` AND
      ``token``, or leaking the raw ``client_secret`` into the file)
      ALSO fails here. The latter is a security regression — the
      Pydantic upstream model would silently drop unknown keys but
      the file on disk would contain the secret, exposing it to a
      Read on the volume.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert set(gl.keys()) == {
        'token',
        'refresh_token',
        'user_id',
        'username',
        'host',
        'linked_at',
    }


def test_callback_persists_token_field_equals_access_token(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.token`` is the ``access_token`` from the token-exchange body.

    The upstream ``GitLabService`` reads this field as the bearer
    token for every subsequent ``/api/v4/*`` request. A misplaced
    field (e.g. accidentally storing the ``refresh_token`` here)
    would silently break every git-repo listing the agent attempts.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert gl['token'] == EXPECTED_ACCESS_TOKEN


def test_callback_persists_refresh_token_field(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.refresh_token`` is the ``refresh_token`` from the body.

    README §B.4 documents the refresh dance as deferred (v1 users
    re-link every 2 hours) — but the field MUST still be persisted so
    a future iteration can wire up the refresh-on-401 path without a
    schema migration. Dropping the field today would force a future
    iteration to re-do the link flow for every user just to populate it.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert gl['refresh_token'] == EXPECTED_REFRESH_TOKEN


def test_callback_persists_user_id_as_stringified_gitlab_numeric(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.user_id`` is the GitLab numeric id, stringified.

    GitLab's ``/api/v4/user`` returns ``id`` as a JSON number; upstream
    ``Secrets`` stores it as a string (matches the GitHub side's
    string-formatted user_id). PRD §2.3 / README §A.3 documents this
    deliberate stringification — a regression that wrote
    ``{user_id: 9001}`` (int) would deserialize fine in Python but
    fail Pydantic validation in upstream's ``Secrets`` model.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert gl['user_id'] == EXPECTED_GITLAB_USER_ID
    assert isinstance(gl['user_id'], str)


def test_callback_persists_username_from_userinfo_response(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.username`` is the ``username`` from the /user response.

    Used by the linked-providers GET (T-GL-S7) to render the row label
    in the Flutter UI (T-GL-F5). Persisting the username separately
    from the user_id means a future username change on the GitLab
    side won't silently update the UI — the user re-links to refresh.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert gl['username'] == EXPECTED_GITLAB_USERNAME


def test_callback_persists_host_derived_from_base_url(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.host`` is ``gitlab.com`` (parsed from ``POCKETHANDS_GITLAB_BASE_URL``).

    Hostname-only (no scheme, no path) — matches the GitHub side's
    ``host: github.com`` shape. Upstream's ``GitLabService`` uses this
    to build the ``base_url`` for HTTPS git operations; a misparse
    (e.g. ``host: 'https://gitlab.com'``) would produce malformed
    ``git clone https://https://gitlab.com/...`` URLs.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    assert gl['host'] == EXPECTED_HOST


def test_callback_persists_linked_at_as_rfc3339_utc(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``gitlab.linked_at`` is RFC-3339 UTC (``YYYY-MM-DDTHH:MM:SSZ``).

    Used by the Flutter UI (T-GL-F5) as the "Linked <relative time>"
    subtitle. The fixed shape lets Dart's ``DateTime.parse`` consume
    it without a custom format string. Asserting parseability rather
    than exact value (the value is wall-clock-dependent) — but pinning
    the trailing ``Z`` so a regression to a tz-offset format like
    ``+00:00`` would fail (Dart parses both but the runbook tells
    operators to grep for ``Z``).
    """
    import datetime as _dt

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    gl = _read_provider_tokens(temp_openhands_home, USER_ID_A)['gitlab']
    linked_at = gl['linked_at']
    assert isinstance(linked_at, str)
    assert linked_at.endswith('Z')
    # strptime raises ValueError on a bad format — test failure surfaces
    # the raw value in the traceback, so operators can debug a drift.
    _dt.datetime.strptime(linked_at, '%Y-%m-%dT%H:%M:%SZ')


def test_callback_does_not_leak_client_secret_into_provider_tokens(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The OAuth client_secret is NEVER written to ``provider_tokens.json``.

    Defence-in-depth: ``client_secret`` belongs in env / memory only.
    A regression that accidentally serialised it onto disk would
    survive even after the user unlinks (file persistence is global
    across the user's GitLab key only — unlink deletes the gitlab key
    but a misplaced secret could land under another key). Sweeping the
    raw file text catches a serialisation under any nesting depth.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    path = _provider_tokens_path(temp_openhands_home, USER_ID_A)
    raw = path.read_text(encoding='utf-8')
    assert gitlab_oauth_env['GITLAB_OAUTH_CLIENT_SECRET'] not in raw


# ─── 3. Outbound HTTP requests — exact wire calls to GitLab ──────────────


def test_callback_token_exchange_hits_oauth_token_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A POST is sent to ``<base>/oauth/token`` on the happy path.

    The mock records every request; we assert the path. A regression
    that swapped POST for GET or aimed at ``/api/v4/oauth/token``
    (a real GitLab mis-doc trap) would land in the mock's 404 branch
    and the test would fail.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    token_requests = [
        r
        for r in mock_gitlab_http.requests
        if r.url.path.endswith('/oauth/token')
    ]
    assert len(token_requests) == 1
    assert token_requests[0].method == 'POST'


def test_callback_token_exchange_body_uses_authorization_code_grant(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token-exchange body carries the five RFC 6749 §4.1.3 form fields.

    The POST body is form-urlencoded with ``client_id``,
    ``client_secret``, ``code``, ``grant_type=authorization_code``, and
    ``redirect_uri``. The ``code`` value MUST equal the one from the
    inbound query (the GitLab-issued one) — a regression that posted
    the state cookie or another field by mistake would 400 from
    gitlab.com in production but go undetected here without an
    explicit body assertion.
    """
    from urllib.parse import parse_qs as _pq

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    token_requests = [
        r
        for r in mock_gitlab_http.requests
        if r.url.path.endswith('/oauth/token')
    ]
    body_raw = token_requests[0].content.decode('utf-8')
    body = {k: v[0] for k, v in _pq(body_raw).items()}
    assert body['client_id'] == gitlab_oauth_env['GITLAB_OAUTH_CLIENT_ID']
    assert body['client_secret'] == gitlab_oauth_env['GITLAB_OAUTH_CLIENT_SECRET']
    assert body['code'] == AUTH_CODE
    assert body['grant_type'] == 'authorization_code'
    assert body['redirect_uri'] == gitlab_oauth_env['GITLAB_OAUTH_REDIRECT_URI']


def test_callback_userinfo_call_hits_api_v4_user_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A GET is sent to ``<base>/api/v4/user`` after token exchange.

    Pinned independently of the token-exchange assertion above so a
    regression that EITHER skipped the userinfo call (e.g. derived
    ``username`` from the token response) OR called a different path
    (``/api/v4/users/me`` is a common typo — that's the users-list
    endpoint, not the self endpoint) surfaces here.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_requests = [
        r
        for r in mock_gitlab_http.requests
        if r.url.path.endswith('/api/v4/user')
    ]
    assert len(user_requests) == 1
    assert user_requests[0].method == 'GET'


def test_callback_userinfo_call_carries_bearer_access_token(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``/api/v4/user`` request has ``Authorization: Bearer <access_token>``.

    The access token comes from the prior ``/oauth/token`` response.
    A regression that forwarded the user's JWT (the one used at
    link/start) here instead would 401 at gitlab.com — and worse, it
    would leak the JWT to GitLab's logs. Asserting the exact header
    value catches both cases (wrong token) and the "no Authorization
    header at all" case.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_requests = [
        r
        for r in mock_gitlab_http.requests
        if r.url.path.endswith('/api/v4/user')
    ]
    assert (
        user_requests[0].headers.get('authorization')
        == f'Bearer {EXPECTED_ACCESS_TOKEN}'
    )


def test_callback_outbound_calls_in_order_token_then_userinfo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Token exchange precedes the userinfo call.

    Calling them in the other order (or in parallel) would mean the
    userinfo call lacks the access token. The recorded request order
    on the mock is authoritative — pinning it surfaces a refactor
    that incidentally reorders the two calls.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    paths = [r.url.path for r in mock_gitlab_http.requests]
    # filter to the two endpoints we mock — guards against any future
    # additional outbound call (the mock 404s those, the test still
    # surfaces the ordering)
    relevant = [
        p for p in paths if p.endswith('/oauth/token') or p.endswith('/api/v4/user')
    ]
    assert relevant == [
        f'/oauth/token',
        f'/api/v4/user',
    ]


# ─── 4. State cookies are cleared on success ─────────────────────────────


def test_callback_clears_state_cookie_on_success(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The success 302 emits a ``Set-Cookie`` deleting the state cookie.

    Starlette's ``response.delete_cookie`` emits a ``Set-Cookie`` with
    ``Max-Age=0`` and an expired ``Expires`` attribute. Leaving the
    state cookie alive after a successful link would be a replay
    surface — a stolen browser could re-POST the callback with the
    same state value and re-link, overwriting the gitlab key under a
    refreshed ``linked_at`` timestamp.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    set_cookies = resp.headers.get_list('set-cookie')
    state_deletions = [
        h
        for h in set_cookies
        if h.startswith(f'{gitlab_oauth.STATE_COOKIE_NAME}=')
        and ('max-age=0' in h.lower() or 'expires=' in h.lower())
    ]
    assert state_deletions, (
        'expected a Set-Cookie clearing the state cookie on the success '
        f'redirect; got: {set_cookies!r}'
    )


def test_callback_clears_redirect_cookie_on_success(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The success 302 emits a ``Set-Cookie`` deleting the redirect cookie.

    Sibling to the state-cookie clear above. Leaving the redirect
    cookie alive doesn't carry the same replay risk (no signed
    material in it) but does leak the Flutter callback URL to any
    future ``/auth/gitlab/*`` request, which is unnecessary state to
    persist past the dance.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    set_cookies = resp.headers.get_list('set-cookie')
    redirect_deletions = [
        h
        for h in set_cookies
        if h.startswith(f'{gitlab_oauth.REDIRECT_COOKIE_NAME}=')
        and ('max-age=0' in h.lower() or 'expires=' in h.lower())
    ]
    assert redirect_deletions, (
        'expected a Set-Cookie clearing the redirect cookie on the '
        f'success redirect; got: {set_cookies!r}'
    )


# ─── 5. Default redirect when no redirect cookie was set ─────────────────


def test_callback_falls_back_to_default_redirect_when_cookie_absent(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Missing redirect cookie → fall back to ``oh://auth/linked``.

    Defence-in-depth: a degraded session where the redirect cookie
    expired / was stripped by an intermediary should STILL complete
    the link rather than dropping the user on an error page. The
    PRD default lands them on the canonical Flutter linked-providers
    surface, where the controller refresh will reflect the new link
    even without parsing the redirect query.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    # Only the state cookie — no redirect cookie this time.
    cookies = {gitlab_oauth.STATE_COOKIE_NAME: state}

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert resp.status_code == 302
    parsed = urlparse(resp.headers['location'])
    assert f'{parsed.scheme}://{parsed.netloc}{parsed.path}' == EXPECTED_REDIRECT_URL
