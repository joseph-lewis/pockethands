"""Ralph queue push notifications — server-side FCM/APNs send logic (T-RP-K5).

.. deprecated:: Phase 7 (POCKETHANDS_RALPH_MODE_AND_LEARNED_ORACLE_PRD §Phase 7)
    **SUPERSEDED — this module's standalone CLI and its separate ``devices.json``
    registry are NO LONGER the live push path.** Ralph loop pushes now route
    through the SINGLE unified dispatcher, the SAME way chat-state pushes do:

        ralph script  →  POST /api/v1/ralph/notify  (JWT-gated, owns-project)
                       →  openhands.server.push.ralph_events.send_ralph_event
                       →  openhands.server.push.dispatcher.PushDispatcher
                       →  the per-user ``device_tokens`` table (NOT devices.json)
                       →  oh://conversations/<id>  (NOT pockethands://ralph/<id>)

    Nothing in the live system invokes the ``python3 -m
    openhands.server.services.ralph_push`` CLI any more (the
    ``ralph_archive_and_advance.sh`` hook it referenced never existed — see PRD
    §Phase 7). The CLI + :class:`DeviceRegistry` (``devices.json``) are kept only
    so the historical T-RP-K5 unit tests still import; ``main()`` emits a
    :class:`DeprecationWarning`. Do NOT wire new callers to this module — use the
    ``/api/v1/ralph/notify`` endpoint + :mod:`openhands.server.push.ralph_events`
    instead. The APNs placeholder below is intentionally left untouched (iOS is a
    later PRD, post-Apple-Developer enrollment).

This module produces and dispatches the three Ralph **queue-lifecycle** push
notifications described in PRD §6.3 / T-RP-K5:

* ``queue_advanced``  — "📋 Ralph completed auth-refactor, starting billing-prd"
                        (the auto-advance hook popped the head of the queue and
                        spawned the next PRD's loop).
* ``queue_halted``    — "⚠️ Queue halted on auth-refactor — tap to resolve"
                        (the active loop ended on a non-clean terminal status,
                        so the queue did NOT advance — PRD §5.2.2 HALT policy).
* ``queue_completed`` — "✅ Queue done — all N PRDs complete"
                        (the final queued PRD finished and the queue is empty).

Design notes
------------
* **Best-effort, never load-bearing.** A push send failure must never break a
  Ralph loop or the auto-advance hook. Every public entrypoint aggregates
  per-token failures into a report and the CLI always exits 0.
* **Stubbable transports.** ``FcmTransport`` and ``ApnsTransport`` delegate the
  credential acquisition and the wire send to injectable callables, so the
  whole dispatch code path is unit-testable with no network, no Firebase
  service-account JSON, and no Apple ``.p8`` key present (T-RP-K5 "code path
  tested with stubbed FCM/APNs").
* **Graceful pre-enrollment degradation.** If the FCM service-account JSON or
  the APNs auth key are absent (the one-time user-blocking enrollment described
  in ``pockethands/docs/ralph_push_setup.md`` has not happened yet), the
  transport reports ``status='skipped' reason='not_configured'`` rather than
  raising — so the code ships and runs before the human uploads the certs.

The auto-advance bash hook (``ralph_archive_and_advance.sh``, T-RP-J6.5) fires
these notifications by shelling out to this module's CLI::

    python3 -m openhands.server.services.ralph_push \\
        --event queue_advanced --project-id openhandapp \\
        --completed-slug auth-refactor --next-slug billing-prd \\
        --config-dir /home/claude/openhands-ralph/push
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
import warnings
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Optional, Sequence

# --------------------------------------------------------------------------
# Constants
# --------------------------------------------------------------------------

#: The three Ralph queue-lifecycle events (PRD §6.3 / T-RP-K5).
EVENT_QUEUE_ADVANCED = 'queue_advanced'
EVENT_QUEUE_HALTED = 'queue_halted'
EVENT_QUEUE_COMPLETED = 'queue_completed'

QUEUE_EVENTS: frozenset[str] = frozenset(
    {EVENT_QUEUE_ADVANCED, EVENT_QUEUE_HALTED, EVENT_QUEUE_COMPLETED}
)

#: FCM HTTP v1 send endpoint (``{project}`` filled in per credentials).
FCM_V1_ENDPOINT = 'https://fcm.googleapis.com/v1/projects/{project}/messages:send'

#: APNs production host. The dev/sandbox host is `api.sandbox.push.apple.com`.
APNS_HOST = 'https://api.push.apple.com'

#: OAuth scope required to call the FCM v1 API with a service account.
FCM_OAUTH_SCOPE = 'https://www.googleapis.com/auth/firebase.messaging'

#: Default leaf filenames inside a push config dir (see `build_notifier`).
DEVICES_FILE = 'devices.json'
FCM_CREDENTIALS_FILE = 'fcm-service-account.json'
APNS_CONFIG_FILE = 'apns.json'

_NETWORK_TIMEOUT_SEC = 10.0


# --------------------------------------------------------------------------
# Errors
# --------------------------------------------------------------------------


class PushError(Exception):
    """Base class for push-notification errors."""


class PushNotConfigured(PushError):
    """A transport was asked to send but its credentials are absent.

    Raised only by the *default* credential/sender hooks. Transports catch it
    and downgrade to a ``skipped`` result so a not-yet-enrolled deployment
    still runs the full dispatch code path.
    """


# --------------------------------------------------------------------------
# HTTP plumbing (injectable)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class HttpResponse:
    """Minimal HTTP response — what an injectable `http_post` must return."""

    status: int
    body: str

    @property
    def ok(self) -> bool:
        return 200 <= self.status < 300


def urllib_post(
    url: str, headers: dict[str, str], data: bytes, *, timeout: float = _NETWORK_TIMEOUT_SEC
) -> HttpResponse:
    """Real HTTP/1.1 POST via the stdlib. Default `http_post` for FCM.

    FCM HTTP v1 is reachable over HTTP/1.1, so urllib suffices. APNs requires
    HTTP/2 and therefore supplies its own sender (see `ApnsTransport`).
    """
    request = urllib.request.Request(url, data=data, headers=headers, method='POST')
    try:
        with urllib.request.urlopen(request, timeout=timeout) as resp:  # noqa: S310
            return HttpResponse(resp.status, resp.read().decode('utf-8', 'replace'))
    except urllib.error.HTTPError as exc:
        return HttpResponse(exc.code, exc.read().decode('utf-8', 'replace'))
    except urllib.error.URLError as exc:
        return HttpResponse(0, f'url_error: {exc.reason}')


# --------------------------------------------------------------------------
# Notification model
# --------------------------------------------------------------------------


def _stringify(value: object) -> str:
    """FCM ``data`` payloads only carry string values — coerce safely."""
    if value is None:
        return ''
    if isinstance(value, bool):
        return 'true' if value else 'false'
    return str(value)


@dataclass(frozen=True)
class RalphNotification:
    """A built, transport-agnostic Ralph queue notification.

    `data` always maps str→str (FCM requirement); builders enforce this.
    """

    event: str
    title: str
    body: str
    data: dict[str, str] = field(default_factory=dict)

    def to_fcm_message(self, token: str) -> dict:
        """Build the `message` object for an FCM HTTP v1 ``messages:send`` call."""
        return {
            'message': {
                'token': token,
                'notification': {'title': self.title, 'body': self.body},
                'data': dict(self.data),
                'android': {'priority': 'high'},
            }
        }

    def to_apns_payload(self) -> dict:
        """Build the APNs JSON payload (the `aps` block + flattened data)."""
        payload: dict[str, object] = {
            'aps': {
                'alert': {'title': self.title, 'body': self.body},
                'sound': 'default',
            }
        }
        payload.update(self.data)
        return payload


# --------------------------------------------------------------------------
# Payload builders — one per queue event (PRD §6.3 wording)
# --------------------------------------------------------------------------


def _base_data(event: str, project_id: str, loop_id: Optional[str]) -> dict[str, str]:
    data = {
        'type': 'ralph_queue',
        'event': event,
        'project_id': _stringify(project_id),
        'deeplink': f'pockethands://ralph/{project_id}',
    }
    if loop_id:
        data['loop_id'] = _stringify(loop_id)
    return data


def build_queue_advanced(
    project_id: str,
    completed_slug: str,
    next_slug: str,
    *,
    loop_id: Optional[str] = None,
) -> RalphNotification:
    """Auto-advance fired: one PRD finished cleanly, the next has started."""
    data = _base_data(EVENT_QUEUE_ADVANCED, project_id, loop_id)
    data['completed_slug'] = _stringify(completed_slug)
    data['next_slug'] = _stringify(next_slug)
    return RalphNotification(
        event=EVENT_QUEUE_ADVANCED,
        title='📋 Ralph queue advanced',
        body=f'Ralph completed {completed_slug}, starting {next_slug}',
        data=data,
    )


def build_queue_halted(
    project_id: str,
    halted_slug: str,
    halt_reason: str,
    *,
    loop_id: Optional[str] = None,
) -> RalphNotification:
    """HALT fired: the loop ended on a non-clean status — queue did NOT advance."""
    data = _base_data(EVENT_QUEUE_HALTED, project_id, loop_id)
    data['halted_slug'] = _stringify(halted_slug)
    data['halt_reason'] = _stringify(halt_reason)
    return RalphNotification(
        event=EVENT_QUEUE_HALTED,
        title='⚠️ Ralph queue halted',
        body=f'Queue halted on {halted_slug} — tap to resolve',
        data=data,
    )


def build_queue_completed(
    project_id: str,
    total_prds: int,
    *,
    last_slug: Optional[str] = None,
    loop_id: Optional[str] = None,
) -> RalphNotification:
    """The final queued PRD finished and the queue is now empty."""
    data = _base_data(EVENT_QUEUE_COMPLETED, project_id, loop_id)
    data['total_prds'] = _stringify(total_prds)
    if last_slug:
        data['last_slug'] = _stringify(last_slug)
    return RalphNotification(
        event=EVENT_QUEUE_COMPLETED,
        title='✅ Ralph queue done',
        body=f'Queue done — all {total_prds} PRDs complete',
        data=data,
    )


# --------------------------------------------------------------------------
# Device registry
# --------------------------------------------------------------------------

ANDROID = 'android'
IOS = 'ios'


@dataclass(frozen=True)
class Device:
    """A registered phone that should receive Ralph queue notifications."""

    token: str
    platform: str  # 'android' | 'ios'


@dataclass
class DeviceRegistry:
    """The set of phones to notify, loaded from ``devices.json``.

    .. deprecated:: Phase 7
        **SUPERSEDED by the per-user ``device_tokens`` table.** The unified push
        path keys tokens by the JWT ``sub`` (see
        :mod:`openhands.server.push.dispatcher`); this flat, single-tenant
        ``devices.json`` registry is no longer written or read by any live code.
        Retained only for the historical T-RP-K5 unit tests.

    File shape::

        {"version": 1, "devices": [{"token": "...", "platform": "android"}]}
    """

    devices: list[Device] = field(default_factory=list)

    @classmethod
    def load(cls, path: Optional[Path]) -> 'DeviceRegistry':
        """Load a registry from `path`; an absent/malformed file → empty registry."""
        if path is None or not Path(path).is_file():
            return cls()
        try:
            raw = json.loads(Path(path).read_text(encoding='utf-8'))
        except (json.JSONDecodeError, OSError):
            return cls()
        entries = raw.get('devices') if isinstance(raw, dict) else None
        if not isinstance(entries, list):
            return cls()
        devices: list[Device] = []
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            token = entry.get('token')
            platform = str(entry.get('platform', '')).strip().lower()
            if not token or platform not in (ANDROID, IOS):
                continue
            devices.append(Device(token=str(token), platform=platform))
        return cls(devices=devices)

    def tokens(self, platform: str) -> list[str]:
        return [d.token for d in self.devices if d.platform == platform]

    @property
    def android_tokens(self) -> list[str]:
        return self.tokens(ANDROID)

    @property
    def ios_tokens(self) -> list[str]:
        return self.tokens(IOS)

    def __len__(self) -> int:  # pragma: no cover - trivial
        return len(self.devices)


# --------------------------------------------------------------------------
# Send results
# --------------------------------------------------------------------------

STATUS_SENT = 'sent'
STATUS_SKIPPED = 'skipped'
STATUS_FAILED = 'failed'


def mask_token(token: str) -> str:
    """Mask a device token for logs/reports (never print one in full)."""
    if len(token) <= 12:
        return token[:2] + '…'
    return f'{token[:6]}…{token[-4:]}'


@dataclass(frozen=True)
class SendResult:
    """Outcome of a single (transport, token) send attempt."""

    platform: str
    token_masked: str
    status: str  # 'sent' | 'skipped' | 'failed'
    reason: str = ''

    def as_dict(self) -> dict:
        return {
            'platform': self.platform,
            'token': self.token_masked,
            'status': self.status,
            'reason': self.reason,
        }


@dataclass
class NotifyReport:
    """Aggregate outcome of a `RalphPushNotifier.notify` call."""

    event: str
    results: list[SendResult] = field(default_factory=list)

    def _count(self, status: str) -> int:
        return sum(1 for r in self.results if r.status == status)

    @property
    def sent(self) -> int:
        return self._count(STATUS_SENT)

    @property
    def skipped(self) -> int:
        return self._count(STATUS_SKIPPED)

    @property
    def failed(self) -> int:
        return self._count(STATUS_FAILED)

    def as_dict(self) -> dict:
        return {
            'event': self.event,
            'sent': self.sent,
            'skipped': self.skipped,
            'failed': self.failed,
            'results': [r.as_dict() for r in self.results],
        }


# --------------------------------------------------------------------------
# Transports
# --------------------------------------------------------------------------

#: An FCM bearer-token provider — returns a short-lived OAuth access token.
TokenProvider = Callable[[], str]
#: An HTTP POST hook: (url, headers, body) -> HttpResponse.
HttpPost = Callable[[str, dict[str, str], bytes], HttpResponse]
#: An APNs low-level sender: (token, payload) -> HttpResponse.
ApnsSender = Callable[[str, dict], HttpResponse]


def _default_fcm_token_provider(credentials_path: Path) -> TokenProvider:
    """Build the production FCM token provider from a service-account JSON.

    Uses ``google-auth`` (installed in the OpenHands container per
    ``ralph_push_setup.md``). If the library is unavailable the provider raises
    `PushNotConfigured`, which the transport downgrades to a skipped result.
    """

    def _provider() -> str:
        try:
            from google.oauth2 import service_account  # type: ignore
            from google.auth.transport.requests import Request  # type: ignore
        except ImportError as exc:  # pragma: no cover - exercised via stub in tests
            raise PushNotConfigured(
                'google-auth is not installed; see pockethands/docs/ralph_push_setup.md'
            ) from exc
        creds = service_account.Credentials.from_service_account_file(
            str(credentials_path), scopes=[FCM_OAUTH_SCOPE]
        )
        creds.refresh(Request())
        return str(creds.token)

    return _provider


class FcmTransport:
    """Sends a `RalphNotification` to Android devices via FCM HTTP v1.

    The OAuth token acquisition (`token_provider`) and the wire send
    (`http_post`) are injectable so the dispatch logic is unit-testable with
    no Firebase service-account JSON present.
    """

    platform = ANDROID

    def __init__(
        self,
        project_id: Optional[str],
        *,
        token_provider: Optional[TokenProvider] = None,
        http_post: HttpPost = urllib_post,
    ) -> None:
        self.project_id = project_id
        self._token_provider = token_provider
        self._http_post = http_post

    @property
    def configured(self) -> bool:
        """True once both the FCM project id and a token provider are present."""
        return bool(self.project_id) and self._token_provider is not None

    @classmethod
    def from_credentials_file(
        cls,
        credentials_path: Optional[Path],
        *,
        token_provider: Optional[TokenProvider] = None,
        http_post: HttpPost = urllib_post,
    ) -> 'FcmTransport':
        """Build a transport from a service-account JSON file.

        An absent file yields an unconfigured transport (graceful pre-enrollment
        degradation). The FCM project id is read from the JSON's ``project_id``.
        """
        if credentials_path is None or not Path(credentials_path).is_file():
            return cls(None, token_provider=None, http_post=http_post)
        try:
            raw = json.loads(Path(credentials_path).read_text(encoding='utf-8'))
            project_id = str(raw.get('project_id') or '') or None
        except (json.JSONDecodeError, OSError):
            project_id = None
        provider = token_provider or _default_fcm_token_provider(Path(credentials_path))
        return cls(project_id, token_provider=provider, http_post=http_post)

    def send(self, token: str, notification: RalphNotification) -> SendResult:
        masked = mask_token(token)
        if not self.configured:
            return SendResult(self.platform, masked, STATUS_SKIPPED, 'not_configured')
        try:
            bearer = self._token_provider()  # type: ignore[misc]
        except PushNotConfigured as exc:
            return SendResult(self.platform, masked, STATUS_SKIPPED, str(exc))
        except Exception as exc:  # noqa: BLE001 - best-effort, never raise
            return SendResult(self.platform, masked, STATUS_FAILED, f'auth_error: {exc}')
        url = FCM_V1_ENDPOINT.format(project=self.project_id)
        headers = {
            'Authorization': f'Bearer {bearer}',
            'Content-Type': 'application/json',
        }
        body = json.dumps(notification.to_fcm_message(token)).encode('utf-8')
        try:
            resp = self._http_post(url, headers, body)
        except Exception as exc:  # noqa: BLE001 - best-effort, never raise
            return SendResult(self.platform, masked, STATUS_FAILED, f'send_error: {exc}')
        if resp.ok:
            return SendResult(self.platform, masked, STATUS_SENT, '')
        return SendResult(
            self.platform, masked, STATUS_FAILED, f'http_{resp.status}: {resp.body[:200]}'
        )


def _default_apns_sender(*_args: object, **_kwargs: object) -> HttpResponse:
    """Placeholder APNs sender used until Apple Developer enrollment completes.

    APNs requires an HTTP/2 client plus a JWT signed with the ``.p8`` auth key
    (ES256). That sender is wired post-enrollment per ``ralph_push_setup.md``.
    Until then this raises `PushNotConfigured`, downgraded to a skipped result.
    """
    raise PushNotConfigured(
        'APNs sender not wired — complete Apple Developer enrollment, see '
        'pockethands/docs/ralph_push_setup.md'
    )


class ApnsTransport:
    """Sends a `RalphNotification` to iOS devices via APNs.

    The wire send (`sender`) is injectable. The default sender raises
    `PushNotConfigured` (Apple Developer enrollment is the user-blocking step),
    which downgrades to a skipped result so the dispatch path still runs.
    """

    platform = IOS

    def __init__(
        self,
        bundle_id: Optional[str],
        *,
        sender: ApnsSender = _default_apns_sender,
        enabled: bool = False,
    ) -> None:
        self.bundle_id = bundle_id
        self._sender = sender
        self._enabled = enabled and bool(bundle_id)

    @property
    def configured(self) -> bool:
        return self._enabled

    @classmethod
    def from_config_file(
        cls,
        config_path: Optional[Path],
        *,
        sender: Optional[ApnsSender] = None,
    ) -> 'ApnsTransport':
        """Build a transport from ``apns.json``.

        File shape::

            {"bundle_id": "com.jeltechsolutions.pockethands",
             "key_id": "...", "team_id": "...", "key_path": "apns-key.p8"}

        An absent file yields an unconfigured transport. A real `sender` is
        only attached when one is explicitly injected (production wiring);
        otherwise the transport stays unconfigured (pre-enrollment).
        """
        if config_path is None or not Path(config_path).is_file():
            return cls(None, enabled=False)
        try:
            raw = json.loads(Path(config_path).read_text(encoding='utf-8'))
            bundle_id = str(raw.get('bundle_id') or '') or None
        except (json.JSONDecodeError, OSError):
            bundle_id = None
        if sender is None:
            return cls(bundle_id, enabled=False)
        return cls(bundle_id, sender=sender, enabled=True)

    def send(self, token: str, notification: RalphNotification) -> SendResult:
        masked = mask_token(token)
        if not self.configured:
            return SendResult(self.platform, masked, STATUS_SKIPPED, 'not_configured')
        try:
            resp = self._sender(token, notification.to_apns_payload())
        except PushNotConfigured as exc:
            return SendResult(self.platform, masked, STATUS_SKIPPED, str(exc))
        except Exception as exc:  # noqa: BLE001 - best-effort, never raise
            return SendResult(self.platform, masked, STATUS_FAILED, f'send_error: {exc}')
        if resp.ok:
            return SendResult(self.platform, masked, STATUS_SENT, '')
        return SendResult(
            self.platform, masked, STATUS_FAILED, f'http_{resp.status}: {resp.body[:200]}'
        )


# --------------------------------------------------------------------------
# Notifier orchestrator
# --------------------------------------------------------------------------


class RalphPushNotifier:
    """Fans a `RalphNotification` out to every registered device.

    A per-token failure is recorded in the report and never aborts the rest of
    the fan-out — push is best-effort and must not break a Ralph loop.
    """

    def __init__(
        self,
        registry: DeviceRegistry,
        *,
        fcm: Optional[FcmTransport] = None,
        apns: Optional[ApnsTransport] = None,
    ) -> None:
        self.registry = registry
        self.fcm = fcm
        self.apns = apns

    def notify(self, notification: RalphNotification) -> NotifyReport:
        report = NotifyReport(event=notification.event)
        if self.fcm is not None:
            for token in self.registry.android_tokens:
                report.results.append(self._safe_send(self.fcm, token, notification))
        if self.apns is not None:
            for token in self.registry.ios_tokens:
                report.results.append(self._safe_send(self.apns, token, notification))
        return report

    @staticmethod
    def _safe_send(transport, token: str, notification: RalphNotification) -> SendResult:
        try:
            return transport.send(token, notification)
        except Exception as exc:  # noqa: BLE001 - defence-in-depth, never raise
            return SendResult(
                transport.platform, mask_token(token), STATUS_FAILED, f'unexpected: {exc}'
            )

    # -- convenience wrappers ---------------------------------------------

    def notify_queue_advanced(
        self, project_id: str, completed_slug: str, next_slug: str, **kw: object
    ) -> NotifyReport:
        return self.notify(
            build_queue_advanced(project_id, completed_slug, next_slug, **kw)  # type: ignore[arg-type]
        )

    def notify_queue_halted(
        self, project_id: str, halted_slug: str, halt_reason: str, **kw: object
    ) -> NotifyReport:
        return self.notify(
            build_queue_halted(project_id, halted_slug, halt_reason, **kw)  # type: ignore[arg-type]
        )

    def notify_queue_completed(
        self, project_id: str, total_prds: int, **kw: object
    ) -> NotifyReport:
        return self.notify(
            build_queue_completed(project_id, total_prds, **kw)  # type: ignore[arg-type]
        )


def build_notifier(
    config_dir: Optional[Path],
    *,
    fcm_token_provider: Optional[TokenProvider] = None,
    fcm_http_post: HttpPost = urllib_post,
    apns_sender: Optional[ApnsSender] = None,
) -> RalphPushNotifier:
    """Assemble a `RalphPushNotifier` from a push config directory.

    The directory is expected to hold ``devices.json``,
    ``fcm-service-account.json`` and ``apns.json``. Any of them may be absent —
    the corresponding transport then degrades to ``not_configured`` and the
    dispatch path still runs end-to-end (the basis of the stubbed-cert test).
    """
    base = Path(config_dir) if config_dir is not None else None
    devices_path = base / DEVICES_FILE if base else None
    fcm_creds = base / FCM_CREDENTIALS_FILE if base else None
    apns_config = base / APNS_CONFIG_FILE if base else None

    registry = DeviceRegistry.load(devices_path)
    fcm = FcmTransport.from_credentials_file(
        fcm_creds, token_provider=fcm_token_provider, http_post=fcm_http_post
    )
    apns = ApnsTransport.from_config_file(apns_config, sender=apns_sender)
    return RalphPushNotifier(registry, fcm=fcm, apns=apns)


# --------------------------------------------------------------------------
# CLI — SUPERSEDED (Phase 7). Was "invoked by the auto-advance bash hook"
# (ralph_archive_and_advance.sh), but that hook never existed and nothing in the
# live system shells out to this CLI any more. Ralph loop pushes now go through
# POST /api/v1/ralph/notify → openhands.server.push.ralph_events →
# PushDispatcher → the per-user device_tokens table. Kept import-stable for the
# historical T-RP-K5 tests only; main() emits a DeprecationWarning.
# --------------------------------------------------------------------------


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog='ralph_push',
        description='Send a Ralph queue-lifecycle push notification (best-effort).',
    )
    parser.add_argument('--event', required=True, choices=sorted(QUEUE_EVENTS))
    parser.add_argument('--project-id', required=True)
    parser.add_argument(
        '--config-dir',
        required=True,
        help='Directory holding devices.json / fcm-service-account.json / apns.json',
    )
    parser.add_argument('--loop-id', default=None)
    # queue_advanced
    parser.add_argument('--completed-slug', default=None)
    parser.add_argument('--next-slug', default=None)
    # queue_halted
    parser.add_argument('--halted-slug', default=None)
    parser.add_argument('--halt-reason', default=None)
    # queue_completed
    parser.add_argument('--total-prds', type=int, default=0)
    parser.add_argument('--last-slug', default=None)
    return parser


def _notification_from_args(args: argparse.Namespace) -> RalphNotification:
    if args.event == EVENT_QUEUE_ADVANCED:
        return build_queue_advanced(
            args.project_id,
            args.completed_slug or 'previous PRD',
            args.next_slug or 'next PRD',
            loop_id=args.loop_id,
        )
    if args.event == EVENT_QUEUE_HALTED:
        return build_queue_halted(
            args.project_id,
            args.halted_slug or 'current PRD',
            args.halt_reason or 'unknown',
            loop_id=args.loop_id,
        )
    return build_queue_completed(
        args.project_id,
        args.total_prds,
        last_slug=args.last_slug,
        loop_id=args.loop_id,
    )


def main(argv: Optional[Sequence[str]] = None) -> int:
    """CLI entrypoint. Always returns 0 — push is best-effort, never fatal.

    .. deprecated:: Phase 7
        This standalone CLI is superseded by ``POST /api/v1/ralph/notify`` →
        :mod:`openhands.server.push.ralph_events` →
        :class:`~openhands.server.push.dispatcher.PushDispatcher`. It is no
        longer wired into any ralph script; do not add new callers.
    """
    warnings.warn(
        'openhands.server.services.ralph_push CLI is deprecated (Phase 7): ralph '
        'pushes now route through POST /api/v1/ralph/notify → '
        'openhands.server.push.ralph_events → PushDispatcher (per-user '
        'device_tokens, oh://conversations/<id>). This CLI + devices.json are '
        'no longer the live path.',
        DeprecationWarning,
        stacklevel=2,
    )
    args = _build_arg_parser().parse_args(argv)
    notifier = build_notifier(Path(args.config_dir))
    notification = _notification_from_args(args)
    report = notifier.notify(notification)
    print(json.dumps(report.as_dict(), indent=2))
    return 0


__all__ = [
    'EVENT_QUEUE_ADVANCED',
    'EVENT_QUEUE_HALTED',
    'EVENT_QUEUE_COMPLETED',
    'QUEUE_EVENTS',
    'RalphNotification',
    'build_queue_advanced',
    'build_queue_halted',
    'build_queue_completed',
    'Device',
    'DeviceRegistry',
    'SendResult',
    'NotifyReport',
    'HttpResponse',
    'urllib_post',
    'mask_token',
    'FcmTransport',
    'ApnsTransport',
    'RalphPushNotifier',
    'build_notifier',
    'PushError',
    'PushNotConfigured',
    'main',
]


if __name__ == '__main__':  # pragma: no cover - CLI shim
    sys.exit(main())
