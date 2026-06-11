"""Pure (FastAPI-free) GitHub App connect logic for Git-Push Auto-Deploy (T-G5).

This is the framework-free core behind the optional "Connect Git for auto-deploy"
GitHub leg (PRD §3.2 GitHub / §4 GitHub connect flow / §7 operator setup). It owns:

* **The install-URL flow** (:func:`build_install_url`) — the URL the app opens so a
  user installs the ONE GoCode GitHub App on the repos they choose
  (``https://github.com/apps/<slug>/installations/new``), carrying an HMAC-signed
  ``state`` (minted by :mod:`openhands.server.auth.state_cookie`, reusing the
  existing ``OPENHANDS_JWT_SECRET`` — no new secret) so the install→setup redirect
  can be bound back to the calling user with no client-trusted identity.
* **The installation→user store** (:class:`GithubInstallationRegistry`) — a per-user
  FS-JSON registry that is a deliberate mirror of
  :mod:`openhands.server.routes.git_connection` /
  :mod:`openhands.server.routes.web_registry`: owner-scoped ``get``/``delete``/
  ``list_for_user`` (a foreign/unknown installation reads as ``None``/``False`` →
  router 404, never a leak) plus an admin-scoped ``owner_of`` global resolver. The
  on-disk ``user_id`` is authoritative, never the directory name.
* **Installation-token minting** (:func:`mint_installation_token`) — the
  short-lived, least-privilege clone credential (PRD §3.2 / §5.4): an App JWT
  (signed with the App private key — a host secret read at runtime, never
  committed, PRD §7 / guardrail rule 6) is exchanged for a per-installation access
  token via ``POST /app/installations/{id}/access_tokens``. Long-lived repo tokens
  are NEVER stored.
* **Grantable-repo listing** (:func:`list_grantable_repos`) — the repos an
  installation may deploy, normalized to the ``{repoId, repoFullName,
  defaultBranch, private}`` shape the app's branch/repo picker consumes (PRD §4).

The GitHub REST surface and the JWT signer are **injected seams**
(:class:`GithubAppClient` / :data:`AppJwtSigner`) so tests mock the provider API
(guardrail rule 7 / PRD §10 "mock provider APIs") and the module unit-tests on a
bare Mac with no network and no FastAPI. The defaults (:func:`default_app_jwt`,
:func:`default_github_app_client`) hit the real GitHub API and sign with PyJWT —
both lazily imported so import-at-boot stays dependency-light.
"""
from __future__ import annotations

import json
import logging
import os
import re
import time
import urllib.error
import urllib.request
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Callable, Optional, Protocol

from openhands.server.routes.apk_build_flow import BuildError

logger = logging.getLogger(__name__)

_USER_SEG_RE = re.compile(r'[^A-Za-z0-9._-]')

#: GitHub's public host for the App install page (PRD §3.2 / §4 GitHub connect).
GITHUB_BASE_URL = 'https://github.com'
#: GitHub's REST API host (token mint + installation repo listing).
GITHUB_API_URL = 'https://api.github.com'

#: App JWT lifetime. GitHub caps App JWTs at 10 minutes; mint a conservative 9 so
#: a slightly-skewed clock can never present an already-expired assertion.
_APP_JWT_TTL_SECONDS = 540
#: Clock-skew backdate on ``iat`` (GitHub rejects a future-dated ``iat``).
_APP_JWT_BACKDATE_SECONDS = 60


# --------------------------------------------------------------------------
# Config — the GoCode GitHub App's identity + private key (host secrets, §7)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class GithubAppConfig:
    """The registered GoCode GitHub App's runtime identity (PRD §7).

    ``app_slug`` is the public install-URL slug (NOT secret — recorded in
    OPERATOR_SETUP.md, T-G10). ``app_id`` is the numeric App id used as the JWT
    ``iss``. ``private_key`` is the App's PEM private key — a **host secret read at
    runtime** (``POCKETHANDS_GITHUB_APP_PRIVATE_KEY``), NEVER committed (guardrail
    rule 6). All three must be present to mint installation tokens; only
    ``app_slug`` is needed to build the install URL.
    """

    app_slug: Optional[str] = None
    app_id: Optional[str] = None
    private_key: Optional[str] = None

    @property
    def can_build_install_url(self) -> bool:
        """True iff the public App slug is configured (install URL only needs it)."""
        return bool(self.app_slug)

    @property
    def can_mint_tokens(self) -> bool:
        """True iff app id + private key are present (required to sign the App JWT)."""
        return bool(self.app_id and self.private_key)


