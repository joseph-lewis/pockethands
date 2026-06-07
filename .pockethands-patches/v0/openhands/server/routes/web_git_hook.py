"""Inbound git-push auto-deploy webhook (PRD §3.3, T-G4).

Mounts the ONE public, unauthenticated inbound endpoint that turns a push to a
connected branch into a redeploy of the owned site:

    POST /api/v1/web/git-hook/{provider}      provider ∈ github | gitlab

The handler follows the canonical **verify → filter → resolve → idempotency →
ownership → enqueue → 202** shape the existing webhooks use (T-G1 infra audit
§1.1/§1.2), reusing — never reinventing (guardrail rule 4) — the machinery the
Stripe/notify webhooks already proved:

* **HMAC / secret verify** mirrors the two existing inbound patterns:
    - **GitHub App** — a SINGLE App-level webhook secret (a host secret read at
      runtime from ``POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET``; PRD §7 / guardrail
      rule 6) keys an ``HMAC-SHA256(secret, raw_body)`` compared constant-time
      against ``X-Hub-Signature-256: sha256=<hex>`` (infra audit §4). Because the
      secret is global to the App, the signature is verified FIRST, before any
      trust-sensitive field is read.
    - **GitLab** — a per-connection flat ``X-Gitlab-Token`` shared secret,
      hashed + ``hmac.compare_digest``'d against the stored
      ``GitConnection.webhook_secret_hash`` via
      :meth:`GitConnectionRegistry.secret_matches` (infra audit §1.2). The token
      is per-connection, so the connection must be resolved first; no side effect
      runs before the token check passes.
* **Idempotency / replay** reuses the Stripe webhook's TTL-bounded
  :class:`_IdempotencyLRU`, keyed by ``connection_id`` + the provider delivery id
  (``X-GitHub-Delivery`` / ``X-Gitlab-Event-UUID``) so a redelivered push never
  deploys twice (PRD §3.3 "Idempotency").
* **Deploy** reuses the shared :func:`openhands.server.routes.web_deploy.run_deploy`
  (T-G3) with ``trigger='git_push'`` and the pushed commit as ``ref`` — exactly
  one build implementation (PRD §3.4). The webhook returns ``202`` immediately and
  never blocks on the build (PRD §3.3 step 6 / §10).

**Isolation (PRD §5.2, NON-NEGOTIABLE):** the deploy ``user_id`` is taken ONLY
from the resolved connection ROW (the inbound request carries no JWT), never the
event body. Before any deploy, the connection's ``site_slug`` is cross-checked
against the owner-scoped site registry — ``WebRegistry.get(connection.user_id,
slug)`` returns the record only if that user owns it, so a forged/mismatched
event whose connection points at another user's slug is rejected with **403** and
deploys nothing (the T-G4 cross-user forge test).

The ``web_deploy`` registries/`run_deploy` are referenced via the module object
(``wd.run_deploy`` / ``wd._site_registry`` / ``wd._deploy_registry``) — NOT
imported by value — so the per-test resets (``_reset_site_registry_for_tests`` /
``_reset_deploy_registry_for_tests``) are honoured.
"""
from __future__ import annotations

import contextlib
import hashlib
import hmac
import json
import logging
import os
import time
from typing import Any, Optional

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse

import openhands.server.routes.web_deploy as wd
from openhands.server.billing.stripe_webhook import _IdempotencyLRU
from openhands.server.routes.git_connection import (
    GitConnection,
    GitConnectionRegistry,
    SUPPORTED_PROVIDERS,
)

logger = logging.getLogger(__name__)

web_git_hook_router = APIRouter(prefix='/api/v1/web', tags=['web'])


# --------------------------------------------------------------------------
# Delivery-id replay protection (PRD §3.3 "Idempotency") — reuse the Stripe
# webhook's TTL-bounded LRU, keyed by connection_id + the provider delivery id.
# --------------------------------------------------------------------------

_IDEMPOTENCY_MAX = int(os.getenv('POCKETHANDS_GIT_HOOK_IDEMPOTENCY_MAX', '2048'))
_IDEMPOTENCY_TTL = float(os.getenv('POCKETHANDS_GIT_HOOK_IDEMPOTENCY_TTL', '3600'))

_delivery_idempotency = _IdempotencyLRU(
    max_entries=_IDEMPOTENCY_MAX, ttl_seconds=_IDEMPOTENCY_TTL
)

#: Per-user connection store (the inbound resolver, by (provider, repo_id,
#: branch)). A module-level instance like ``web_deploy._site_registry`` so the
#: app factory and tests share one root.
_connection_registry = GitConnectionRegistry()


