"""Fix B — friendly OAuth retry surface (T-OH-S5).

PRD POCKETHANDS_OAUTH_HARDENING §1.2 + §3 T-OH-S5. Ten tests covering the
branded HTML error page that replaces the raw ``{"detail":"Expired state"}``
JSON dead-end traced in PRD §0.1:

 1. ``test_callback_with_expired_state_renders_html``        — expired state.
 2. ``test_callback_with_missing_state_renders_html``        — no state param.
 3. ``test_callback_with_invalid_state_renders_html``        — unknown state.
 4. ``test_callback_with_github_token_exchange_failure_renders_html``
 5. ``test_callback_with_user_not_allowlisted_renders_html`` — allow-list deny.
 6. ``test_restart_validates_redirect``       — bad scheme → page, no retry.
 7. ``test_restart_good_redirect_302s_to_login`` — valid → 302 into /login.
 8. ``test_no_javascript_in_template``         — zero ``<script>`` tags.
 9. ``test_no_external_requests_in_template``  — no http(s) URLs in the page.
10. ``test_template_passes_csp_no_inline_handlers`` — no ``on*=`` handlers.

Routing-level tests mount ``github_oauth_user_auth.auth_router`` into a bare
``FastAPI`` app and drive it with ``TestClient`` (the GitLab-suite idiom). The
GitHub module reads ``CLIENT_ID`` / ``JWT_SECRET`` / ``ALLOWED_LOGINS`` into
module constants AT IMPORT, so :func:`_client` stamps the env via
``monkeypatch_env`` and ``importlib.reload``\\s the module BEFORE mounting the
router. The state-store dir is redirected to a tmp dir by the
``state_store_dir`` fixture; states are seeded directly through
``oauth_state_store.put`` so each error path is reached deterministically
without a live GitHub round-trip.

Requires ``fastapi`` / ``jwt`` / ``httpx`` (always present in the container);
skipped cleanly on a bare box via ``importorskip``.
"""
from __future__ import annotations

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

#: A deep-link redirect in the ``oh`` scheme — deliberately NOT http(s) so the
#: rendered page (which echoes it into the hidden retry field) stays free of
#: http(s) URLs for ``test_no_external_requests_in_template``.
REDIRECT = 'oh://auth/callback'