def github_app_config() -> GithubAppConfig:
    """Read the GitHub App config from the environment (host secrets, PRD §7).

    * ``POCKETHANDS_GITHUB_APP_SLUG`` — public App slug for the install URL.
    * ``POCKETHANDS_GITHUB_APP_ID`` — numeric App id (JWT ``iss``).
    * ``POCKETHANDS_GITHUB_APP_PRIVATE_KEY`` — PEM private key (host secret).

    Read on every call so a deploy can rotate the key without a process restart
    (mirrors ``state_cookie._secret`` / ``_github_app_webhook_secret``). Unset →
    ``None`` fields; the routes degrade to 503, never trust unsigned input.
    """
    return GithubAppConfig(
        app_slug=os.getenv('POCKETHANDS_GITHUB_APP_SLUG') or None,
        app_id=os.getenv('POCKETHANDS_GITHUB_APP_ID') or None,
        private_key=os.getenv('POCKETHANDS_GITHUB_APP_PRIVATE_KEY') or None,
    )


# --------------------------------------------------------------------------
# Install URL (PRD §4 — opens the App's install page carrying signed state)
# --------------------------------------------------------------------------


def build_install_url(app_slug: str, state: str) -> str:
    """The GitHub App install URL the app opens (PRD §3.2 / §4 GitHub connect).

    ``https://github.com/apps/<slug>/installations/new?state=<state>``. GitHub
    echoes ``state`` back to the App's setup/callback URL after the user picks
    repos, so the (HMAC-signed) state is how the JWT-less setup callback rebinds
    the installation to the calling user (PRD §5.2 — identity never client-trusted).
    """
    from urllib.parse import quote, quote_plus

    slug = quote(app_slug, safe='')
    return f'{GITHUB_BASE_URL}/apps/{slug}/installations/new?state={quote_plus(state)}'


# --------------------------------------------------------------------------
# Injected seams: the App-JWT signer + the GitHub REST client (mocked in tests)
# --------------------------------------------------------------------------

#: A signer that turns the App config into a short-lived RS256 App JWT.
AppJwtSigner = Callable[[GithubAppConfig], str]


def default_app_jwt(config: GithubAppConfig, *, now: Optional[float] = None) -> str:
    """Sign a short-lived GitHub App JWT (RS256) with the App private key.

    Payload per GitHub's spec: ``iat`` backdated 60s (clock skew), ``exp`` +9min
    (under GitHub's 10-min cap), ``iss`` = the numeric App id. PyJWT is imported
    lazily so a server with no GitHub App configured never pays the import. Raises
    :class:`BuildError` if the App id / key are missing (caller maps to 503).
    """
    if not config.can_mint_tokens:
        raise BuildError(
            'github_app_unconfigured',
            'GitHub App id/private key not configured',
            status=503,
            stage='request',
        )
    try:
        import jwt  # PyJWT — lazy import (heavy crypto dep)
    except ImportError as exc:  # pragma: no cover - PyJWT ships in the server image
        raise BuildError(
            'github_app_unconfigured',
            'PyJWT is not available to sign the GitHub App JWT',
            status=503,
            stage='request',
        ) from exc
    issued = int(now if now is not None else time.time())
    payload = {
        'iat': issued - _APP_JWT_BACKDATE_SECONDS,
        'exp': issued + _APP_JWT_TTL_SECONDS,
        'iss': str(config.app_id),
    }
    token = jwt.encode(payload, config.private_key, algorithm='RS256')
    # PyJWT < 2 returns bytes; normalize to str for the Authorization header.
    return token.decode('utf-8') if isinstance(token, bytes) else token


class GithubAppClient(Protocol):
    """The slice of the GitHub REST API the connect path drives (mocked in tests).

    Both calls are least-privilege and App-scoped: the access-token mint is
    authenticated by the App JWT; the repo listing by the resulting short-lived
    installation token (PRD §3.2 / §5.4). Implementations must NOT log or persist
    the returned token.
    """

    def create_installation_access_token(
        self, installation_id: str, app_jwt: str
    ) -> dict[str, Any]:
        """``POST /app/installations/{id}/access_tokens`` → ``{token, expires_at}``."""
        ...

    def list_installation_repos(
        self, installation_id: str, installation_token: str
    ) -> list[dict[str, Any]]:
        """``GET /installation/repositories`` → the granted repo objects."""
        ...


