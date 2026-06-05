// T-C7b-2a — controller-level wiring test for [SystemPromptController].
//
// Proves the system-prompt controller now hydrates cache-first via
// [SettingsCacheRepository] so the read-only System-prompt screen paints its
// last-known value offline (the T-C7 "read-only Settings render offline" win).
// Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched prompt,
//                   and PERSISTS it for next launch,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN prompt
//     instead of an error (the offline win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// Uses an in-memory drift DB (no path_provider) + a fake [SettingsService], and
// overrides [appDatabaseProvider] / [settingsServiceProvider] / [cacheScopeProvider]
// so the real auth + network stack is never touched.
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';
import 'package:pockethands/features/settings/system_prompt/system_prompt_screen.dart';

const _scope = 'github:1';
const _key = 'system_prompt'; // == SettingsCacheKeys.systemPrompt

/// Returns whatever [_responder] yields on every `getSettings()` call, ignoring
/// the real network. Extends [SettingsService] (a dummy Dio satisfies the ctor)
/// so it is a drop-in override for [settingsServiceProvider].
class _FakeSettingsService extends SettingsService {
  _FakeSettingsService(this._responder) : super(dio: Dio());

  final GetSettingsResult Function() _responder;
  int getCalls = 0;

  @override
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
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

  // Builds a container wired to the in-memory DB + fake service. Keeps the
  // autoDispose controller alive for the duration of the test via a listener.
  (ProviderContainer, SystemPromptController) makeController(
    SettingsService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
    ]);
    addTearDown(container.dispose);
    final sub = container.listen(
      systemPromptControllerProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return (
      container,
      container.read(systemPromptControllerProvider.notifier),
    );
  }

  test('cold cache: fetches via the service, shows + persists the prompt',
      () async {
    final (container, controller) = makeController(
      _FakeSettingsService(
        () => const GetSettingsOk(UserSettings(globalSystemPrompt: 'be terse')),
      ),
    );

    await controller.refresh();

    final state = container.read(systemPromptControllerProvider);
    expect(state.savedValue, 'be terse');
    expect(state.loadError, isNull);
    expect(state.isLoading, isFalse);
    // The fresh value was persisted for the next cold/offline launch.
    expect(await db.settingsDao.getValue(_scope, _key), '"be terse"');
  });

  test('warm cache + OFFLINE service: paints the last-known prompt', () async {
    // Seed the cache the same way a prior online session would have.
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(scope: _scope, key: _key, value: 'cached prompt');

    // Relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) = makeController(
      _FakeSettingsService(() => const GetSettingsError('offline')),
    );

    await controller.refresh();

    final state = container.read(systemPromptControllerProvider);
    expect(state.savedValue, 'cached prompt'); // served from cache
    expect(state.loadError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeSettingsService(
        () => const GetSettingsOk(UserSettings(globalSystemPrompt: 'hi')),
      ),
      scope: null,
    );

    await controller.refresh();

    final state = container.read(systemPromptControllerProvider);
    expect(state.savedValue, 'hi');
    // A signed-out session must NEVER write to the account-scoped cache.
    expect(await db.settingsDao.getValue(_scope, _key), isNull);
  });

  test('cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeSettingsService(() => const GetSettingsError('offline')),
    );

    await controller.refresh();

    final state = container.read(systemPromptControllerProvider);
    expect(state.loadError, 'offline');
    expect(state.savedValue, ''); // nothing cached to fall back to
    expect(state.isLoading, isFalse);
  });
}
