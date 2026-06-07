"""Pure (FastAPI-free) GitLab connect logic for Git-Push Auto-Deploy (T-G6).

This is the framework-free core behind the optional "Connect Git for auto-deploy"
GitLab leg (PRD §3.2 GitLab / §4 GitLab connect flow). Where the GitHub leg
(:mod:`openhands.server.routes.github_app_flow`) installs a GitHub *App* that
receives push events at a single App-level webhook, GitLab is **OAuth + per-project
hook**: GoCode already authenticates GitLab users (the existing
:mod:`openhands.server.auth.gitlab_oauth` link flow), so the connect path uses the
user's own GitLab token to **register a project webhook** (``POST
/projects/:id/hooks``) for ``push`` events, with a per-connection ``token`` that
GitLab echoes back in the ``X-Gitlab-Token`` header on every delivery — exactly the
per-connection secret the inbound endpoint (T-G4) already verifies via
:meth:`GitConnectionRegistry.secret_matches`.

This module owns the FastAPI-free pieces:

* **Config** (:class:`GitlabConnectConfig`) — the GitLab REST API base and the
  server's own public origin (the ``X-Gitlab-Token`` webhook URL is built from it,
  reusing the same ``OPENHANDS_PUBLIC_BASE_URL`` the GitLab OAuth login flow already
  reads — no new secret/env, guardrail rule 6). ``can_build_hook_url`` gates the
  connect route to 503 when the origin is unset.
* **The hook-target URL** (:func:`build_hook_url`) — ``<origin>/api/v1/web/git-hook/
  gitlab``, the single inbound endpoint T-G4 mounts.
* **Grantable-project listing** (:func:`list_grantable_projects`) — the projects the
  user may connect, normalized to the ``{repoId, repoFullName, defaultBranch}`` shape
  the app's repo/branch picker consumes (PRD §4), mirroring
  ``github_app_flow.list_grantable_repos``.
* **Hook create / delete** (:func:`create_project_hook` / :func:`delete_project_hook`)
  — register the push webhook on connect (PRD §3.2 GitLab) and tear it down on
  disconnect (PRD §4 "removes the GitLab hook … so no further deploys fire").

The GitLab REST surface is an **injected seam** (:class:`GitlabClient`) so tests mock
the provider API (guardrail rule 7 / PRD §10 "mock provider APIs") and the module
unit-tests on a bare Mac with no network and no FastAPI. The default
(:func:`default_gitlab_client`) hits the real GitLab API over urllib (no extra deps),
exactly like ``github_app_flow._DefaultGithubAppClient``. The user's GitLab access
token is NEVER logged or persisted by this layer — it is passed through per call.
"""
from __future__ import annotations

import json
import logging
import os
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Any, Optional, Protocol

from openhands.server.routes.apk_build_flow import BuildError

logger = logging.getLogger(__name__)

#: GitLab's default REST API base (gitlab.com). Self-managed GitLab installs can
#: override via ``POCKETHANDS_GITLAB_API_BASE`` (read fresh per call so a deploy can
#: re-point without a restart — mirrors ``github_app_flow.github_app_config``).
GITLAB_API_BASE = 'https://gitlab.com/api/v4'

#: The single inbound endpoint T-G4 mounts; the project hook is pointed here.
_GIT_HOOK_PATH = '/api/v1/web/git-hook/gitlab'

#: Minimum project access level (Maintainer = 40) needed to create a project hook.
#: Listing is scoped to projects where the user is at least a Maintainer so the
#: picker never offers a repo the connect call would then 403 on.
_MIN_ACCESS_LEVEL = 40


# --------------------------------------------------------------------------
# Config — the GitLab API base + the server's own public origin
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class GitlabConnectConfig:
    """Runtime config for the GitLab connect path (PRD §3.2 GitLab / §7).

    ``api_base`` is the GitLab REST API root (gitlab.com by default). ``public_base``
    is the server's own public origin (e.g. ``https://oh.jeltechsolutions.com``) —
    the ``X-Gitlab-Token`` webhook URL is built from it. Neither is a secret; the
    per-connection ``X-Gitlab-Token`` (generated server-side) and the user's GitLab
    token are the secrets, and neither lives here.
    """

    api_base: str = GITLAB_API_BASE
    public_base: Optional[str] = None

    @property
    def can_build_hook_url(self) -> bool:
        """True iff the public origin is set (the hook URL needs an absolute base)."""
        return bool(self.public_base)


