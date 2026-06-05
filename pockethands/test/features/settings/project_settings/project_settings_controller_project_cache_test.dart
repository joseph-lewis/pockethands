// T-C7b-3 — controller-level wiring test for [ProjectSettingsController] in the
// PER-PROJECT scope.
//
// Proves the per-project project-settings controller now hydrates cache-first
// via [SettingsCacheRepository] so the read-only Settings surface paints its
// last-known EFFECTIVE (merged `global ← override`) blob — and the overridden
// leaf-path set — offline (the T-C7 "read-only Settings render offline" win).
// Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched effective
//                   blob + overridden set, and PERSISTS them for next launch,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN blob +
//     overridden set instead of an error (the offline win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// The GLOBAL scope is covered by project_settings_controller_global_cache_test.
// Uses an in-memory drift DB (no path_provider) + a fake [ProjectSettingsService],
// and overrides [appDatabaseProvider] / [projectSettingsServiceProvider] /
// [cacheScopeProvider] so the real auth + network stack is never touched.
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
const _repoKey = 'acme/widgets';
const _key = 'project:acme/widgets'; // == SettingsCacheKeys.project(_repoKey)

/// Returns whatever [_responder] yields on every `getEffectiveSettings()` call,
/// ignoring the real network. Extends [ProjectSettingsService] (a dummy Dio
/// satisfies the ctor) so it is a drop-in override for
/// [projectSettingsServiceProvider]. Only the effective read is exercised here.
class _FakeProjectSettingsService extends ProjectSettingsService {
  _FakeProjectSettingsService(this._responder) : super(dio: Dio());

  final EffectiveSettingsLoad Function() _responder;
  int getEffectiveCalls = 0;

  @override
  Future<EffectiveSettingsLoad> getEffectiveSettings({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async {
    getEffectiveCalls++;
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

  // Builds a container wired to the in-memory DB + fake service. The controller
  // does NOT auto-refresh on construction, so each test drives
  // `refresh(repoKey: …)` explicitly to enter the per-project scope.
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

  // A non-default effective blob so assertions distinguish "served from
  // cache/network" from "still showing the §3.1 defaults". `git_publish.mode`
  // is overridden at the repo scope.
  const settings = ProjectSettings(
    gitPublish: GitPublishSettings(
      mode: GitPublishMode.createPr,
      autoOnFinish: true,
    ),
    push: PushSettings(chatReply: false),
  );
  const overridden = <String>{'git_publish.mode', 'git_publish.auto_on_finish'};

  EffectiveSettingsLoadOk ok() => EffectiveSettingsLoadOk(
        const EffectiveProjectSettings(
          settings: settings,
          overridden: overridden,
          repoKey: _repoKey,
          updatedBy: 'app',
        ),
      );

  test(
      'cold cache: fetches via the service, shows + persists the effective blob',
      () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(ok),
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(projectSettingsControllerProvider);
    expect(state.scope, ProjectSettingsScope.project);
    expect(state.repoKey, _repoKey);
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    expect(state.settings.gitPublish.autoOnFinish, isTrue);
    expect(state.isOverridden('git_publish.mode'), isTrue);
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
    // The fresh effective blob (settings + overridden) was persisted.
    final cached = await db.settingsDao.getValue(_scope, _key);
    expect(cached, isNotNull);
    expect(cached, contains('create_pr'));
    expect(cached, contains('git_publish.mode'));
  });

  test('warm cache + OFFLINE service: paints the last-known effective blob',
      () async {
    // Seed the cache the same way a prior online session's write would have.
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(
      scope: _scope,
      key: _key,
      value: <String, dynamic>{
        'settings': settings.toJson(),
        'overridden': overridden.toList(),
      },
    );

    // Relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) = makeController(
      _FakeProjectSettingsService(
          () => const EffectiveSettingsLoadError('offline')),
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(projectSettingsControllerProvider);
    // Served from cache — settings + overridden round-tripped losslessly.
    expect(state.scope, ProjectSettingsScope.project);
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    expect(state.settings.gitPublish.autoOnFinish, isTrue);
    expect(state.settings.push.chatReply, isFalse);
    expect(state.isOverridden('git_publish.mode'), isTrue);
    expect(state.isOverridden('git_publish.auto_on_finish'), isTrue);
    expect(state.lastError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(ok),
      scope: null,
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(projectSettingsControllerProvider);
    expect(state.settings.gitPublish.mode, GitPublishMode.createPr);
    expect(state.isOverridden('git_publish.mode'), isTrue);
    // A signed-out session must NEVER write to the account-scoped cache.
    expect(await db.settingsDao.getValue(_scope, _key), isNull);
  });

  test(
      'cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeProjectSettingsService(
          () => const EffectiveSettingsLoadError('offline')),
    );

    await controller.refresh(repoKey: _repoKey, repoLabel: 'acme/widgets');

    final state = container.read(projectSettingsControllerProvider);
    expect(state.lastError, 'offline');
    // Nothing cached to fall back to → still the §3.1 defaults, no overrides.
    expect(state.settings.gitPublish.mode, GitPublishMode.mergePush);
    expect(state.overridden, isEmpty);
    expect(state.isLoading, isFalse);
  });
}
