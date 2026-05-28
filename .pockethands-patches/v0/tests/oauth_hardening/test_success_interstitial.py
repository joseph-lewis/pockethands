"""Tests for the OAuth success interstitial (2026-05-28 fix).

The pre-fix sign-in path 302'd the user's browser straight to
``oh://auth/callback?token=<jwt>&refresh=<rt>``. On Android Chrome that
sometimes left the browser tab parked on the consumed callback URL after
firing the deeplink. Subsequent back-navigation re-requested the same
``/auth/github/callback?code=…&state=…`` URL whose single-use state had
already been popped from ``oauth_state_store`` — which collapsed into the
``_render_oauth_error(_ERR_INVALID_STATE)`` "Sign-in couldn't complete"
branded page, **even though the user was already signed in inside the
app**. Joseph reported this on 2026-05-28; the user-visible repro lives
in screenshots 1+2 of ``docs/POCKETHANDS_DEPLOY_PLAN_2026-05-28.md``.

The fix replaces the 302 with a 200 OK HTML interstitial that:

  * Carries an immediate ``<meta http-equiv="refresh" content="0;url=…">``
    to the same ``oh://auth/callback?token=…&refresh=…`` deeplink.
  * Fires the deeplink a second time via inline ``<script>``
    ``window.location.replace(…)`` — belt-and-braces redundancy that's
    faster on JS-enabled browsers and uses ``replace`` (NOT ``href=``)
    so the consumed callback URL is not pushed onto the back-stack.
  * Shows a "Signed in — return to PocketHands" success card so users
    whose OS doesn't hand the custom-scheme URI off to the app see a
    clean next step instead of a dead/error tab.

These tests verify the contract that page satisfies — both directly
against the helper and end-to-end through ``/auth/github/callback``.
The GitLab callback's symmetric use of the same helper is exercised
indirectly: this suite covers the GitHub callback (where the original
bug repro'd) plus the helper itself; the GitLab callback's wiring is
exactly two lines and is unit-tested via ``test_helper_is_used_by_gitlab``
which inspects the call site.
"""
from __future__ import annotations

import html
import importlib
import re
import time
from urllib.parse import parse_qs, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import oauth_state_store  # noqa: E402

#: An ``oh://`` deeplink redirect (NOT http(s)) — same convention as
#: ``test_friendly_retry.py``. The interstitial must round-trip this
#: scheme unchanged so the Flutter app's ``flutter_web_auth_2`` handler
#: matches the original ``flutter_web_auth_2.authenticate(..., scheme:
#: 'oh')`` callback registration.
REDIRECT = 'oh://auth/callback'


def _client(monkeypatch, monkeypatch_env, **env_overrides):
    """Reload the GitHub module with stamped env and mount its router.

    Mirrors the helper of the same name in ``test_friendly_retry.py``:
    the module reads ``CLIENT_ID`` / ``JWT_SECRET`` / ``ALLOWED_LOGINS``
    into module-level constants at import, so env overrides must land
    BEFORE the ``importlib.reload``.
    """
    monkeypatch_env(**env_overrides)
    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    app = FastAPI()
    app.include_router(gh.auth_router)
    return gh, TestClient(app)


def _seed_state(state: str, *, redirect: str = REDIRECT, ttl: float = 600.0) -> None:
    """Put a CSRF state into the file-backed store with a future expiry."""
    oauth_state_store.put(state, redirect, time.time() + ttl)


# ─── 1. Helper-level contract (no FastAPI in the picture) ────────────────


def test_render_oauth_success_returns_200_text_html(
    monkeypatch, monkeypatch_env
) -> None:
    """The helper returns 200 OK with ``Content-Type: text/html``.

    A 4xx would make in-app Chrome Custom Tabs paint their own "site
    can't be reached" overlay (PRD §1.2). A 302 (the old behaviour we're
    fixing) is what caused the bug we're testing for, so we explicitly
    pin status_code=200.
    """
    gh, _ = _client(monkeypatch, monkeypatch_env)

    resp = gh._render_oauth_success(f'{REDIRECT}?token=jwt&refresh=rt')

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']


def test_render_oauth_success_sets_cache_control_no_store(
    monkeypatch, monkeypatch_env
) -> None:
    """The interstitial body contains the JWT; it must not be cached.

    The previous 302 had no cache-control either, but the JWT was only
    in the ``Location:`` header — moving it into the HTML body raises
    the bar. ``no-store`` instructs browsers / proxies / CDNs to drop
    the response after rendering. Regression-test that header presence.
    """
    gh, _ = _client(monkeypatch, monkeypatch_env)

    resp = gh._render_oauth_success(f'{REDIRECT}?token=jwt')

    assert resp.headers.get('cache-control') == 'no-store'


