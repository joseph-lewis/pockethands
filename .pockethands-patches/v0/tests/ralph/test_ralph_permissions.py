"""Unit tests for `openhands.server.auth.permissions` (T-RP-J10).

Covers PRD §5.3:
- exactly the five `ralph:*` permissions exist;
- every permission gates on the GitHub-OAuth allow-list — an allow-listed
  identity passes, a non-allow-listed one is denied;
- `require_ralph_permission` surfaces a denial as `HTTPException(403)` whose
  detail names the missing permission;
- the allow-list is read from `RALPH_ALLOWED_GITHUB_LOGINS`, falling back to
  `OPENHANDS_ALLOWED_GITHUB_LOGINS`, then to `joseph-lewis` alone;
- widening the env var (adding the brother's handle, PRD T-D2) takes effect
  with no code change;
- the `ralph:stop` own-loop safety valve;
- identity sanitisation edge cases.
"""
from __future__ import annotations

import pytest

pytest.importorskip('fastapi')

from fastapi import HTTPException  # noqa: E402

from openhands.server.auth import permissions as perms  # noqa: E402

_ALL_PERMS = sorted(perms.RALPH_PERMISSIONS)
_NON_STOP_PERMS = sorted(perms.RALPH_PERMISSIONS - {'ralph:stop'})


@pytest.fixture(autouse=True)
def _clean_allowlist_env(monkeypatch):
    """Each test starts from the known default allow-list (`joseph-lewis`)."""
    monkeypatch.delenv(perms.RALPH_ALLOWED_LOGINS_ENV, raising=False)
    monkeypatch.delenv(perms.OPENHANDS_ALLOWED_LOGINS_ENV, raising=False)


# --------------------------------------------------------------------------
# Permission set
# --------------------------------------------------------------------------


def test_exactly_the_five_prd_permissions_exist():
    assert perms.RALPH_PERMISSIONS == frozenset(
        {
            'ralph:start',
            'ralph:read',
            'ralph:stop',
            'ralph:answer',
            'ralph:queue:write',
        }
    )


# --------------------------------------------------------------------------
# Default allow-list — joseph-lewis only (v1)
# --------------------------------------------------------------------------


def test_default_allowlist_is_joseph_lewis_only():
    assert perms.ralph_allowed_logins() == {'joseph-lewis'}


@pytest.mark.parametrize('permission', _ALL_PERMS)
def test_allowlisted_user_holds_every_permission(permission):
    assert perms.has_ralph_permission('joseph-lewis', permission) is True


@pytest.mark.parametrize('permission', _ALL_PERMS)
def test_non_allowlisted_user_is_denied_every_permission(permission):
    assert perms.has_ralph_permission('mallory', permission) is False


# --------------------------------------------------------------------------
# Allow-list sourcing + env precedence
# --------------------------------------------------------------------------


def test_openhands_env_widens_the_allowlist(monkeypatch):
    monkeypatch.setenv(
        perms.OPENHANDS_ALLOWED_LOGINS_ENV, 'joseph-lewis,brother-handle'
    )
    assert perms.ralph_allowed_logins() == {'joseph-lewis', 'brother-handle'}
    for permission in _ALL_PERMS:
        assert perms.has_ralph_permission('brother-handle', permission) is True


def test_ralph_env_overrides_the_openhands_env(monkeypatch):
    monkeypatch.setenv(perms.OPENHANDS_ALLOWED_LOGINS_ENV, 'someone-else')
    monkeypatch.setenv(perms.RALPH_ALLOWED_LOGINS_ENV, 'joseph-lewis')
    assert perms.ralph_allowed_logins() == {'joseph-lewis'}
    assert perms.has_ralph_permission('someone-else', 'ralph:start') is False
    assert perms.has_ralph_permission('joseph-lewis', 'ralph:start') is True


def test_allowlist_drops_blank_fields(monkeypatch):
    monkeypatch.setenv(
        perms.RALPH_ALLOWED_LOGINS_ENV, ' joseph-lewis , , brother-handle ,'
    )
    assert perms.ralph_allowed_logins() == {'joseph-lewis', 'brother-handle'}


# --------------------------------------------------------------------------
# ralph:stop own-loop safety valve (PRD §5.3)
# --------------------------------------------------------------------------


def test_loop_owner_may_always_stop_their_own_loop():
    # Not on the allow-list, but owns the loop → may stop it.
    assert (
        perms.has_ralph_permission('mallory', 'ralph:stop', is_owner=True)
        is True
    )


@pytest.mark.parametrize('permission', _NON_STOP_PERMS)
def test_owner_flag_does_not_leak_to_non_stop_permissions(permission):
    # The safety valve is stop-only — is_owner must grant nothing else.
    assert (
        perms.has_ralph_permission('mallory', permission, is_owner=True)
        is False
    )


# --------------------------------------------------------------------------
# Identity sanitisation + bad input
# --------------------------------------------------------------------------


def test_unknown_permission_raises_value_error():
    with pytest.raises(ValueError):
        perms.has_ralph_permission('joseph-lewis', 'ralph:delete-everything')


@pytest.mark.parametrize('bad_id', [None, '', '   ', '@@@', '!!!', 12345])
def test_unsanitisable_identity_is_denied(bad_id):
    assert perms.has_ralph_permission(bad_id, 'ralph:read') is False


# --------------------------------------------------------------------------
# require_ralph_permission — 403 path
# --------------------------------------------------------------------------


def test_require_passes_silently_for_allowlisted_user():
    # Must not raise.
    perms.require_ralph_permission('joseph-lewis', 'ralph:start')


@pytest.mark.parametrize('permission', _ALL_PERMS)
def test_require_raises_403_naming_the_permission(permission):
    with pytest.raises(HTTPException) as excinfo:
        perms.require_ralph_permission('mallory', permission)
    assert excinfo.value.status_code == 403
    assert permission in excinfo.value.detail


def test_require_allows_owner_to_stop():
    # Must not raise — own-loop safety valve via require_*.
    perms.require_ralph_permission('mallory', 'ralph:stop', is_owner=True)