@dataclass(frozen=True)
class InstallationToken:
    """A freshly minted, short-lived installation access token (PRD §5.4).

    ``token`` is the clone credential (used ONLY in the clone URL, never logged —
    infra audit §3). ``expires_at`` is GitHub's ISO-8601 expiry. The value is
    minted per deploy and never persisted.
    """

    token: str
    expires_at: Optional[str] = None


@dataclass(frozen=True)
class RepoRef:
    """A grantable repo, normalized for the app's repo/branch picker (PRD §4)."""

    repo_id: str
    repo_full_name: str
    default_branch: Optional[str] = None
    private: bool = False

    def to_public(self) -> dict[str, Any]:
        return {
            'repoId': self.repo_id,
            'repoFullName': self.repo_full_name,
            'defaultBranch': self.default_branch,
            'private': self.private,
        }


def mint_installation_token(
    installation_id: str,
    *,
    client: GithubAppClient,
    config: GithubAppConfig,
    signer: AppJwtSigner = default_app_jwt,
    now: Optional[float] = None,
) -> InstallationToken:
    """Mint a short-lived installation access token for ``installation_id`` (PRD §5.4).

    Signs an App JWT (``signer``) and exchanges it for a per-installation token via
    the injected ``client``. The token is the least-privilege clone credential
    handed to the deploy path per build (T-G7) — long-lived repo tokens are NEVER
    stored. Raises :class:`BuildError` (503) if the App can't sign.
    """
    if not str(installation_id or '').strip():
        raise BuildError(
            'invalid_request', 'empty installation id', status=422, stage='request',
        )
    app_jwt = signer(config) if now is None else signer(config, now=now)  # type: ignore[call-arg]
    raw = client.create_installation_access_token(str(installation_id), app_jwt)
    token = raw.get('token') if isinstance(raw, dict) else None
    if not token:
        raise BuildError(
            'github_app_token_failed',
            'GitHub did not return an installation token',
            status=502,
            stage='request',
        )
    expires_at = raw.get('expires_at') if isinstance(raw, dict) else None
    return InstallationToken(token=str(token), expires_at=expires_at)


def list_grantable_repos(
    installation_id: str,
    *,
    client: GithubAppClient,
    config: GithubAppConfig,
    signer: AppJwtSigner = default_app_jwt,
    now: Optional[float] = None,
) -> list[RepoRef]:
    """List the repos an installation may deploy, normalized for the app (PRD §4).

    Mints a fresh installation token (:func:`mint_installation_token`) and lists
    the granted repos via the injected ``client``, normalizing each to a
    :class:`RepoRef`. Repos missing an id/full-name are skipped (defensive against
    a partial provider payload).
    """
    minted = mint_installation_token(
        installation_id, client=client, config=config, signer=signer, now=now,
    )
    raw_repos = client.list_installation_repos(str(installation_id), minted.token)
    out: list[RepoRef] = []
    for repo in raw_repos or []:
        if not isinstance(repo, dict):
            continue
        repo_id = repo.get('id')
        full_name = repo.get('full_name')
        if repo_id is None or not full_name:
            continue
        out.append(
            RepoRef(
                repo_id=str(repo_id),
                repo_full_name=str(full_name),
                default_branch=(repo.get('default_branch') or None),
                private=bool(repo.get('private', False)),
            )
        )
    return out


# --------------------------------------------------------------------------
# Default GitHub REST client (production) — urllib, no extra deps
# --------------------------------------------------------------------------


