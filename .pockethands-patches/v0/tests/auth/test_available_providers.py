"""Tests for the ``available_providers`` config augmentation (T-AVP-S1).

Re-opened 2026-05-30: a fresh-install test showed only the GitHub sign-in
button. Root cause — the upstream ``GET /api/v1/web-client/config`` does
NOT emit the ``available_providers`` array the Flutter onboarding screen
(``WebClientConfig.fromJson``) reads, so the app always fell back to
GitHub-only even though GitLab OAuth is configured server-side
(``/auth/gitlab/login`` 302s, not 503).

These tests pin:
  * ``compute_available_providers`` truth table (gitlab present iff its
    three env vars are set; github always advertised as the baseline).
  * ``augment_config_body`` adds the key, is idempotent, and never
    clobbers an upstream-supplied value.
  * The HTTP middleware injects the field into the config endpoint's JSON,
    passes every OTHER path through untouched, and never raises on a
    non-JSON / malformed body.
"""
from __future__ import annotations

import os
import sys

import pytest
from fastapi import FastAPI
from fastapi.responses import JSONResponse, PlainTextResponse
from fastapi.testclient import TestClient

from openhands.server.auth import available_providers as avp
from openhands.server.auth import gitlab_oauth_config


# ── env helpers ──────────────────────────────────────────────────────────

_GL_VARS = (
    gitlab_oauth_config.ENV_CLIENT_ID,
    gitlab_oauth_config.ENV_CLIENT_SECRET,
    gitlab_oauth_config.ENV_REDIRECT_URI,
)


def _set_gitlab(monkeypatch, configured: bool) -> None:
    if configured:
        monkeypatch.setenv(gitlab_oauth_config.ENV_CLIENT_ID, 'gl-client-id')
        monkeypatch.setenv(gitlab_oauth_config.ENV_CLIENT_SECRET, 'gl-secret')
        monkeypatch.setenv(
            gitlab_oauth_config.ENV_REDIRECT_URI,
            'https://oh.example.com/auth/gitlab/link/callback',
        )
    else:
        for v in _GL_VARS:
            monkeypatch.delenv(v, raising=False)


# ── compute_available_providers ─────────────────────────────────────────

def test_both_configured_lists_github_then_gitlab(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    assert avp.compute_available_providers() == ['github', 'gitlab']


def test_gitlab_unset_drops_gitlab(monkeypatch):
    _set_gitlab(monkeypatch, configured=False)
    providers = avp.compute_available_providers()
    assert 'gitlab' not in providers
    assert providers == ['github']


def test_partial_gitlab_env_is_not_configured(monkeypatch):
    # Only client id present → is_configured() is False → no gitlab.
    _set_gitlab(monkeypatch, configured=False)
    monkeypatch.setenv(gitlab_oauth_config.ENV_CLIENT_ID, 'only-id')
    assert avp.compute_available_providers() == ['github']


def test_never_empty(monkeypatch):
    # Even with gitlab unset the list is never empty (github baseline).
    _set_gitlab(monkeypatch, configured=False)
    assert avp.compute_available_providers() == ['github']


# ── augment_config_body ──────────────────────────────────────────────────

def test_augment_adds_key(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    body = {'gitlab_enabled': False, 'providers_configured': []}
    out = avp.augment_config_body(body)
    assert out['available_providers'] == ['github', 'gitlab']
    # Untouched sibling keys survive.
    assert out['gitlab_enabled'] is False
    assert out['providers_configured'] == []


def test_augment_is_idempotent_and_never_clobbers(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    body = {'available_providers': ['github']}  # pretend upstream supplied it
    out = avp.augment_config_body(body)
    # Existing value preserved, not overwritten with the computed set.
    assert out['available_providers'] == ['github']


# ── middleware ───────────────────────────────────────────────────────────

def _app_with_config_body(body):
    app = FastAPI()

    @app.get(avp.CONFIG_PATH)
    async def _config():  # noqa: ANN202
        return JSONResponse(body)

    @app.get('/api/v1/other')
    async def _other():  # noqa: ANN202
        return JSONResponse({'untouched': True})

    @app.get('/plain')
    async def _plain():  # noqa: ANN202
        return PlainTextResponse('hello')

    app.middleware('http')(avp.available_providers_middleware)
    return app


def test_middleware_injects_into_config(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    client = TestClient(
        _app_with_config_body({'gitlab_enabled': False, 'providers_configured': []})
    )
    resp = client.get(avp.CONFIG_PATH)
    assert resp.status_code == 200
    data = resp.json()
    assert data['available_providers'] == ['github', 'gitlab']
    assert data['gitlab_enabled'] is False  # sibling preserved


def test_middleware_gitlab_unset(monkeypatch):
    _set_gitlab(monkeypatch, configured=False)
    client = TestClient(_app_with_config_body({'gitlab_enabled': False}))
    data = client.get(avp.CONFIG_PATH).json()
    assert data['available_providers'] == ['github']


def test_middleware_passes_other_paths_through(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    client = TestClient(_app_with_config_body({'x': 1}))
    resp = client.get('/api/v1/other')
    assert resp.json() == {'untouched': True}
    assert 'available_providers' not in resp.json()


def test_middleware_ignores_non_json(monkeypatch):
    _set_gitlab(monkeypatch, configured=True)
    client = TestClient(_app_with_config_body({'x': 1}))
    resp = client.get('/plain')
    assert resp.status_code == 200
    assert resp.text == 'hello'