def test_render_oauth_success_emits_meta_refresh_with_deeplink(
    monkeypatch, monkeypatch_env
) -> None:
    """The ``<meta http-equiv="refresh">`` is the JS-free deeplink path.

    This is the AUTHORITATIVE redirect mechanism — the inline
    ``<script>`` below it is a faster but optional belt-and-braces. A
    user with JS disabled (or a browser that aborts the JS before it
    runs) must still get redirected to the deeplink within the meta-
    refresh delay (0 seconds). The token+refresh appear in the URL
    here, exactly as in the previous 302 ``Location`` header.
    """
    gh, _ = _client(monkeypatch, monkeypatch_env)
    deeplink = f'{REDIRECT}?token=abc.def.ghi&refresh=rfsh'

    body = gh._render_oauth_success(deeplink).body.decode()

    # ``;`` between delay and url and ``http-equiv="refresh"`` are both
    # mandated by the HTML spec — assert both so a future template tweak
    # can't accidentally drop one. The URL appears HTML-attr-escaped
    # (``&`` → ``&amp;``) inside the ``content="…"`` value because
    # Jinja autoescapes by default; that's the correct + browser-safe
    # form (browsers decode it before navigating). We compare against
    # the escaped form so this test stays stable.
    escaped = deeplink.replace('&', '&amp;')
    assert re.search(
        r'<meta\s+http-equiv="refresh"\s+content="0;url=' + re.escape(escaped) + r'"',
        body,
    ), f'meta-refresh missing or malformed:\n{body[:500]}'


def test_render_oauth_success_emits_window_location_replace(
    monkeypatch, monkeypatch_env
) -> None:
    """JS path uses ``location.replace``, not ``location.href = …``.

    ``replace`` does NOT push the consumed callback URL onto the
    browser's back-stack. If the deeplink hand-off succeeds and the
    user later taps "back" inside Chrome, ``back`` returns them to
    whatever came BEFORE the OAuth dance, not to a stale callback URL
    that would render the misleading error page if revisited. This is
    a core part of WHY the fix works — guard it explicitly.
    """
    gh, _ = _client(monkeypatch, monkeypatch_env)
    deeplink = f'{REDIRECT}?token=jwt-with-/slash'

    body = gh._render_oauth_success(deeplink).body.decode()

    assert 'window.location.replace(' in body
    assert 'window.location.href =' not in body
    assert 'window.location.href=' not in body


def test_render_oauth_success_json_escapes_for_inline_script(
    monkeypatch, monkeypatch_env
) -> None:
    """The JS-string deeplink is JSON-escaped, not raw-interpolated.

    A JWT base64 segment could (in pathological cases) contain ``</``,
    which would break out of the inline ``<script>`` context if pasted
    raw. ``json.dumps`` escapes ``</`` to ``<\\/`` (and quotes the
    string) so the script stays intact. We feed a deeplink containing
    a ``</`` substring and verify it's been escaped, not echoed raw.
    """
    gh, _ = _client(monkeypatch, monkeypatch_env)
    # ``</script>`` deliberately embedded — a hostile redirect would never
    # actually contain this (it's validated against ``oh,https``), but
    # the JSON-escape is our defence in depth.
    deeplink = REDIRECT + '?token=ab</script>cd'

    body = gh._render_oauth_success(deeplink).body.decode()

    # The literal ``</script>`` MUST NOT appear inside a ``<script>``
    # block — that would close the script and the rest would render as
    # HTML. ``json.dumps`` escapes the forward slash as ``\/``.
    script_match = re.search(r'<script>(.+?)</script>', body, re.DOTALL)
    assert script_match, 'inline <script> block missing'
    assert '</script>' not in script_match.group(1), (
        'inline script context broken — deeplink not JSON-escaped'
    )


# ─── 2. End-to-end through /auth/github/callback ─────────────────────────


def _drive_happy_path(
    monkeypatch,
    monkeypatch_env,
    state_store_dir,
    mock_github_token_endpoint,
):
    """Common: stamp env, mock GitHub, seed state, drive the callback.

    Returns ``(gh_module, response)``. The mock fixtures are wired into
    every ``httpx.AsyncClient(...)`` call by
    :meth:`MockGitHubHTTP.install_into_httpx`, which is the
    OAuth-hardening suite's established idiom for mocking the GitHub
    HTTP round-trip.
    """
    gh, client = _client(monkeypatch, monkeypatch_env)
    mock_github_token_endpoint.install_into_httpx(monkeypatch)
    _seed_state('happystate')

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'real-code', 'state': 'happystate'},
        follow_redirects=False,
    )
    return gh, resp


def test_callback_happy_path_returns_200_not_302(
    monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
) -> None:
    """The exact bug-fix invariant: the success path must NOT 302.

    Pre-fix this returned ``302 Location: oh://auth/callback?token=…`` —
    the very thing that confused Android Chrome and caused the
    "Sign-in couldn't complete" symptom. The fix demands a 200 HTML
    interstitial. If anyone reintroduces a 302 here this test fires.
    """
    _, resp = _drive_happy_path(
        monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
    )

    assert resp.status_code == 200, (
        f'expected 200 HTML interstitial, got {resp.status_code} '
        f'(regression — see test docstring)'
    )
    assert 'text/html' in resp.headers['content-type']
    assert resp.headers.get('cache-control') == 'no-store'


