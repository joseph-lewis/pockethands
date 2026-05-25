"""Unit tests for `openhands.server.services.ralph_push` (T-RP-K5).

Covers the Ralph queue push-notification send logic with **stubbed FCM/APNs**
transports — no Firebase service-account JSON, no Apple `.p8` key, no network:

- The three PRD §6.3 payload builders (advanced / halted / completed) — wording,
  `data` block contents, and the str-only invariant FCM requires.
- `RalphNotification.to_fcm_message` / `to_apns_payload` shapes.
- `DeviceRegistry.load` — valid file, absent file, malformed JSON, bad rows,
  per-platform token filtering.
- `FcmTransport` — not-configured → skipped; configured with injected
  token-provider + http_post → sent; HTTP error → failed; auth error → failed.
- `ApnsTransport` — default (pre-enrollment) → skipped; injected sender → sent;
  sender failure → failed.
- `RalphPushNotifier.notify` — fan-out across android+ios, per-token failure
  isolation, convenience wrappers.
- `build_notifier` — graceful degradation when the config dir is empty (the
  stubbed-cert code-path-runs assertion T-RP-K5 names).
- `main` — CLI exits 0 and prints a JSON report even with no certs present.
"""
from __future__ import annotations

import json
from pathlib import Path

from openhands.server.services.ralph_push import (
    ANDROID,
    EVENT_QUEUE_ADVANCED,
    EVENT_QUEUE_COMPLETED,
    EVENT_QUEUE_HALTED,
    IOS,
    STATUS_FAILED,
    STATUS_SENT,
    STATUS_SKIPPED,
    ApnsTransport,
    Device,
    DeviceRegistry,
    FcmTransport,
    HttpResponse,
    NotifyReport,
    RalphNotification,
    RalphPushNotifier,
    build_notifier,
    build_queue_advanced,
    build_queue_completed,
    build_queue_halted,
    main,
    mask_token,
)


# --------------------------------------------------------------------------
# Stubs / helpers
# --------------------------------------------------------------------------


class RecordingHttpPost:
    """A stub `http_post` that records calls and returns a scripted response."""

    def __init__(self, response: HttpResponse) -> None:
        self.response = response
        self.calls: list[tuple[str, dict, bytes]] = []

    def __call__(self, url: str, headers: dict, body: bytes) -> HttpResponse:
        self.calls.append((url, headers, body))
        return self.response


class RecordingApnsSender:
    """A stub APNs sender that records (token, payload) and returns a response."""

    def __init__(self, response: HttpResponse) -> None:
        self.response = response
        self.calls: list[tuple[str, dict]] = []

    def __call__(self, token: str, payload: dict) -> HttpResponse:
        self.calls.append((token, payload))
        return self.response


def _ok_fcm() -> FcmTransport:
    """A fully-configured FCM transport whose wire send always succeeds."""
    return FcmTransport(
        'pockethands-app',
        token_provider=lambda: 'test-bearer-token',
        http_post=RecordingHttpPost(HttpResponse(200, '{"name":"projects/x/messages/1"}')),
    )


def _ok_apns(sender: RecordingApnsSender | None = None) -> ApnsTransport:
    sender = sender or RecordingApnsSender(HttpResponse(200, ''))
    return ApnsTransport('com.jeltechsolutions.pockethands', sender=sender, enabled=True)


def _write_devices(tmp_path: Path, devices: list[dict]) -> Path:
    path = tmp_path / 'devices.json'
    path.write_text(json.dumps({'version': 1, 'devices': devices}), encoding='utf-8')
    return path


# --------------------------------------------------------------------------
# Payload builders
# --------------------------------------------------------------------------


def test_build_queue_advanced_wording_and_data():
    note = build_queue_advanced('openhandapp', 'auth-refactor', 'billing-prd', loop_id='L1')
    assert note.event == EVENT_QUEUE_ADVANCED
    assert note.body == 'Ralph completed auth-refactor, starting billing-prd'
    assert note.data['type'] == 'ralph_queue'
    assert note.data['event'] == EVENT_QUEUE_ADVANCED
    assert note.data['project_id'] == 'openhandapp'
    assert note.data['completed_slug'] == 'auth-refactor'
    assert note.data['next_slug'] == 'billing-prd'
    assert note.data['loop_id'] == 'L1'
    assert note.data['deeplink'] == 'pockethands://ralph/openhandapp'


