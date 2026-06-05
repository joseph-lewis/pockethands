// T-C7b-3 — controller-level wiring test for [NotifySettingsController].
//
// Proves the Notify-settings controller now hydrates cache-first via
// [SettingsCacheRepository] so the read-only Notify surface paints its
// last-known blob offline (the T-C7 "read-only Settings render offline" win),
// keyed per scope (`notify:<repo>` for the per-project merged view,
// `notify:global` for the global screen). Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched blob,
//                   and PERSISTS it under the scope-correct key,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN blob
//     instead of an error (the offline win),
//   - global scope → writes/reads under the `notify:global` key,
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// Uses an in-memory drift DB (no path_provider) + a fake [NotifySettingsService],
// overriding [appDatabaseProvider] / [notifySettingsServiceProvider] /
// [cacheScopeProvider] so the real auth + network stack is never touched.
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_controller.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const _scope = 'github:1';
const _repoKey = 'acme/widgets';
const _projectKey = 'notify:acme/widgets'; // SettingsCacheKeys.notify(_repoKey)
const _globalKey = 'notify:global'; // SettingsCacheKeys.notify('global')

/// Returns whatever [_responder] yields on every `getSettings()` call, ignoring
/// the real network. Extends [NotifySettingsService] (a dummy Dio satisfies the
/// ctor) so it is a drop-in override for [notifySettingsServiceProvider].
class _FakeNotifySettingsService extends NotifySettingsService {
  _FakeNotifySettingsService(this._responder) : super(dio: Dio());

  final NotifySettingsLoad Function() _responder;
  int getCalls = 0;

  @override
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async {
    getCalls++;
    return _responder();
  }
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  (ProviderContainer, NotifySettingsController) makeController(
    NotifySettingsService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      notifySettingsServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
    ]);
    addTearDown(container.dispose);
    return (
      container,
      container.read(notifySettingsControllerProvider.notifier),
    );
  }

  // A non-default blob so assertions distinguish "served from cache/network"
  // from "still showing the §3.4 defaults" (auto-push OFF, min-duration 0).
  const settings = NotifySettings(
    minDurationSeconds: 42,
    autoPush: AutoPushSettings(enabled: true, allowProtected: true),
  );

  NotifySettingsLoadOk ok() => NotifySettingsLoadOk(
        const NotifySettingsResult(settings: settings, updatedBy: 'app'),
      );

  test('cold cache (per-project): fetches, shows + persists under notify:<repo>',
      () async {
    final (container, controller) = makeController(
      _FakeNotifySettingsService(ok),
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(notifySettingsControllerProvider);
    expect(state.settings.minDurationSeconds, 42);
    expect(state.settings.autoPush.enabled, isTrue);
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
    // Persisted under the per-project key (NOT the global key).
    final cached = await db.settingsDao.getValue(_scope, _projectKey);
    expect(cached, isNotNull);
    expect(cached, contains('"min_duration_seconds":42'));
    expect(await db.settingsDao.getValue(_scope, _globalKey), isNull);
  });

  test('warm cache (per-project) + OFFLINE service: paints the last-known blob',
      () async {
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(
      scope: _scope,
      key: _projectKey,
      value: settings.toJson(),
    );

    final (container, controller) = makeController(
      _FakeNotifySettingsService(
          () => const NotifySettingsLoadError('offline')),
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(notifySettingsControllerProvider);
    expect(state.settings.minDurationSeconds, 42);
    expect(state.settings.autoPush.enabled, isTrue);
    expect(state.settings.autoPush.allowProtected, isTrue);
    expect(state.lastError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('global scope: persists + reads under the notify:global key', () async {
    // Cold global fetch persists under notify:global.
    final (container1, controller1) = makeController(
      _FakeNotifySettingsService(ok),
    );
    await controller1.refresh(); // no repoKey → global
    expect(await db.settingsDao.getValue(_scope, _globalKey), isNotNull);
    container1.dispose();

    // A fresh OFFLINE global launch paints the cached global blob.
    final (container2, controller2) = makeController(
      _FakeNotifySettingsService(
          () => const NotifySettingsLoadError('offline')),
    );
    await controller2.refresh();
    final state = container2.read(notifySettingsControllerProvider);
    expect(state.settings.minDurationSeconds, 42);
    expect(state.settings.autoPush.enabled, isTrue);
    expect(state.lastError, isNull);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeNotifySettingsService(ok),
      scope: null,
    );

    await controller.refresh(repoKey: _repoKey);

    final state = container.read(notifySettingsControllerProvider);
    expect(state.settings.minDurationSeconds, 42);
    expect(await db.settingsDao.getValue(_scope, _projectKey), isNull);
  });

  test(
      'cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeNotifySettingsService(
          () => const NotifySettingsLoadError('offline')),
    );

    await controller.refresh(repoKey: _repoKey);

    final state = container.read(notifySettingsControllerProvider);
    expect(state.lastError, 'offline');
    // Nothing cached to fall back to → still the §3.4 defaults.
    expect(state.settings.minDurationSeconds, 0);
    expect(state.settings.autoPush.enabled, isFalse);
    expect(state.isLoading, isFalse);
  });
}
