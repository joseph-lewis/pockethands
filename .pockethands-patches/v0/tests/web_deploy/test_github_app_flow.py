"""T-G5 unit tests for the FastAPI-free GitHub App connect logic
(`github_app_flow.py`).

These run on a bare Mac (no FastAPI, no network): the GitHub REST API is a mock
(guardrail rule 7 / PRD §10) and the App-JWT signer is exercised both with a real
generated keypair and with deterministic fakes. Covers:

  * config reads + the can_build_install_url / can_mint_tokens gates;
  * the install URL shape (slug + url-encoded state);
  * default_app_jwt signs a real RS256 token (decodable with the public key) and
    refuses when the App id/key are missing (503);
  * mint_installation_token returns the provider token + passes the App JWT through,
    and 502s when GitHub returns no token;
  * list_grantable_repos normalizes repos and skips partial entries;
  * the per-user installation store: CRUD, owner-scoping (cross-user invisible),
    owner_of global resolve, and migration-safe load.
"""
from __future__ import annotations

import time
from urllib.parse import parse_qs, urlparse

import pytest

from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes.github_app_flow import (
    GithubAppConfig,
    GithubInstallation,
    GithubInstallationRegistry,
    build_install_url,
    default_app_jwt,
    github_app_config,
    list_grantable_repos,
    mint_installation_token,
)


# --------------------------------------------------------------------------
# A mock GitHub REST client (records calls; returns canned payloads)
# --------------------------------------------------------------------------


class _FakeGithubClient:
    def __init__(self, *, token_payload=None, repos=None, token_calls=None):
        self._token_payload = token_payload or {
            'token': 'ghs_installtok', 'expires_at': '2026-06-07T23:00:00Z'
        }
        self._repos = repos if repos is not None else []
        self.token_calls: list[tuple[str, str]] = []
        self.repo_calls: list[tuple[str, str]] = []

    def create_installation_access_token(self, installation_id, app_jwt):
        self.token_calls.append((installation_id, app_jwt))
        return self._token_payload

    def list_installation_repos(self, installation_id, installation_token):
        self.repo_calls.append((installation_id, installation_token))
        return self._repos


def _fake_signer(_config, *, now=None):
    return 'fake.app.jwt'


# --------------------------------------------------------------------------
# Config
# --------------------------------------------------------------------------


def test_config_reads_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_SLUG', 'gocode-deploy')
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_ID', '424242')
    monkeypatch.setenv('POCKETHANDS_GITHUB_APP_PRIVATE_KEY', '-----PEM-----')
    cfg = github_app_config()
    assert cfg.app_slug == 'gocode-deploy'
    assert cfg.app_id == '424242'
    assert cfg.can_build_install_url is True
    assert cfg.can_mint_tokens is True


def test_config_gates_when_unset(monkeypatch):
    for var in (
        'POCKETHANDS_GITHUB_APP_SLUG',
        'POCKETHANDS_GITHUB_APP_ID',
        'POCKETHANDS_GITHUB_APP_PRIVATE_KEY',
    ):
        monkeypatch.delenv(var, raising=False)
    cfg = github_app_config()
    assert cfg.can_build_install_url is False
    assert cfg.can_mint_tokens is False


# --------------------------------------------------------------------------
# Install URL
# --------------------------------------------------------------------------


def test_build_install_url_carries_encoded_state():
    url = build_install_url('gocode-deploy', 'state.v1.abc.def')
    parsed = urlparse(url)
    assert parsed.scheme == 'https'
    assert parsed.netloc == 'github.com'
    assert parsed.path == '/apps/gocode-deploy/installations/new'
    assert parse_qs(parsed.query)['state'] == ['state.v1.abc.def']


def test_build_install_url_url_encodes_slug_and_state():
    url = build_install_url('weird slug', 'a b/c')
    # No raw space survives into the URL.
    assert ' ' not in url
    parsed = urlparse(url)
    assert parse_qs(parsed.query)['state'] == ['a b/c']


# --------------------------------------------------------------------------
# App JWT signer
# --------------------------------------------------------------------------


def test_default_app_jwt_signs_decodable_rs256():
    jwt = pytest.importorskip('jwt')
    crypto = pytest.importorskip('cryptography')
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode()
    pub_pem = key.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode()
    del crypto  # only needed for the importorskip gate

    cfg = GithubAppConfig(app_slug='s', app_id='99', private_key=pem)
    now = time.time()
    token = default_app_jwt(cfg, now=now)
    decoded = jwt.decode(token, pub_pem, algorithms=['RS256'])
    assert decoded['iss'] == '99'
    # iat backdated for clock skew; exp under GitHub's 10-min cap.
    assert decoded['iat'] <= int(now)
    assert 0 < decoded['exp'] - int(now) <= 600


def test_default_app_jwt_refuses_without_key():
    cfg = GithubAppConfig(app_slug='s', app_id=None, private_key=None)
    with pytest.raises(BuildError) as ei:
        default_app_jwt(cfg)
    assert ei.value.status == 503


# --------------------------------------------------------------------------
# Installation-token mint
# --------------------------------------------------------------------------