def _reset_git_hook_state_for_tests(
    registry: Optional[GitConnectionRegistry] = None,
) -> None:
    """Test hook — fresh connection registry + empty idempotency cache.

    Points the connection store at a temp root (mirrors
    ``web_deploy._reset_site_registry_for_tests``) and clears the replay LRU so
    cases don't bleed into each other. Never called in production.
    """
    global _connection_registry, _delivery_idempotency
    _connection_registry = (
        registry if registry is not None else GitConnectionRegistry()
    )
    _delivery_idempotency = _IdempotencyLRU(
        max_entries=_IDEMPOTENCY_MAX, ttl_seconds=_IDEMPOTENCY_TTL
    )


# --------------------------------------------------------------------------
# Signature / secret verification
# --------------------------------------------------------------------------


def _github_app_webhook_secret() -> Optional[str]:
    """The GitHub App's single webhook secret (host secret, PRD §7 / rule 6).

    Read at runtime from ``POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET`` — never
    committed. ``None`` (unset/empty) means the server can't verify ANY GitHub
    event, so the handler refuses every one (503) rather than trusting unsigned
    input — the same fail-closed posture the Stripe verifier takes on a missing
    secret.
    """
    return os.getenv('POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET') or None


def _github_signature_ok(raw_body: bytes, header: str, secret: str) -> bool:
    """Constant-time check of GitHub's ``X-Hub-Signature-256`` (infra audit §4).

    ``header`` is ``sha256=<hex>`` where ``<hex>`` is
    ``HMAC-SHA256(secret, raw_body)`` (no timestamp, unlike Stripe). Computes the
    expected digest and ``hmac.compare_digest``'s it against the presented hex.
    Any malformed/missing header or empty secret is a clean ``False`` (→ 401).
    """
    if not secret or not header:
        return False
    prefix = 'sha256='
    if not header.startswith(prefix):
        return False
    presented = header[len(prefix):].strip()
    if not presented:
        return False
    expected = hmac.new(
        secret.encode('utf-8'), raw_body, hashlib.sha256
    ).hexdigest()
    return hmac.compare_digest(expected, presented)


# --------------------------------------------------------------------------
# Event parsing (untrusted until the signature/secret check passes)
# --------------------------------------------------------------------------


def _parse_json(raw_body: bytes) -> dict[str, Any]:
    try:
        data = json.loads(raw_body.decode('utf-8'))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise HTTPException(
            400, {'reason': 'invalid_json', 'detail': 'body is not valid JSON'}
        ) from exc
    if not isinstance(data, dict):
        raise HTTPException(
            400,
            {'reason': 'invalid_json', 'detail': 'event payload must be an object'},
        )
    return data


def _branch_from_ref(ref: Any) -> Optional[str]:
    """``refs/heads/<branch>`` → ``<branch>`` (a non-branch ref → ``None``).

    A push to a tag (``refs/tags/...``) or anything that isn't a branch head
    yields ``None`` so it falls through to the no-matching-connection no-op.
    """
    prefix = 'refs/heads/'
    if isinstance(ref, str) and ref.startswith(prefix):
        branch = ref[len(prefix):]
        return branch or None
    return None


class _PushEvent:
    """The normalized fields a provider push carries (PRD §3.3 step 3)."""

    __slots__ = ('repo_id', 'branch', 'commit', 'pusher')

    def __init__(
        self,
        repo_id: Optional[str],
        branch: Optional[str],
        commit: Optional[str],
        pusher: Optional[str],
    ) -> None:
        self.repo_id = repo_id
        self.branch = branch
        self.commit = commit
        self.pusher = pusher

    @property
    def is_resolvable(self) -> bool:
        """True iff we have the (repo_id, branch) needed to find a connection."""
        return bool(self.repo_id and self.branch)


def _extract_github_push(payload: dict[str, Any]) -> _PushEvent:
    repo = payload.get('repository')
    repo_id = repo.get('id') if isinstance(repo, dict) else None
    repo_id = str(repo_id) if repo_id is not None else None
    commit = payload.get('after')
    commit = commit if isinstance(commit, str) and commit else None
    pusher_obj = payload.get('pusher')
    pusher = pusher_obj.get('name') if isinstance(pusher_obj, dict) else None
    pusher = pusher if isinstance(pusher, str) and pusher else None
    return _PushEvent(repo_id, _branch_from_ref(payload.get('ref')), commit, pusher)


