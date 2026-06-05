// T-C7b-2d — controller-level wiring test for [ProjectSettingsController] in
// the GLOBAL scope.
//
// Proves the global project-settings controller now hydrates cache-first via
// [SettingsCacheRepository] so the read-only Settings surface paints its
// last-known global defaults blob offline (the T-C7 "read-only Settings render
// offline" win). Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched blob,
//                   and PERSISTS it for next launch,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN blob
//     instead of an error (the offline win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// The per-project scope is out of scope here (T-C7b-3). Uses an in-memory drift
// DB (no path_provider) + a fake [ProjectSettingsService], and overrides
// [appDatabaseProvider] / [projectSettingsServiceProvider] / [cacheScopeProvider]
// so the real auth + network stack is never touched.
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_controller.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_service.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const _scope = 'github:1';
const _key = 'global_project_settings'; // == SettingsCacheKeys.globalProjectSettings

/// Returns whatever [_responder] yields on every `getGlobalSettings()` call,
/// ignoring the real network. Extends [ProjectSettingsService] (a dummy Dio
/// satisfies the ctor) so it is a drop-in override for
/// [projectSettingsServiceProvider]. Only the global read is exercised here.
class _FakeProjectSettingsService extends ProjectSettingsService {
  _FakeProjectSettingsService(this._responder) : super(dio: Dio());

  final GlobalSettingsLoad Function() _responder;
  int getGlobalCalls = 0;

  @override
  Future<GlobalSettingsLoad> getGlobalSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    getGlobalCalls++;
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

  // Builds a container wired to the in-memory DB + fake service. The
  // controller does NOT auto-refresh on construction, so each test drives
  // `refresh()` explicitly.
  (ProviderContainer, ProjectSettingsController) makeController(
    ProjectSettingsService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      projectSettingsServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
    ]);
    addTearDown(container.dispose);
    return (
      container,
      container.read(projectSettingsControllerProvider.notifier),
    );
  }

  // A non-default blob so assertions distinguish "served from cache/network"
  // from "still showing the §3.1 defaults".
  const settings = ProjectSettings(
    gitPublish: GitPublishSettings(
      mode: GitPublishMode.createPr,
      autoOnFinish: true,
    ),
    push: PushSettings(chatReply: false),
  );

  GlobalSettingsLoadOk ok() => GlobalSettingsLoadOk(
        GlobalProjectSettings(settings: settings, updatedBy: 'app'),
      );

  test('cold cache: fetches via the service, shows + persists the blob',
      () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(ok),
    );

    await controller.refresh();

    final state = container.read(projectSettingsControllerProvider);
    expect(state.scope, ProjectSettingsScope.global);
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    expect(state.settings.gitPublish.autoOnFinish, isTrue);
    expect(state.settings.push.chatReply, isFalse);
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
    // The fresh blob was persisted for the next cold/offline launch.
    final cached = await db.settingsDao.getValue(_scope, _key);
    expect(cached, isNotNull);
    expect(cached, contains('create_pr'));
  });

  test('warm cache + OFFLINE service: paints the last-known blob', () async {
    // Seed the cache the same way a prior online session would have.
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(
      scope: _scope,
      key: _key,
      value: settings.toJson(),
    );

    // Relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) = makeController(
      _FakeProjectSettingsService(
          () => const GlobalSettingsLoadError('offline')),
    );

    await controller.refresh();

    final state = container.read(projectSettingsControllerProvider);
    // Served from cache — round-tripped losslessly.
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    expect(state.settings.gitPublish.autoOnFinish, isTrue);
    expect(state.settings.push.chatReply, isFalse);
    expect(state.lastError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(ok),
      scope: null,
    );

    await controller.refresh();

    final state = container.read(projectSettingsControllerProvider);
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    // A signed-out session must NEVER write to the account-scoped cache.
    expect(await db.settingsDao.getValue(_scope, _key), isNull);
  });

  test(
      'cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(
          () => const GlobalSettingsLoadError('offline')),
    );

    await controller.refresh();

    final state = container.read(projectSettingsControllerProvider);
    expect(state.lastError, 'offline');
    // Nothing cached to fall back to → still the §3.1 defaults.
    expect(state.settings.gitPublish.mode, GitPublishMode.mergePush);
    expect(state.isLoading, isFalse);
  });
}
