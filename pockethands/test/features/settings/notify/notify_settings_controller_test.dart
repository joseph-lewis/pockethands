// Tests for [NotifySettingsController] (Notify settings surface,
// GOCODE_NOTIFY_ENHANCEMENT PRD §3.6 / T-A2).
//
// The acceptance criteria for T-A2 are the StateNotifier's OPTIMISTIC + REVERT
// contract:
//
//   1. Initial load adopts the server's merged blob + updated_by/at metadata.
//   2. A setter reflects the new value in `state` IMMEDIATELY (before the PUT
//      resolves), sends only the MINIMAL partial diff, then adopts the server's
//      canonical returned blob on success.
//   3. On error / unauthorized, the prior blob + metadata are RESTORED so the
//      UI never lies about the stored state; `lastError` / `unauthorized` are
//      surfaced.
//
// Exercised against an in-memory [NotifySettingsService] subclass injected via
// a Riverpod override of [notifySettingsServiceProvider]; the base ctor wants a
// `Dio` we pass but never touch (the overrides don't call super). We leave
// [serverConfigProvider] real — the controller only reads `.baseUrl`.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_controller.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

/// In-memory `NotifySettingsService` — returns canned load/update results and
/// captures the diffs / repo params the controller sent, so each test can drive
/// the optimistic + revert flow without any wire.
class _FakeNotifyService extends NotifySettingsService {
  _FakeNotifyService() : super(dio: Dio());

  // GET behaviour.
  NotifySettingsLoad getResult = NotifySettingsLoadOk(
    NotifySettingsResult(settings: NotifySettings.defaults()),
  );
  int getCalls = 0;
  String? lastRepoKey;
  String? lastRepoLabel;

  // PUT behaviour. When [updateCompleter] is set, the PUT future blocks on it so
  // a test can observe the optimistic mid-flight state before resolving.
  NotifySettingsLoad updateResult = NotifySettingsLoadOk(
    NotifySettingsResult(settings: NotifySettings.defaults()),
  );
  Completer<void>? updateGate;
  final List<Map<String, dynamic>> sentDiffs = <Map<String, dynamic>>[];

  @override
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async {
    getCalls++;
    lastRepoKey = repoKey;
    lastRepoLabel = repoLabel;
    return getResult;
  }

  @override
  Future<NotifySettingsLoad> updateSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    sentDiffs.add(diff);
    if (updateGate != null) await updateGate!.future;
    return updateResult;
  }
}

NotifySettingsLoadOk _ok(
  NotifySettings settings, {
  String updatedBy = 'app',
  DateTime? updatedAt,
}) {
  return NotifySettingsLoadOk(
    NotifySettingsResult(
      settings: settings,
      updatedBy: updatedBy,
      updatedAt: updatedAt,
    ),
  );
}