def _client(monkeypatch, monkeypatch_env, **env_overrides):
    """Reload the GitHub module with stamped env and mount its router.

    Returns ``(gh_module, TestClient)``. Env overrides (e.g. an allow-list)
    are applied BEFORE the reload so the module's import-time constants pick
    them up.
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


# ─── 1-5: every callback error path renders the branded HTML page ─────────


def test_callback_with_expired_state_renders_html(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """Expired state → 200 text/html with a retry button and the redirect.

    This is the exact failure from PRD §0.1 (2FA latency outran the TTL):
    instead of raw JSON the user now gets a calm page they can recover from
    in one click. The original ``redirect`` is preserved so the retry form
    can bounce them back into login.
    """
    _, client = _client(monkeypatch, monkeypatch_env)
    _seed_state('expiredstate', ttl=-10.0)  # already past expiry.

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'expiredstate'},
        follow_redirects=False,
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']
    assert 'Try again' in resp.text
    assert REDIRECT in resp.text


def test_callback_with_missing_state_renders_html(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """No ``state`` query param → HTML page (not a 422 validation error)."""
    _, client = _client(monkeypatch, monkeypatch_env)

    resp = client.get(
        '/auth/github/callback', params={'code': 'x'}, follow_redirects=False
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']


def test_callback_with_invalid_state_renders_html(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """Unknown / already-consumed state → HTML page (pop returns None).

    No redirect is recoverable here (the redirect lives WITH the state we
    never had), so the page asks the app to restart sign-in rather than
    offering a retry button.
    """
    _, client = _client(monkeypatch, monkeypatch_env)

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'never-issued'},
        follow_redirects=False,
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']
    assert 'Try again' not in resp.text


def test_callback_with_github_token_exchange_failure_renders_html(
    monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
) -> None:
    """GitHub returns no ``access_token`` → HTML page with retry.

    A valid, unexpired state gets past state verification; the mocked
    token-exchange then returns an OAuth error body, exercising the
    ``HTTPException(400, "OAuth failed: ...")``-equivalent path which Fix B
    now renders as HTML instead of raising.
    """
    _, client = _client(monkeypatch, monkeypatch_env)
    _seed_state('goodstate')
    mock_github_token_endpoint.token_response_body = {
        'error': 'bad_verification_code'
    }
    mock_github_token_endpoint.install_into_httpx(monkeypatch)

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'goodstate'},
        follow_redirects=False,
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']
    assert 'Try again' in resp.text


def test_callback_with_user_not_allowlisted_renders_html(
    monkeypatch, monkeypatch_env, state_store_dir, mock_github_token_endpoint
) -> None:
    """An allow-list rejection is preserved, but in the HTML wrapper.

    With a non-empty ``OPENHANDS_ALLOWED_GITHUB_LOGINS`` that excludes the
    mocked user (``octocat``), the callback used to 302 with
    ``?error=not_allowed``; Fix B renders the friendly page instead so the
    in-app browser tab shows a human explanation (PRD §1.2 / T-OH-S5 #5).
    """
    _, client = _client(
        monkeypatch,
        monkeypatch_env,
        OPENHANDS_ALLOWED_GITHUB_LOGINS='someone-else',
    )
    _seed_state('allowstate')
    # Default mock responses: token exchange succeeds, /user → login=octocat.
    mock_github_token_endpoint.install_into_httpx(monkeypatch)

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'allowstate'},
        follow_redirects=False,
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']
    # The page is HTML, not a redirect carrying ?error=not_allowed.
    assert 'location' not in resp.headers


# ─── 6-7: the POST /auth/github/restart endpoint ──────────────────────────


def test_restart_validates_redirect(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """A redirect with a disallowed scheme → friendly page WITHOUT retry.

    ``ftp://`` is not in the allow-list (``oh,https``), so ``_validate_redirect``
    rejects it and ``/auth/github/restart`` re-renders the page with no retry
    button and a "restart from the app" message. ``Cache-Control: no-store``
    must still be present.
    """
    _, client = _client(monkeypatch, monkeypatch_env)

    resp = client.post(
        '/auth/github/restart',
        data={'redirect': 'ftp://evil.example'},
        follow_redirects=False,
    )

    assert resp.status_code == 200
    assert 'text/html' in resp.headers['content-type']
    assert 'Try again' not in resp.text
    assert resp.headers.get('cache-control') == 'no-store'


def test_restart_good_redirect_302s_to_login(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """A valid redirect → 302 to ``/auth/github/login`` with it round-tripped.

    The restart re-enters the login flow carrying the (url-encoded) original
    redirect, giving single-click recovery. ``Cache-Control: no-store`` keeps
    the redirect out of caches.
    """
    _, client = _client(monkeypatch, monkeypatch_env)

    resp = client.post(
        '/auth/github/restart',
        data={'redirect': REDIRECT},
        follow_redirects=False,
    )

    assert resp.status_code == 302
    assert resp.headers.get('cache-control') == 'no-store'
    location = resp.headers['location']
    parsed = urlparse(location)
    assert parsed.path == '/auth/github/login'
    assert parse_qs(parsed.query)['redirect'] == [REDIRECT]


# ─── 8-10: the rendered template's security properties ────────────────────


def _render_error_page(monkeypatch, monkeypatch_env, state_store_dir) -> str:
    """Render the error page (via the expired-state path) and return its body.

    The expired-state path sets ``can_retry=True``, so the rendered page
    includes the retry ``<form>`` — the richest variant — making the
    no-JS / no-external-request / no-inline-handler assertions strongest.
    """
    _, client = _client(monkeypatch, monkeypatch_env)
    _seed_state('tmplstate', ttl=-10.0)
    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'tmplstate'},
        follow_redirects=False,
    )
    return resp.text


def test_no_javascript_in_template(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """The rendered page contains zero ``<script>`` tags (PRD §2 invariant 6)."""
    body = _render_error_page(monkeypatch, monkeypatch_env, state_store_dir)
    assert body.lower().count('<script') == 0


def test_no_external_requests_in_template(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """No ``http://`` / ``https://`` URLs — the form action is relative.

    First paint must not block on any external CSS/font/image fetch, so the
    page carries no absolute URLs at all. The retry form posts to the
    relative ``/auth/github/restart`` and the echoed redirect uses the ``oh``
    scheme, keeping the rendered HTML free of http(s).
    """
    body = _render_error_page(monkeypatch, monkeypatch_env, state_store_dir)
    assert 'http://' not in body
    assert 'https://' not in body
    assert 'action="/auth/github/restart"' in body


def test_template_passes_csp_no_inline_handlers(
    monkeypatch, monkeypatch_env, state_store_dir
) -> None:
    """No inline event handlers (``onclick=`` …) so a strict CSP can apply.

    A regex for ``on<word>=`` catches any inline handler attribute. The page
    is a plain HTML form, so none should exist.
    """
    body = _render_error_page(monkeypatch, monkeypatch_env, state_store_dir)
    assert re.search(r'\son[a-z]+\s*=', body, re.IGNORECASE) is None