class _DefaultGithubAppClient:
    """Real GitHub REST client (App JWT + installation token). urllib-only.

    Used in production; tests inject a fake (PRD §10 / guardrail rule 7). Kept off
    the import-critical path (instantiated only by the route's default factory) and
    never logs the token.
    """

    _ACCEPT = 'application/vnd.github+json'

    def _request(self, method: str, url: str, *, bearer: str) -> Any:
        req = urllib.request.Request(url, method=method)  # noqa: S310 - fixed api host
        req.add_header('Authorization', f'Bearer {bearer}')
        req.add_header('Accept', self._ACCEPT)
        req.add_header('X-GitHub-Api-Version', '2022-11-28')
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:  # noqa: S310
                body = resp.read().decode('utf-8')
        except urllib.error.HTTPError as exc:  # pragma: no cover - network path
            detail = exc.read().decode('utf-8', 'replace')[:200]
            raise BuildError(
                'github_app_api_error',
                f'GitHub API {method} failed: {exc.code} {detail}',
                status=502,
                stage='request',
            ) from exc
        except urllib.error.URLError as exc:  # pragma: no cover - network path
            raise BuildError(
                'github_app_api_error',
                f'GitHub API {method} unreachable: {exc.reason}',
                status=502,
                stage='request',
            ) from exc
        return json.loads(body) if body else {}

    def create_installation_access_token(
        self, installation_id: str, app_jwt: str
    ) -> dict[str, Any]:  # pragma: no cover - network path (mocked in tests)
        url = f'{GITHUB_API_URL}/app/installations/{installation_id}/access_tokens'
        # POST with no body; the App JWT is the credential.
        req = urllib.request.Request(url, method='POST', data=b'')  # noqa: S310
        req.add_header('Authorization', f'Bearer {app_jwt}')
        req.add_header('Accept', self._ACCEPT)
        req.add_header('X-GitHub-Api-Version', '2022-11-28')
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:  # noqa: S310
                return json.loads(resp.read().decode('utf-8'))
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode('utf-8', 'replace')[:200]
            raise BuildError(
                'github_app_token_failed',
                f'installation token mint failed: {exc.code} {detail}',
                status=502,
                stage='request',
            ) from exc
        except urllib.error.URLError as exc:
            raise BuildError(
                'github_app_token_failed',
                f'installation token mint unreachable: {exc.reason}',
                status=502,
                stage='request',
            ) from exc

    def list_installation_repos(
        self, installation_id: str, installation_token: str
    ) -> list[dict[str, Any]]:  # pragma: no cover - network path (mocked in tests)
        # The installation token scopes this to exactly the granted repos.
        data = self._request(
            'GET',
            f'{GITHUB_API_URL}/installation/repositories?per_page=100',
            bearer=installation_token,
        )
        repos = data.get('repositories') if isinstance(data, dict) else None
        return repos if isinstance(repos, list) else []


def default_github_app_client() -> GithubAppClient:
    """The production GitHub REST client (urllib). Tests inject a mock instead."""
    return _DefaultGithubAppClient()


# --------------------------------------------------------------------------
# installation→user store — mirror git_connection / web_registry exactly
# --------------------------------------------------------------------------


def github_installation_root() -> Path:
    """Base dir for per-user installation records.

    Default ``/.openhands/github-installations`` — the same persistent,
    host-bind-mounted state dir family the site/connection registries use, so
    installations survive image redeploys. Tests override via the env / explicit
    ``root``.
    """
    return Path(
        os.getenv(
            'POCKETHANDS_GITHUB_INSTALLATION_ROOT', '/.openhands/github-installations'
        )
    )