ProviderContainer _container(_FakeNotifyService fake) {
  final c = ProviderContainer(overrides: <Override>[
    notifySettingsServiceProvider.overrideWithValue(fake),
  ]);
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('NotifySettingsController.refresh', () {
    test('adopts the server merged blob + updated metadata', () async {
      final fake = _FakeNotifyService();
      fake.getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true, defaultBranch: 'dev'),
        ),
        updatedBy: 'cli:MacBook',
        updatedAt: DateTime.utc(2026, 6, 3, 1),
      );
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);

      await ctrl.refresh();

      final s = c.read(notifySettingsControllerProvider);
      expect(s.isLoading, false);
      expect(s.settings.autoPush.enabled, true);
      expect(s.settings.autoPush.defaultBranch, 'dev');
      expect(s.updatedBy, 'cli:MacBook');
      expect(s.updatedAt, isNotNull);
      expect(s.lastError, isNull);
    });

    test('remembers repo_key/label across subsequent refreshes', () async {
      final fake = _FakeNotifyService();
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);

      await ctrl.refresh(repoKey: 'abc123', repoLabel: 'owner/repo');
      expect(fake.lastRepoKey, 'abc123');
      expect(fake.lastRepoLabel, 'owner/repo');

      // A bare refresh (e.g. pull-to-refresh) keeps the prior repo scope.
      await ctrl.refresh();
      expect(fake.lastRepoKey, 'abc123');
      expect(fake.lastRepoLabel, 'owner/repo');
    });

    test('401 surfaces unauthorized + sign-in hint', () async {
      final fake = _FakeNotifyService()
        ..getResult = const NotifySettingsLoadUnauthorized();
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);

      await ctrl.refresh();

      final s = c.read(notifySettingsControllerProvider);
      expect(s.unauthorized, true);
      expect(s.isLoading, false);
      expect(s.lastError, contains('session expired'));
    });

    test('load error surfaces the server message', () async {
      final fake = _FakeNotifyService()
        ..getResult = const NotifySettingsLoadError('boom');
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);

      await ctrl.refresh();

      expect(c.read(notifySettingsControllerProvider).lastError, 'boom');
    });
  });

  group('optimistic + revert — setAutoPushEnabled', () {
    test('reflects the new value immediately, then adopts the server blob',
        () async {
      final fake = _FakeNotifyService();
      // Server echoes the merged blob (auto-push now on) with fresh metadata.
      fake.updateResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
        updatedBy: 'app',
        updatedAt: DateTime.utc(2026, 6, 3, 2),
      );
      fake.updateGate = Completer<void>();
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);
      // Start from a loaded (auto-push off) state.
      await ctrl.refresh();
      expect(c.read(notifySettingsControllerProvider).settings.autoPush.enabled,
          false);

      // Kick off the write but DON'T resolve the PUT yet.
      final future = ctrl.setAutoPushEnabled(true);

      // Optimistic: state already shows ON, and `saving` is true, mid-flight.
      final mid = c.read(notifySettingsControllerProvider);
      expect(mid.settings.autoPush.enabled, true);
      expect(mid.saving, true);

      // Only the minimal leaf diff was sent (no whole-blob clobber).
      expect(fake.sentDiffs.single, <String, dynamic>{
        'auto_push': <String, dynamic>{'enabled': true},
      });

      // Resolve the PUT → adopt the server's canonical blob + metadata.
      fake.updateGate!.complete();
      await future;
      final done = c.read(notifySettingsControllerProvider);
      expect(done.saving, false);
      expect(done.settings.autoPush.enabled, true);
      expect(done.updatedBy, 'app');
      expect(done.updatedAt, DateTime.utc(2026, 6, 3, 2));
    });

    test('reverts to the prior value on a save error', () async {
      final fake = _FakeNotifyService()
        ..updateResult = const NotifySettingsLoadError('server said no');
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);
      await ctrl.refresh(); // auto-push off

      await ctrl.setAutoPushEnabled(true);

      final s = c.read(notifySettingsControllerProvider);
      expect(s.settings.autoPush.enabled, false); // reverted
      expect(s.saving, false);
      expect(s.lastError, 'server said no');
    });

    test('reverts + flags unauthorized on a 401 save', () async {
      final fake = _FakeNotifyService()
        ..updateResult = const NotifySettingsLoadUnauthorized();
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);
      await ctrl.refresh();

      await ctrl.setAutoPushEnabled(true);

      final s = c.read(notifySettingsControllerProvider);
      expect(s.settings.autoPush.enabled, false); // reverted
      expect(s.unauthorized, true);
      expect(s.lastError, contains('session expired'));
    });

    test('a save error preserves the prior updated_by/at metadata', () async {
      final fake = _FakeNotifyService();
      fake.getResult = _ok(
        NotifySettings.defaults(),
        updatedBy: 'cli:OldMachine',
        updatedAt: DateTime.utc(2026, 6, 1),
      );
      fake.updateResult = const NotifySettingsLoadError('nope');
      final c = _container(fake);
      final ctrl = c.read(notifySettingsControllerProvider.notifier);
      await ctrl.refresh();

      await ctrl.setAutoPushEnabled(true);

      final s = c.read(notifySettingsControllerProvider);
      expect(s.updatedBy, 'cli:OldMachine');
      expect(s.updatedAt, DateTime.utc(2026, 6, 1));
    });
  });

  group('minimal partial diffs per setter', () {
    late _FakeNotifyService fake;
    late NotifySettingsController ctrl;

    setUp(() async {
      fake = _FakeNotifyService();
      final c = _container(fake);
      ctrl = c.read(notifySettingsControllerProvider.notifier);
      await ctrl.refresh();
    });

    test('setAllowProtected sends only the leaf', () async {
      await ctrl.setAllowProtected(true);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'auto_push': <String, dynamic>{'allow_protected': true},
      });
    });

    test('setDefaultBranch sends the trimmed branch', () async {
      await ctrl.setDefaultBranch('  dev  ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'auto_push': <String, dynamic>{'default_branch': 'dev'},
      });
    });

    test('setDefaultBranch(null/blank) clears to JSON null', () async {
      await ctrl.setDefaultBranch('   ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'auto_push': <String, dynamic>{'default_branch': null},
      });
    });

    test('setCommitMessageMode sends the enum name', () async {
      await ctrl.setCommitMessageMode(CommitMessageMode.deterministic);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'commit_message': <String, dynamic>{'mode': 'deterministic'},
      });
    });

    test('setMinDurationSeconds clamps negatives to 0', () async {
      await ctrl.setMinDurationSeconds(-5);
      expect(fake.sentDiffs.last, <String, dynamic>{'min_duration_seconds': 0});
    });

    test('setKinds sends the full kinds block', () async {
      await ctrl.setKinds(const NotifyKindToggles(error: false));
      final diff = fake.sentDiffs.last;
      expect(diff.keys.single, 'kinds');
      expect((diff['kinds'] as Map)['error'], false);
      expect((diff['kinds'] as Map)['finished'], true);
    });

    test('setQuietHoursEnabled sends only the enabled leaf', () async {
      await ctrl.setQuietHoursEnabled(true);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'quiet_hours': <String, dynamic>{'enabled': true},
      });
    });

    test('setQuietHours sends the full window block', () async {
      await ctrl.setQuietHours(const QuietHours(
        enabled: true,
        start: '22:00',
        end: '06:00',
        tz: 'Europe/London',
      ));
      final diff = fake.sentDiffs.last;
      expect(diff.keys.single, 'quiet_hours');
      expect((diff['quiet_hours'] as Map)['start'], '22:00');
      expect((diff['quiet_hours'] as Map)['tz'], 'Europe/London');
    });

    // F6a — Desktop notifications + sound (GOCODE_NOTIFY_DESKTOP PRD §3):
    // both setters send ONLY their own leaf under the `desktop` block.
    test('setDesktopEnabled sends only the enabled leaf', () async {
      await ctrl.setDesktopEnabled(false);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'desktop': <String, dynamic>{'enabled': false},
      });
    });

    test('setDesktopSound sends only the sound leaf', () async {
      await ctrl.setDesktopSound(false);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'desktop': <String, dynamic>{'sound': false},
      });
    });
  });
}
