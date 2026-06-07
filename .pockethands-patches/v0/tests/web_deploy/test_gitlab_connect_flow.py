"""T-G6 unit tests for the FastAPI-free GitLab connect logic
(`gitlab_connect_flow.py`).

These run on a bare Mac (no FastAPI, no network): the GitLab REST API is a mock
(guardrail rule 7 / PRD §10) authenticated by a fake user token. Covers:

  * config reads (api base override + public origin) and the can_build_hook_url gate;
  * the inbound hook-URL shape (built from the public origin);
  * list_grantable_projects normalizes projects and skips partial entries, passing
    the user token through;
  * create_project_hook returns the GitLab hook id, forwards url/token/push_events +
    the user token, 422s on an empty project id, and 502s when GitLab returns no id;
  * delete_project_hook is best-effort (True on success, False on a raising client,
    False on empty ids) and never raises.
"""
from __future__ import annotations

from urllib.parse import urlparse

import pytest

from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes.gitlab_connect_flow import (
    GITLAB_API_BASE,
    GitlabConnectConfig,
    build_hook_url,
    create_project_hook,
    delete_project_hook,
    gitlab_connect_config,
    list_grantable_projects,
)


# --------------------------------------------------------------------------
# A mock GitLab REST client (records calls; returns canned payloads)
# --------------------------------------------------------------------------


class _FakeGitlabClient:
    def __init__(self, *, projects=None, hook_payload=None, raise_on_delete=False):
        self._projects = projects if projects is not None else []
        self._hook_payload = hook_payload if hook_payload is not None else {'id': 77}
        self._raise_on_delete = raise_on_delete
        self.list_calls: list[str] = []
        self.create_calls: list[dict] = []
        self.delete_calls: list[tuple[str, str, str]] = []

    def list_projects(self, access_token):
        self.list_calls.append(access_token)
        return self._projects

    def create_project_hook(self, project_id, *, url, token, push_events, access_token):
        self.create_calls.append(
            {
                'project_id': project_id,
                'url': url,
                'token': token,
                'push_events': push_events,
                'access_token': access_token,
            }
        )
        return self._hook_payload

    def delete_project_hook(self, project_id, hook_id, *, access_token):
        if self._raise_on_delete:
            raise RuntimeError('boom')
        self.delete_calls.append((project_id, hook_id, access_token))


# --------------------------------------------------------------------------
# Config
# --------------------------------------------------------------------------


def test_config_reads_env(monkeypatch):
    monkeypatch.setenv('OPENHANDS_PUBLIC_BASE_URL', 'https://oh.example.com/')
    monkeypatch.setenv('POCKETHANDS_GITLAB_API_BASE', 'https://gl.example.com/api/v4/')
    cfg = gitlab_connect_config()
    # Trailing slashes trimmed so build_hook_url never doubles the separator.
    assert cfg.public_base == 'https://oh.example.com'
    assert cfg.api_base == 'https://gl.example.com/api/v4'
    assert cfg.can_build_hook_url is True


def test_config_defaults_and_gate(monkeypatch):
    monkeypatch.delenv('OPENHANDS_PUBLIC_BASE_URL', raising=False)
    monkeypatch.delenv('POCKETHANDS_GITLAB_API_BASE', raising=False)
    cfg = gitlab_connect_config()
    assert cfg.api_base == GITLAB_API_BASE
    assert cfg.public_base is None
    assert cfg.can_build_hook_url is False


# --------------------------------------------------------------------------
# Hook URL
# --------------------------------------------------------------------------


def test_build_hook_url_points_at_inbound_endpoint():
    url = build_hook_url('https://oh.example.com')
    parsed = urlparse(url)
    assert parsed.scheme == 'https'
    assert parsed.netloc == 'oh.example.com'
    assert parsed.path == '/api/v1/web/git-hook/gitlab'


def test_build_hook_url_trims_trailing_slash():
    assert build_hook_url('https://oh.example.com/') == (
        'https://oh.example.com/api/v1/web/git-hook/gitlab'
    )


# --------------------------------------------------------------------------
# Grantable project listing
# --------------------------------------------------------------------------


def test_list_grantable_projects_normalizes_and_skips_partial():
    client = _FakeGitlabClient(
        projects=[
            {'id': 11, 'path_with_namespace': 'me/site', 'default_branch': 'main'},
            {'id': 12, 'path_with_namespace': 'me/blog'},  # no default_branch
            {'path_with_namespace': 'me/no-id'},           # missing id -> skipped
            {'id': 13},                                     # missing path -> skipped
            'not-a-dict',                                   # skipped
        ]
    )
    projects = list_grantable_projects(client=client, access_token='glpat-xyz')
    assert [p.to_public() for p in projects] == [
        {'repoId': '11', 'repoFullName': 'me/site', 'defaultBranch': 'main'},
        {'repoId': '12', 'repoFullName': 'me/blog', 'defaultBranch': None},
    ]
    # The listing was authenticated by the user's own token.
    assert client.list_calls == ['glpat-xyz']


# --------------------------------------------------------------------------
# Hook create
# --------------------------------------------------------------------------


def test_create_project_hook_forwards_fields_and_returns_id():
    client = _FakeGitlabClient(hook_payload={'id': 4242, 'url': 'x'})
    hook_id = create_project_hook(
        '11',
        hook_url='https://oh.example.com/api/v1/web/git-hook/gitlab',
        token='per-conn-secret',
        client=client,
        access_token='glpat-xyz',
    )
    assert hook_id == '4242'
    assert client.create_calls == [
        {
            'project_id': '11',
            'url': 'https://oh.example.com/api/v1/web/git-hook/gitlab',
            'token': 'per-conn-secret',
            'push_events': True,
            'access_token': 'glpat-xyz',
        }
    ]


def test_create_project_hook_rejects_empty_id():
    client = _FakeGitlabClient()
    with pytest.raises(BuildError) as ei:
        create_project_hook(
            '  ', hook_url='u', token='t', client=client, access_token='a'
        )
    assert ei.value.status == 422
    assert not client.create_calls


def test_create_project_hook_502_when_no_id():
    client = _FakeGitlabClient(hook_payload={'url': 'x'})  # no 'id'
    with pytest.raises(BuildError) as ei:
        create_project_hook(
            '11', hook_url='u', token='t', client=client, access_token='a'
        )
    assert ei.value.status == 502


# --------------------------------------------------------------------------
# Hook delete (best-effort)
# --------------------------------------------------------------------------


def test_delete_project_hook_returns_true_on_success():
    client = _FakeGitlabClient()
    assert delete_project_hook(
        '11', '77', client=client, access_token='glpat-xyz'
    ) is True
    assert client.delete_calls == [('11', '77', 'glpat-xyz')]


def test_delete_project_hook_swallows_errors():
    client = _FakeGitlabClient(raise_on_delete=True)
    # A raising client must NOT bubble up — disconnect still drops the local record.
    assert delete_project_hook(
        '11', '77', client=client, access_token='glpat-xyz'
    ) is False


def test_delete_project_hook_false_on_empty_ids():
    client = _FakeGitlabClient()
    assert delete_project_hook('', '77', client=client, access_token='a') is False
    assert delete_project_hook('11', '', client=client, access_token='a') is False
    assert not client.delete_calls