def _safe_user_seg(user_id: str) -> str:
    """A filesystem-safe directory name for a user id (mirror git_connection)."""
    seg = _USER_SEG_RE.sub('_', (user_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', 'empty/invalid user identity', status=422,
            stage='request',
        )
    return seg


def _safe_id_seg(installation_id: str) -> str:
    """A filesystem-safe file stem for an installation id (traversal defence)."""
    seg = _USER_SEG_RE.sub('_', (str(installation_id) or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', 'empty/invalid installation id', status=422,
            stage='request',
        )
    return seg


@dataclass
class GithubInstallation:
    """One GitHub App installation, owned by exactly one GoCode user (PRD §3.2).

    Records the installation→user binding stored at setup-callback time so the
    later repo-listing + connection-creation steps can prove the caller owns the
    installation (PRD §5.2/§5.5 — no cross-user leakage). ``account_login`` is the
    GitHub org/user the App was installed on (display only).
    """

    installation_id: str
    user_id: str
    account_login: Optional[str] = None
    created_at: Optional[float] = None

    def to_public(self) -> dict[str, Any]:
        """The JSON the app sees (no ``user_id`` leak — caller knows it's theirs)."""
        return {
            'installationId': self.installation_id,
            'accountLogin': self.account_login,
            'createdAt': self.created_at,
        }


class GithubInstallationRegistry:
    """FS-backed per-user installation store — mirror of `GitConnectionRegistry`.

    Layout ``<root>/<user_id>/<installation_id>.json``. Owner-scoped
    ``get``/``delete``/``list_for_user`` (only the caller's segment); a global,
    identity-free ``owner_of`` resolver for any admin/cross-check path. The stored
    ``user_id`` is authoritative — a moved/tampered file can't reassign ownership.
    """

    def __init__(self, root: Optional[Path] = None) -> None:
        self._root = root if root is not None else github_installation_root()

    def _user_dir(self, user_id: str) -> Path:
        return self._root / _safe_user_seg(user_id)

    def record_path(self, user_id: str, installation_id: str) -> Path:
        return self._user_dir(user_id) / f'{_safe_id_seg(installation_id)}.json'

    def put(self, record: GithubInstallation) -> None:
        """Persist ``record`` atomically (``.tmp`` then ``os.replace``)."""
        path = self.record_path(record.user_id, record.installation_id)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix('.json.tmp')
        tmp.write_text(json.dumps(asdict(record), indent=2), encoding='utf-8')
        os.replace(tmp, path)

    def get(
        self, user_id: str, installation_id: str
    ) -> Optional[GithubInstallation]:
        """The caller's OWN installation, or ``None`` (owner-scoped read).

        A record owned by another user (or absent) reads as ``None`` → router 404.
        Defence-in-depth: never return a record whose stored owner isn't the caller.
        """
        path = self.record_path(user_id, installation_id)
        if not path.is_file():
            return None
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return None
        if str(data.get('user_id')) != str(user_id):
            return None
        return _installation_from_dict(data)

    def list_for_user(self, user_id: str) -> list[GithubInstallation]:
        """Every installation the caller owns (sorted), owner-scoped."""
        user_dir = self._user_dir(user_id)
        if not user_dir.exists():
            return []
        out: list[GithubInstallation] = []
        for rec_file in sorted(user_dir.glob('*.json')):
            try:
                data = json.loads(rec_file.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            if str(data.get('user_id')) != str(user_id):
                continue
            out.append(_installation_from_dict(data))
        return out

    def delete(self, user_id: str, installation_id: str) -> bool:
        """Delete the caller's OWN installation; ``False`` if not theirs/absent."""
        if self.get(user_id, installation_id) is None:
            return False
        path = self.record_path(user_id, installation_id)
        try:
            path.unlink()
            return True
        except OSError:
            return False

    def all_records(self) -> list[GithubInstallation]:
        """Every installation across ALL users (admin-scoped enumeration)."""
        if not self._root.exists():
            return []
        out: list[GithubInstallation] = []
        for user_dir in sorted(self._root.iterdir()):
            if not user_dir.is_dir():
                continue
            for rec_file in sorted(user_dir.glob('*.json')):
                try:
                    data = json.loads(rec_file.read_text(encoding='utf-8'))
                except (OSError, ValueError):
                    continue
                if not data.get('user_id'):
                    continue
                out.append(_installation_from_dict(data))
        return out

    def owner_of(self, installation_id: str) -> Optional[GithubInstallation]:
        """Resolve an installation id to its owning record (admin-scoped global).

        Used where there is no caller JWT (e.g. an App-level ``installation``
        webhook, T-G7) — analogous to ``WebRegistry.slug_owner`` /
        ``GitConnectionRegistry.connection_for_event``. The first record whose id
        matches wins (ids are globally unique).
        """
        if not str(installation_id or '').strip():
            return None
        for rec in self.all_records():
            if str(rec.installation_id) == str(installation_id):
                return rec
        return None


def _installation_from_dict(data: dict[str, Any]) -> GithubInstallation:
    """Build a :class:`GithubInstallation` from stored JSON, ignoring unknown keys.

    Migration-safe (mirror ``git_connection._connection_from_dict``): tolerates
    extra/forward-compat keys and missing optional keys.
    """
    fields = {'installation_id', 'user_id', 'account_login', 'created_at'}
    return GithubInstallation(**{k: v for k, v in data.items() if k in fields})


__all__ = [
    'GITHUB_API_URL',
    'GITHUB_BASE_URL',
    'AppJwtSigner',
    'GithubAppClient',
    'GithubAppConfig',
    'GithubInstallation',
    'GithubInstallationRegistry',
    'InstallationToken',
    'RepoRef',
    'build_install_url',
    'default_app_jwt',
    'default_github_app_client',
    'github_app_config',
    'github_installation_root',
    'list_grantable_repos',
    'mint_installation_token',
    '_installation_from_dict',
]