def _extract_gitlab_push(payload: dict[str, Any]) -> _PushEvent:
    project = payload.get('project')
    repo_id = project.get('id') if isinstance(project, dict) else None
    repo_id = str(repo_id) if repo_id is not None else None
    # GitLab carries the resulting commit on `checkout_sha`; `after` is the same
    # for a normal push (and present even when the tree didn't change).
    commit = payload.get('checkout_sha') or payload.get('after')
    commit = commit if isinstance(commit, str) and commit else None
    pusher = payload.get('user_username') or payload.get('user_name')
    pusher = pusher if isinstance(pusher, str) and pusher else None
    return _PushEvent(repo_id, _branch_from_ref(payload.get('ref')), commit, pusher)


# --------------------------------------------------------------------------
# Responses
# --------------------------------------------------------------------------


def _ignored(reason: str) -> JSONResponse:
    """A 200 no-op so the provider does NOT disable the hook (PRD §3.3 step 2/4).

    Used for non-push events and for a push with no matching connection — both
    are legitimate "nothing to do here" outcomes that must still 2xx.
    """
    return JSONResponse(status_code=200, content={'status': 'ignored', 'reason': reason})


# --------------------------------------------------------------------------
# Endpoint
# --------------------------------------------------------------------------


@web_git_hook_router.post('/git-hook/{provider}')
async def web_git_hook(provider: str, request: Request) -> JSONResponse:
    """`POST /api/v1/web/git-hook/{provider}` — inbound auto-deploy (PRD §3.3).

    PUBLIC (no JWT — GitHub/GitLab call it server-to-server). Verifies the
    provider signature/secret, filters to ``push`` events, resolves the owning
    :class:`GitConnection` by ``(provider, repo_id, branch)``, dedupes the
    delivery id, cross-checks site ownership, then enqueues the shared
    :func:`run_deploy` with the pushed commit and returns ``202`` fast. See the
    module docstring for the full security contract.
    """
    if provider not in SUPPORTED_PROVIDERS:
        raise HTTPException(
            404,
            {'reason': 'unknown_provider', 'detail': f'unsupported provider {provider!r}'},
        )
    raw_body = await request.body()
    if provider == 'github':
        return await _handle_github(request, raw_body)
    return await _handle_gitlab(request, raw_body)


async def _handle_github(request: Request, raw_body: bytes) -> JSONResponse:
    # Verify FIRST: the App webhook secret is global, so nothing trust-sensitive
    # is read before the signature is confirmed (infra audit §1.1).
    secret = _github_app_webhook_secret()
    if not secret:
        # Fail-closed: an unconfigured server can't authenticate any event.
        raise HTTPException(
            503,
            {'reason': 'webhook_not_configured',
             'detail': 'GitHub App webhook secret is not configured'},
        )
    if not _github_signature_ok(
        raw_body, request.headers.get('x-hub-signature-256', ''), secret
    ):
        raise HTTPException(
            401, {'reason': 'invalid_signature', 'detail': 'signature mismatch'}
        )

    event_type = request.headers.get('x-github-event', '')
    if event_type != 'push':
        # ping/installation/pull_request/etc. — ack so the hook stays enabled.
        return _ignored('not_a_push_event')

    payload = _parse_json(raw_body)
    event = _extract_github_push(payload)
    if not event.is_resolvable:
        return _ignored('unparseable_push')
    delivery_id = request.headers.get('x-github-delivery') or event.commit or ''
    return await _resolve_and_deploy(
        'github', event, delivery_id, presented_secret=None
    )


async def _handle_gitlab(request: Request, raw_body: bytes) -> JSONResponse:
    payload = _parse_json(raw_body)
    event_type = request.headers.get('x-gitlab-event', '')
    if event_type != 'Push Hook' and payload.get('object_kind') != 'push':
        return _ignored('not_a_push_event')
    event = _extract_gitlab_push(payload)
    if not event.is_resolvable:
        return _ignored('unparseable_push')
    # GitLab's secret is per-connection, so the token is verified inside
    # _resolve_and_deploy AFTER the connection is found (infra audit §1.2). No
    # side effect runs before that check passes.
    token = request.headers.get('x-gitlab-token', '')
    delivery_id = request.headers.get('x-gitlab-event-uuid') or event.commit or ''
    return await _resolve_and_deploy(
        'gitlab', event, delivery_id, presented_secret=token
    )