def test_mint_installation_token_uses_app_jwt_and_returns_token():
    client = _FakeGithubClient(
        token_payload={'token': 'ghs_abc', 'expires_at': '2026-06-07T23:59:00Z'}
    )
    cfg = GithubAppConfig(app_slug='s', app_id='1', private_key='pem')
    minted = mint_installation_token(
        '5577', client=client, config=cfg, signer=_fake_signer
    )
    assert minted.token == 'ghs_abc'
    assert minted.expires_at == '2026-06-07T23:59:00Z'
    # The App JWT (not a stored token) authenticated the mint call.
    assert client.token_calls == [('5577', 'fake.app.jwt')]


def test_mint_installation_token_502_when_no_token():
    client = _FakeGithubClient(token_payload={'expires_at': 'x'})  # no 'token'
    cfg = GithubAppConfig(app_slug='s', app_id='1', private_key='pem')
    with pytest.raises(BuildError) as ei:
        mint_installation_token('1', client=client, config=cfg, signer=_fake_signer)
    assert ei.value.status == 502


def test_mint_installation_token_rejects_empty_id():
    client = _FakeGithubClient()
    cfg = GithubAppConfig(app_slug='s', app_id='1', private_key='pem')
    with pytest.raises(BuildError) as ei:
        mint_installation_token('  ', client=client, config=cfg, signer=_fake_signer)
    assert ei.value.status == 422


# --------------------------------------------------------------------------
# Grantable repo listing
# --------------------------------------------------------------------------


def test_list_grantable_repos_normalizes_and_skips_partial():
    client = _FakeGithubClient(
        repos=[
            {'id': 101, 'full_name': 'me/site', 'default_branch': 'main',
             'private': True},
            {'id': 102, 'full_name': 'me/blog'},  # no default_branch/private
            {'full_name': 'me/no-id'},            # missing id -> skipped
            {'id': 103},                          # missing full_name -> skipped
            'not-a-dict',                         # skipped
        ]
    )
    cfg = GithubAppConfig(app_slug='s', app_id='1', private_key='pem')
    repos = list_grantable_repos(
        '5577', client=client, config=cfg, signer=_fake_signer
    )
    assert [r.to_public() for r in repos] == [
        {'repoId': '101', 'repoFullName': 'me/site', 'defaultBranch': 'main',
         'private': True},
        {'repoId': '102', 'repoFullName': 'me/blog', 'defaultBranch': None,
         'private': False},
    ]
    # The listing was authenticated by the minted installation token, not the JWT.
    assert client.repo_calls == [('5577', 'ghs_installtok')]


# --------------------------------------------------------------------------
# installation->user store (mirror git_connection isolation tests)
# --------------------------------------------------------------------------


def _reg(tmp_path):
    return GithubInstallationRegistry(root=tmp_path / 'inst')


def test_store_put_get_roundtrip(tmp_path):
    reg = _reg(tmp_path)
    reg.put(GithubInstallation(
        installation_id='900', user_id='github:1', account_login='me',
        created_at=10.0,
    ))
    got = reg.get('github:1', '900')
    assert got is not None
    assert got.account_login == 'me'
    assert got.to_public() == {
        'installationId': '900', 'accountLogin': 'me', 'createdAt': 10.0,
    }


def test_store_is_owner_scoped(tmp_path):
    reg = _reg(tmp_path)
    reg.put(GithubInstallation(installation_id='900', user_id='github:A'))
    # User B cannot see / delete A's installation.
    assert reg.get('github:B', '900') is None
    assert reg.delete('github:B', '900') is False
    # A still owns it.
    assert reg.get('github:A', '900') is not None
    assert reg.delete('github:A', '900') is True
    assert reg.get('github:A', '900') is None


def test_store_list_for_user(tmp_path):
    reg = _reg(tmp_path)
    reg.put(GithubInstallation(installation_id='1', user_id='u'))
    reg.put(GithubInstallation(installation_id='2', user_id='u'))
    reg.put(GithubInstallation(installation_id='3', user_id='other'))
    ids = sorted(r.installation_id for r in reg.list_for_user('u'))
    assert ids == ['1', '2']


def test_owner_of_global_resolve(tmp_path):
    reg = _reg(tmp_path)
    reg.put(GithubInstallation(installation_id='42', user_id='github:owner'))
    owner = reg.owner_of('42')
    assert owner is not None and owner.user_id == 'github:owner'
    assert reg.owner_of('nope') is None
    assert reg.owner_of('') is None


def test_store_migration_safe_extra_keys(tmp_path):
    reg = _reg(tmp_path)
    path = reg.record_path('u', '7')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        '{"installation_id": "7", "user_id": "u", "account_login": "x",'
        ' "created_at": 1.0, "future_field": "ignored"}',
        encoding='utf-8',
    )
    got = reg.get('u', '7')
    assert got is not None and got.installation_id == '7'


def test_store_rejects_empty_identity(tmp_path):
    reg = _reg(tmp_path)
    with pytest.raises(BuildError):
        reg.put(GithubInstallation(installation_id='1', user_id='   '))