def gitlab_connect_config() -> GitlabConnectConfig:
    """Read the GitLab connect config from the environment (PRD §3.2 / §7).

    * ``POCKETHANDS_GITLAB_API_BASE`` — GitLab REST API base (defaults to gitlab.com).
    * ``OPENHANDS_PUBLIC_BASE_URL`` — the server's public origin (REUSED from the
      GitLab OAuth login flow, ``gitlab_oauth.ENV_PUBLIC_BASE_URL`` — no new env).

    Read on every call so the origin/base can rotate without a process restart
    (mirrors ``github_app_flow.github_app_config``). A trailing slash on the origin
    is trimmed so :func:`build_hook_url` never doubles it.
    """
    api_base = (os.getenv('POCKETHANDS_GITLAB_API_BASE') or GITLAB_API_BASE).rstrip('/')
    public_base = (os.getenv('OPENHANDS_PUBLIC_BASE_URL') or '').rstrip('/') or None
    return GitlabConnectConfig(api_base=api_base, public_base=public_base)


def build_hook_url(public_base: str) -> str:
    """The absolute inbound webhook URL a GitLab project hook posts to (PRD §3.3).

    ``<public_base>/api/v1/web/git-hook/gitlab`` — the single endpoint T-G4 mounts.
    The caller must pass a non-empty origin (gated by
    :attr:`GitlabConnectConfig.can_build_hook_url`); a trailing slash is trimmed.
    """
    return f"{public_base.rstrip('/')}{_GIT_HOOK_PATH}"


# --------------------------------------------------------------------------
# Injected seam: the GitLab REST client (mocked in tests)
# --------------------------------------------------------------------------


class GitlabClient(Protocol):
    """The slice of the GitLab REST API the connect path drives (mocked in tests).

    Every call is authenticated by the *user's own* OAuth access token (passed as
    ``access_token``) — the least-privilege credential GoCode already holds for the
    user (PRD §3.2 GitLab / §5.4). Implementations must NOT log or persist that token
    nor the per-connection hook ``token``.
    """

    def list_projects(self, access_token: str) -> list[dict[str, Any]]:
        """``GET /projects?membership=true&min_access_level=40`` → project objects."""
        ...

    def create_project_hook(
        self,
        project_id: str,
        *,
        url: str,
        token: str,
        push_events: bool,
        access_token: str,
    ) -> dict[str, Any]:
        """``POST /projects/{id}/hooks`` → the created hook object (incl. ``id``)."""
        ...

    def delete_project_hook(
        self, project_id: str, hook_id: str, *, access_token: str
    ) -> None:
        """``DELETE /projects/{id}/hooks/{hook_id}`` — tear the hook down (PRD §4)."""
        ...


@dataclass(frozen=True)
class ProjectRef:
    """A grantable GitLab project, normalized for the app's repo/branch picker (§4).

    Mirrors ``github_app_flow.RepoRef`` so the app consumes one shape regardless of
    provider. ``repo_id`` is GitLab's stable numeric project id (survives renames —
    PRD §3.1); ``repo_full_name`` is the ``namespace/path`` (GitLab's
    ``path_with_namespace``).
    """

    repo_id: str
    repo_full_name: str
    default_branch: Optional[str] = None

    def to_public(self) -> dict[str, Any]:
        return {
            'repoId': self.repo_id,
            'repoFullName': self.repo_full_name,
            'defaultBranch': self.default_branch,
        }


def list_grantable_projects(
    *, client: GitlabClient, access_token: str
) -> list[ProjectRef]:
    """List the projects the user may connect, normalized for the app (PRD §4).

    Lists the user's Maintainer+ projects via the injected ``client`` (authenticated
    by the user's own token) and normalizes each to a :class:`ProjectRef`. Projects
    missing an id/path are skipped (defensive against a partial provider payload —
    mirrors ``list_grantable_repos``).
    """
    raw_projects = client.list_projects(access_token)
    out: list[ProjectRef] = []
    for proj in raw_projects or []:
        if not isinstance(proj, dict):
            continue
        proj_id = proj.get('id')
        full_name = proj.get('path_with_namespace')
        if proj_id is None or not full_name:
            continue
        out.append(
            ProjectRef(
                repo_id=str(proj_id),
                repo_full_name=str(full_name),
                default_branch=(proj.get('default_branch') or None),
            )
        )
    return out


def create_project_hook(
    project_id: str,
    *,
    hook_url: str,
    token: str,
    client: GitlabClient,
    access_token: str,
    push_events: bool = True,
) -> str:
    """Register a push project hook and return its GitLab numeric id (PRD §3.2).

    Creates the webhook via the injected ``client`` (authenticated by the user's
    token), pointed at ``hook_url`` with the per-connection ``token`` GitLab will
    echo in ``X-Gitlab-Token`` on every delivery (verified inbound by T-G4). Raises
    :class:`BuildError` 422 on an empty project id, or 502 if GitLab returns no hook
    id (so the connect route never stores a connection without a live hook).
    """
    if not str(project_id or '').strip():
        raise BuildError(
            'invalid_request', 'empty project id', status=422, stage='request',
        )
    raw = client.create_project_hook(
        str(project_id),
        url=hook_url,
        token=token,
        push_events=push_events,
        access_token=access_token,
    )
    hook_id = raw.get('id') if isinstance(raw, dict) else None
    if hook_id is None:
        raise BuildError(
            'gitlab_hook_failed',
            'GitLab did not return a project hook id',
            status=502,
            stage='request',
        )
    return str(hook_id)