async def _resolve_and_deploy(
    provider: str,
    event: _PushEvent,
    delivery_id: str,
    *,
    presented_secret: Optional[str],
) -> JSONResponse:
    """Shared tail: connection lookup → (per-connection secret) → ownership →
    idempotency → debounce → enqueue (PRD §3.3 steps 4-7).

    ``presented_secret`` is ``None`` for GitHub (already HMAC-verified globally)
    and the ``X-Gitlab-Token`` value for GitLab (verified here against the
    resolved connection's stored hash).
    """
    registry = _connection_registry
    conn = registry.connection_for_event(provider, event.repo_id, event.branch)
    if conn is None:
        # Unknown repo/branch, or auto-deploy paused (enabled_only) — no-op.
        return _ignored('no_matching_connection')

    # GitLab per-connection token check (now that we know which connection).
    if presented_secret is not None and not GitConnectionRegistry.secret_matches(
        conn, presented_secret
    ):
        raise HTTPException(
            401, {'reason': 'invalid_signature', 'detail': 'token mismatch'}
        )

    # Isolation (PRD §5.2): the connection may ONLY redeploy a site its owner
    # owns. The owner-scoped get returns the record solely when conn.user_id
    # owns the slug; a forged/mismatched connection (or a vanished site) → 403.
    site = wd._site_registry.get(conn.user_id, conn.site_slug)
    if site is None:
        logger.warning(
            'git-hook: connection %s (user=%s) cannot deploy slug=%s — owner '
            'mismatch or missing site; rejected',
            conn.connection_id, conn.user_id, conn.site_slug,
        )
        raise HTTPException(
            403,
            {'reason': 'site_owner_mismatch',
             'detail': 'connection does not own the target site'},
        )

    # Replay protection (PRD §3.3 idempotency): same delivery id → no second
    # deploy. Keyed per-connection so two connections can't collide on an id.
    if delivery_id and not _delivery_idempotency.check_and_mark(
        f'{conn.connection_id}\x1f{delivery_id}'
    ):
        return JSONResponse(
            status_code=200,
            content={'status': 'duplicate', 'connectionId': conn.connection_id},
        )

    # Concurrency cap + coalesce-to-latest (PRD §3.3 step 5 / §5.6 / §10, T-G7).
    # The per-user in-flight cap guarantees no two concurrent deploys for the
    # same slug (a slug is owned by exactly one user). A push that lands while a
    # deploy is already running is NOT dropped: we record its LATEST commit on
    # the deploy registry's coalesce queue (keyed by the target slug, so a rapid
    # burst overwrites older commits) and the registry re-fires the most recent
    # one the moment the in-flight deploy finishes. Still a fast 202 — the build
    # runs later, never blocking the webhook.
    if wd._deploy_registry.user_has_inflight(conn.user_id):
        wd._deploy_registry.coalesce(
            conn.site_slug,
            {
                'user_id': conn.user_id,
                'repo': site.repo,
                'provider': conn.provider,
                'site_slug': conn.site_slug,
                'ref': event.commit or None,
                'module_dir': site.module_dir or '',
                'trigger': 'git_push',
                'actor': event.pusher or conn.user_id,
            },
        )
        _touch_connection(conn, event.commit, status='coalesced')
        return JSONResponse(
            status_code=202,
            content={'status': 'coalesced', 'connectionId': conn.connection_id},
        )

    # Enqueue the SHARED build path (T-G3) with the pushed commit as ref. The
    # owned site's repo/module_dir are authoritative (same URL/slug, TTL resets).
    job = wd.run_deploy(
        user_id=conn.user_id,
        repo=site.repo,
        provider=conn.provider,
        site_slug=conn.site_slug,
        ref=event.commit or None,
        module_dir=site.module_dir or '',
        trigger='git_push',
        actor=event.pusher or conn.user_id,
    )
    _touch_connection(conn, event.commit, status='queued')
    return JSONResponse(
        status_code=202,
        content={
            'status': 'accepted',
            'deployId': job.deploy_id,
            'slug': job.slug,
            'connectionId': conn.connection_id,
        },
    )


def _touch_connection(
    conn: GitConnection, commit: Optional[str], *, status: str
) -> None:
    """Stamp ``last_event_at`` / ``last_deployed_commit`` / ``last_deploy_status``
    on the connection and persist it (PRD §3.1/§3.3 step 7).

    A registry-write failure must NEVER fail the (already accepted) webhook, so
    the persist is best-effort — exactly the discipline the manual deploy uses
    when persisting the site record on READY.
    """
    conn.last_event_at = time.time()
    if commit:
        conn.last_deployed_commit = commit
    conn.last_deploy_status = status
    with contextlib.suppress(Exception):
        _connection_registry.put(conn)


__all__ = [
    'web_git_hook_router',
    '_reset_git_hook_state_for_tests',
]