def test_callback_happy_path_deeplink_carries_token_and_refresh(
    monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
) -> None:
    """The interstitial's deeplink must carry token + refresh, exactly
    like the old 302 ``Location:`` did. The Flutter app's URL parser
    (``flutter_web_auth_2``) reads ``?token=...&refresh=...`` and any
    drift in this query-string shape silently breaks the BC contract
    documented in PRD §2.5.
    """
    _, resp = _drive_happy_path(
        monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
    )

    # Extract the deeplink from the meta-refresh; it's the source of truth.
    # The attribute is HTML-attr-escaped (so ``&`` becomes ``&amp;``) — that's
    # correct: browsers decode HTML entities before navigating to the URL.
    # We HTML-decode before parsing.
    match = re.search(
        r'<meta\s+http-equiv="refresh"\s+content="0;url=([^"]+)"',
        resp.text,
    )
    assert match, f'meta-refresh missing in response body:\n{resp.text[:500]}'
    deeplink = html.unescape(match.group(1))

    parsed = urlparse(deeplink)
    assert parsed.scheme == 'oh'
    assert parsed.path == '/auth/callback' or parsed.netloc == 'auth'

    params = parse_qs(parsed.query)
    assert 'token' in params and params['token'][0], (
        'token missing from deeplink — Flutter app cannot sign in'
    )
    assert 'refresh' in params and params['refresh'][0], (
        'refresh token missing from deeplink — silent JWT renewal broken'
    )


def test_callback_state_can_only_be_consumed_once(
    monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
) -> None:
    """The interstitial does NOT change state single-use semantics.

    A second request to the same callback URL (the Android-Chrome-back
    scenario that caused the original bug report) must still see the
    state as already-consumed. The DIFFERENCE post-fix is that this
    second request is now MUCH less likely because the success page
    uses ``window.location.replace`` (not ``href=``) so it doesn't
    leave a back-stack entry pointing at the callback URL. But if a
    user does end up re-requesting, they'll see the existing branded
    error page — that behaviour MUST NOT regress.
    """
    gh, first_resp = _drive_happy_path(
        monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
    )
    assert first_resp.status_code == 200  # sanity

    # Same client, second request with the same state token. ``_client``
    # reloads ``gh`` so we reuse ``TestClient`` from the closure above:
    # the state-store dir env var is still pointed at ``state_store_dir``
    # so the popped row is gone.
    app = FastAPI()
    app.include_router(gh.auth_router)
    second_resp = TestClient(app).get(
        '/auth/github/callback',
        params={'code': 'real-code', 'state': 'happystate'},
        follow_redirects=False,
    )

    # Second request: state already popped → branded error page (the
    # existing ``_render_oauth_error(_ERR_INVALID_STATE)`` codepath).
    # 200 HTML body containing "Sign-in couldn" (the headline).
    assert second_resp.status_code == 200
    assert 'text/html' in second_resp.headers['content-type']
    assert 'Sign-in couldn' in second_resp.text, (
        'second request should render the branded "couldn\'t complete" '
        'page (single-use state invariant), got:\n' + second_resp.text[:400]
    )


# ─── 3. Symmetry check: GitLab callback reuses the same helper ───────────


def test_helper_is_used_by_gitlab_callback(
    monkeypatch, monkeypatch_env
) -> None:
    """The GitLab login callback must call the SAME helper.

    Both providers' login success paths share one Jinja-rendered
    interstitial so the user-visible experience is identical regardless
    of which OAuth provider they signed in with (and so future template
    tweaks land everywhere at once). This is enforced by source
    inspection — a refactor that diverges the two callbacks would
    silently break parity.
    """
    monkeypatch_env()
    from openhands.server.auth import github_oauth_user_auth as gh
    from openhands.server.auth import gitlab_oauth as gl

    importlib.reload(gh)
    importlib.reload(gl)

    import inspect

    source = inspect.getsource(gl.gitlab_login_callback)
    assert '_render_oauth_success' in source, (
        'gitlab_login_callback no longer calls _render_oauth_success — '
        'parity with github_callback broken, the user-visible interstitial '
        'will diverge between providers. See 2026-05-28 deploy plan for the '
        'rationale.'
    )
    # And: the helper is the one from github_oauth_user_auth (the only
    # module that owns the shared Jinja2Templates instance).
    assert 'github_oauth_user_auth._render_oauth_success' in source, (
        'gitlab_login_callback must call the helper via '
        'github_oauth_user_auth (lazy import) so both providers render '
        'from the same templates/ dir.'
    )