def delete_project_hook(
    project_id: str,
    hook_id: str,
    *,
    client: GitlabClient,
    access_token: str,
) -> bool:
    """Best-effort teardown of a project hook on disconnect (PRD §4).

    Deletes the hook via the injected ``client``. Returns ``True`` on success and
    ``False`` if GitLab rejects/can't be reached — the caller still drops the local
    connection record either way (removing the row is what actually stops further
    deploys; the GitLab-side delete is cleanup). Never raises.
    """
    pid = str(project_id or '').strip()
    hid = str(hook_id or '').strip()
    if not pid or not hid:
        return False
    try:
        client.delete_project_hook(pid, hid, access_token=access_token)
        return True
    except Exception as exc:  # noqa: BLE001 - teardown is best-effort
        logger.warning(
            'gitlab disconnect: hook teardown failed for project=%s hook=%s (%s)',
            pid, hid, type(exc).__name__,
        )
        return False


# --------------------------------------------------------------------------
# Default GitLab REST client (production) — urllib, no extra deps
# --------------------------------------------------------------------------


class _DefaultGitlabClient:
    """Real GitLab REST client (user OAuth token). urllib-only.

    Used in production; tests inject a fake (PRD §10 / guardrail rule 7). Kept off
    the import-critical path (instantiated only by the route's default factory) and
    never logs the token.
    """

    def __init__(self, api_base: str = GITLAB_API_BASE) -> None:
        self._api_base = api_base.rstrip('/')

    def _request(
        self,
        method: str,
        url: str,
        *,
        access_token: str,
        data: Optional[bytes] = None,
    ) -> Any:
        req = urllib.request.Request(url, method=method, data=data)  # noqa: S310
        req.add_header('Authorization', f'Bearer {access_token}')
        req.add_header('Accept', 'application/json')
        if data is not None:
            req.add_header('Content-Type', 'application/json')
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:  # noqa: S310
                body = resp.read().decode('utf-8')
        except urllib.error.HTTPError as exc:  # pragma: no cover - network path
            detail = exc.read().decode('utf-8', 'replace')[:200]
            raise BuildError(
                'gitlab_api_error',
                f'GitLab API {method} failed: {exc.code} {detail}',
                status=502,
                stage='request',
            ) from exc
        except urllib.error.URLError as exc:  # pragma: no cover - network path
            raise BuildError(
                'gitlab_api_error',
                f'GitLab API {method} unreachable: {exc.reason}',
                status=502,
                stage='request',
            ) from exc
        return json.loads(body) if body else {}

    def list_projects(
        self, access_token: str
    ) -> list[dict[str, Any]]:  # pragma: no cover - network path (mocked in tests)
        url = (
            f'{self._api_base}/projects?membership=true'
            f'&min_access_level={_MIN_ACCESS_LEVEL}&per_page=100&simple=false'
        )
        data = self._request('GET', url, access_token=access_token)
        return data if isinstance(data, list) else []

    def create_project_hook(
        self,
        project_id: str,
        *,
        url: str,
        token: str,
        push_events: bool,
        access_token: str,
    ) -> dict[str, Any]:  # pragma: no cover - network path (mocked in tests)
        body = json.dumps(
            {
                'url': url,
                'token': token,
                'push_events': push_events,
                'enable_ssl_verification': True,
            }
        ).encode('utf-8')
        hooks_url = f'{self._api_base}/projects/{project_id}/hooks'
        data = self._request('POST', hooks_url, access_token=access_token, data=body)
        return data if isinstance(data, dict) else {}

    def delete_project_hook(
        self, project_id: str, hook_id: str, *, access_token: str
    ) -> None:  # pragma: no cover - network path (mocked in tests)
        url = f'{self._api_base}/projects/{project_id}/hooks/{hook_id}'
        self._request('DELETE', url, access_token=access_token)


def default_gitlab_client() -> GitlabClient:
    """The production GitLab REST client (urllib). Tests inject a mock instead."""
    return _DefaultGitlabClient(gitlab_connect_config().api_base)


__all__ = [
    'GITLAB_API_BASE',
    'GitlabClient',
    'GitlabConnectConfig',
    'ProjectRef',
    'build_hook_url',
    'create_project_hook',
    'default_gitlab_client',
    'delete_project_hook',
    'gitlab_connect_config',
    'list_grantable_projects',
]