def test_build_queue_halted_wording_and_data():
    note = build_queue_halted('openhandapp', 'auth-refactor', 'paused_max_failures')
    assert note.event == EVENT_QUEUE_HALTED
    assert note.body == 'Queue halted on auth-refactor — tap to resolve'
    assert note.data['halted_slug'] == 'auth-refactor'
    assert note.data['halt_reason'] == 'paused_max_failures'
    assert 'loop_id' not in note.data  # omitted when not supplied


def test_build_queue_completed_wording_and_data():
    note = build_queue_completed('openhandapp', 3, last_slug='analytics')
    assert note.event == EVENT_QUEUE_COMPLETED
    assert note.body == 'Queue done — all 3 PRDs complete'
    assert note.data['total_prds'] == '3'  # coerced to string
    assert note.data['last_slug'] == 'analytics'


def test_all_data_values_are_strings():
    """FCM data payloads only accept string values — every builder must comply."""
    for note in (
        build_queue_advanced('p', 'a', 'b', loop_id='L'),
        build_queue_halted('p', 'a', 'r', loop_id='L'),
        build_queue_completed('p', 7, last_slug='z', loop_id='L'),
    ):
        assert all(isinstance(v, str) for v in note.data.values())


def test_to_fcm_message_shape():
    note = build_queue_advanced('openhandapp', 'auth', 'billing')
    msg = note.to_fcm_message('device-token-123')
    assert msg['message']['token'] == 'device-token-123'
    assert msg['message']['notification']['title'] == note.title
    assert msg['message']['notification']['body'] == note.body
    assert msg['message']['data'] == note.data
    assert msg['message']['android']['priority'] == 'high'


def test_to_apns_payload_shape():
    note = build_queue_halted('openhandapp', 'auth', 'blocked')
    payload = note.to_apns_payload()
    assert payload['aps']['alert']['title'] == note.title
    assert payload['aps']['alert']['body'] == note.body
    assert payload['aps']['sound'] == 'default'
    assert payload['event'] == EVENT_QUEUE_HALTED  # data flattened alongside aps


# --------------------------------------------------------------------------
# DeviceRegistry
# --------------------------------------------------------------------------


def test_device_registry_load_valid(tmp_path):
    path = _write_devices(
        tmp_path,
        [
            {'token': 'andr-1', 'platform': 'android'},
            {'token': 'ios-1', 'platform': 'ios'},
            {'token': 'andr-2', 'platform': 'ANDROID'},  # case-insensitive
        ],
    )
    reg = DeviceRegistry.load(path)
    assert reg.android_tokens == ['andr-1', 'andr-2']
    assert reg.ios_tokens == ['ios-1']
    assert len(reg) == 3


def test_device_registry_load_missing_file_is_empty(tmp_path):
    reg = DeviceRegistry.load(tmp_path / 'nope.json')
    assert len(reg) == 0
    assert reg.android_tokens == []


def test_device_registry_load_malformed_is_empty(tmp_path):
    path = tmp_path / 'devices.json'
    path.write_text('{not json', encoding='utf-8')
    assert len(DeviceRegistry.load(path)) == 0


def test_device_registry_skips_bad_rows(tmp_path):
    path = _write_devices(
        tmp_path,
        [
            {'token': 'good', 'platform': 'android'},
            {'token': '', 'platform': 'android'},  # empty token
            {'token': 'x', 'platform': 'windows'},  # unknown platform
            'not-a-dict',
            {'platform': 'ios'},  # missing token
        ],
    )
    reg = DeviceRegistry.load(path)
    assert [d.token for d in reg.devices] == ['good']


# --------------------------------------------------------------------------
# FcmTransport
# --------------------------------------------------------------------------


def test_fcm_not_configured_returns_skipped():
    transport = FcmTransport(None)
    assert transport.configured is False
    result = transport.send('tok', build_queue_completed('p', 1))
    assert result.status == STATUS_SKIPPED
    assert result.reason == 'not_configured'
    assert result.platform == ANDROID


def test_fcm_configured_sends_and_builds_request():
    http = RecordingHttpPost(HttpResponse(200, '{}'))
    transport = FcmTransport(
        'pockethands-app', token_provider=lambda: 'BEARER', http_post=http
    )
    assert transport.configured is True
    note = build_queue_advanced('openhandapp', 'auth', 'billing')
    result = transport.send('device-xyz', note)
    assert result.status == STATUS_SENT
    assert len(http.calls) == 1
    url, headers, body = http.calls[0]
    assert url.endswith('/projects/pockethands-app/messages:send')
    assert headers['Authorization'] == 'Bearer BEARER'
    assert json.loads(body)['message']['token'] == 'device-xyz'


def test_fcm_http_error_returns_failed():
    http = RecordingHttpPost(HttpResponse(404, 'NotRegistered'))
    transport = FcmTransport('p', token_provider=lambda: 'B', http_post=http)
    result = transport.send('dead-token', build_queue_completed('p', 1))
    assert result.status == STATUS_FAILED
    assert 'http_404' in result.reason


def test_fcm_auth_error_returns_failed():
    def _boom() -> str:
        raise RuntimeError('keyfile corrupt')

    transport = FcmTransport('p', token_provider=_boom, http_post=RecordingHttpPost(HttpResponse(200, '')))
    result = transport.send('tok', build_queue_completed('p', 1))
    assert result.status == STATUS_FAILED
    assert 'auth_error' in result.reason


def test_fcm_from_credentials_file_absent_is_unconfigured(tmp_path):
    transport = FcmTransport.from_credentials_file(tmp_path / 'missing.json')
    assert transport.configured is False


def test_fcm_from_credentials_file_reads_project_id(tmp_path):
    creds = tmp_path / 'fcm-service-account.json'
    creds.write_text(json.dumps({'project_id': 'pockethands-app'}), encoding='utf-8')
    transport = FcmTransport.from_credentials_file(
        creds, token_provider=lambda: 'B', http_post=RecordingHttpPost(HttpResponse(200, ''))
    )
    assert transport.project_id == 'pockethands-app'
    assert transport.configured is True


# --------------------------------------------------------------------------
# ApnsTransport
# --------------------------------------------------------------------------


def test_apns_default_is_unconfigured_pre_enrollment():
    """Without an injected sender the APNs transport stays unconfigured."""
    transport = ApnsTransport('com.jeltechsolutions.pockethands')
    assert transport.configured is False
    result = transport.send('tok', build_queue_completed('p', 1))
    assert result.status == STATUS_SKIPPED
    assert result.reason == 'not_configured'
    assert result.platform == IOS


def test_apns_configured_sends():
    sender = RecordingApnsSender(HttpResponse(200, ''))
    transport = ApnsTransport('com.jel.pockethands', sender=sender, enabled=True)
    note = build_queue_halted('openhandapp', 'auth', 'blocked')
    result = transport.send('ios-token', note)
    assert result.status == STATUS_SENT
    assert sender.calls[0][0] == 'ios-token'
    assert sender.calls[0][1]['aps']['alert']['title'] == note.title


def test_apns_sender_failure_returns_failed():
    sender = RecordingApnsSender(HttpResponse(410, 'BadDeviceToken'))
    transport = ApnsTransport('com.jel.pockethands', sender=sender, enabled=True)
    result = transport.send('tok', build_queue_completed('p', 1))
    assert result.status == STATUS_FAILED
    assert 'http_410' in result.reason


def test_apns_from_config_file_absent_is_unconfigured(tmp_path):
    transport = ApnsTransport.from_config_file(tmp_path / 'missing.json')
    assert transport.configured is False


# --------------------------------------------------------------------------
# RalphPushNotifier
# --------------------------------------------------------------------------


def test_notifier_fans_out_to_android_and_ios():
    registry = DeviceRegistry(
        devices=[
            Device('andr-1', ANDROID),
            Device('andr-2', ANDROID),
            Device('ios-1', IOS),
        ]
    )
    notifier = RalphPushNotifier(registry, fcm=_ok_fcm(), apns=_ok_apns())
    report = notifier.notify(build_queue_completed('openhandapp', 2))
    assert report.sent == 3
    assert report.failed == 0
    assert {r.platform for r in report.results} == {ANDROID, IOS}


def test_notifier_isolates_per_token_failure():
    """A failing token must not abort the rest of the fan-out."""

    class FlakyHttp:
        def __init__(self) -> None:
            self.n = 0

        def __call__(self, url, headers, body):
            self.n += 1
            return HttpResponse(200, '') if self.n != 2 else HttpResponse(503, 'down')

    fcm = FcmTransport('p', token_provider=lambda: 'B', http_post=FlakyHttp())
    registry = DeviceRegistry(devices=[Device(f'a{i}', ANDROID) for i in range(3)])
    report = RalphPushNotifier(registry, fcm=fcm).notify(build_queue_completed('p', 1))
    assert report.sent == 2
    assert report.failed == 1
    assert len(report.results) == 3


def test_notifier_skips_when_transports_unconfigured():
    registry = DeviceRegistry(devices=[Device('a1', ANDROID), Device('i1', IOS)])
    notifier = RalphPushNotifier(
        registry, fcm=FcmTransport(None), apns=ApnsTransport('bundle')
    )
    report = notifier.notify(build_queue_advanced('p', 'a', 'b'))
    assert report.skipped == 2
    assert report.sent == 0
    assert report.failed == 0


def test_notifier_convenience_wrappers():
    registry = DeviceRegistry(devices=[Device('a1', ANDROID)])
    notifier = RalphPushNotifier(registry, fcm=_ok_fcm())
    assert notifier.notify_queue_advanced('p', 'a', 'b').event == EVENT_QUEUE_ADVANCED
    assert notifier.notify_queue_halted('p', 'a', 'r').event == EVENT_QUEUE_HALTED
    assert notifier.notify_queue_completed('p', 4).event == EVENT_QUEUE_COMPLETED


def test_notify_report_as_dict_shape():
    registry = DeviceRegistry(devices=[Device('a1', ANDROID)])
    report = RalphPushNotifier(registry, fcm=_ok_fcm()).notify(build_queue_completed('p', 1))
    d = report.as_dict()
    assert d['event'] == EVENT_QUEUE_COMPLETED
    assert d['sent'] == 1 and d['skipped'] == 0 and d['failed'] == 0
    assert d['results'][0]['platform'] == ANDROID
    assert d['results'][0]['status'] == STATUS_SENT


# --------------------------------------------------------------------------
# build_notifier — graceful degradation with no certs (the stubbed-cert path)
# --------------------------------------------------------------------------


def test_build_notifier_empty_config_dir_runs_full_path(tmp_path):
    """T-RP-K5: with no FCM JSON / APNs key the dispatch code path still runs."""
    notifier = build_notifier(tmp_path)
    assert notifier.fcm is not None and notifier.fcm.configured is False
    assert notifier.apns is not None and notifier.apns.configured is False
    # No devices.json either → empty registry → a clean, empty report.
    report = notifier.notify(build_queue_advanced('p', 'a', 'b'))
    assert report.sent == 0 and report.failed == 0
    assert report.results == []


def test_build_notifier_with_devices_but_no_certs_skips(tmp_path):
    _write_devices(tmp_path, [{'token': 'a1', 'platform': 'android'}])
    notifier = build_notifier(tmp_path)
    report = notifier.notify(build_queue_completed('p', 1))
    assert report.skipped == 1  # device known, transport not configured


def test_build_notifier_injected_stubs_send(tmp_path):
    _write_devices(
        tmp_path,
        [{'token': 'a1', 'platform': 'android'}, {'token': 'i1', 'platform': 'ios'}],
    )
    (tmp_path / 'fcm-service-account.json').write_text(
        json.dumps({'project_id': 'pockethands-app'}), encoding='utf-8'
    )
    (tmp_path / 'apns.json').write_text(
        json.dumps({'bundle_id': 'com.jel.pockethands'}), encoding='utf-8'
    )
    notifier = build_notifier(
        tmp_path,
        fcm_token_provider=lambda: 'B',
        fcm_http_post=RecordingHttpPost(HttpResponse(200, '')),
        apns_sender=RecordingApnsSender(HttpResponse(200, '')),
    )
    report = notifier.notify(build_queue_completed('p', 2))
    assert report.sent == 2


# --------------------------------------------------------------------------
# mask_token + CLI
# --------------------------------------------------------------------------


def test_mask_token_never_reveals_full_token():
    assert mask_token('short') == 'sh…'
    masked = mask_token('abcdef0123456789longtoken')
    assert masked == 'abcdef…oken'
    assert 'longtoken' not in masked or masked.count('…') == 1


def test_cli_main_exits_zero_with_no_certs(tmp_path, capsys):
    """The CLI is best-effort: exit 0 + a JSON report even with nothing wired."""
    rc = main(
        [
            '--event', 'queue_advanced',
            '--project-id', 'openhandapp',
            '--completed-slug', 'auth',
            '--next-slug', 'billing',
            '--config-dir', str(tmp_path),
        ]
    )
    assert rc == 0
    payload = json.loads(capsys.readouterr().out)
    assert payload['event'] == EVENT_QUEUE_ADVANCED
    assert payload['sent'] == 0


def test_cli_main_halted_and_completed_events(tmp_path, capsys):
    assert main(
        ['--event', 'queue_halted', '--project-id', 'p',
         '--halted-slug', 'auth', '--halt-reason', 'blocked',
         '--config-dir', str(tmp_path)]
    ) == 0
    assert json.loads(capsys.readouterr().out)['event'] == EVENT_QUEUE_HALTED
    assert main(
        ['--event', 'queue_completed', '--project-id', 'p',
         '--total-prds', '5', '--config-dir', str(tmp_path)]
    ) == 0
    assert json.loads(capsys.readouterr().out)['event'] == EVENT_QUEUE_COMPLETED
