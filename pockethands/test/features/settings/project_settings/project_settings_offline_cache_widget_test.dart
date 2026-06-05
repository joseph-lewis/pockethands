// T-C7b-3 — widget verification that a read-only Settings screen renders its
// last-known values OFFLINE from the cache.
//
// Mounts the real [ProjectSettingsScreen] in PER-PROJECT mode against:
//   - an in-memory drift DB pre-seeded (as a prior online session would have
//     written) with a non-default effective blob, and
//   - an OFFLINE [ProjectSettingsService] whose effective GET always errors.
// Asserts the screen paints the CACHED values (Create-PR selected, the override
// chip present) instead of the §3.1 defaults or an error — i.e. the offline
// read-only Settings surface "renders last-known values" (PRD §5 T-C7 DoD).
// There is NO write path offline; this test only verifies the read-only paint.
//
// Follows the drift+riverpod widget-test discipline (guardrail 2026-06-05
// 14:52): hydration is driven inside `tester.runAsync` so the in-memory drift
// query + the offline revalidate complete on the real event loop, and we pump
// explicit frames (never `pumpAndSettle`, which can't settle while the brief
// load spinner is on screen).
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_screen.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_service.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const _scope = 'github:1';
const _repoKey = 'acme/widgets';

/// Offline effective-GET: always errors, so the screen MUST fall back to cache.
class _OfflineProjectSettingsService extends ProjectSettingsService {
  _OfflineProjectSettingsService() : super(dio: Dio());

  @override
  Future<EffectiveSettingsLoad> getEffectiveSettings({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async =>
      const EffectiveSettingsLoadError('offline');
}

/// Canned profiles list so the T20 model-picker sheet builds without the wire.
class _FakeProfilesService extends ProfilesService {
  _FakeProfilesService() : super(dio: Dio());

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      const ListProfilesOk(
        profiles: <LlmProfile>[
          LlmProfile(name: 'opus', model: 'anthropic/claude-opus'),
        ],
        activeProfile: 'opus',
      );
}

void main() {
  testWidgets(
      'offline per-project Settings renders last-known cached values',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    // A non-default effective blob with git_publish.mode overridden — exactly
    // what a prior online session would have persisted.
    const cachedSettings = ProjectSettings(
      gitPublish: GitPublishSettings(mode: GitPublishMode.createPr),
    );
    final cache = SettingsCacheRepository(db);

    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      // Seed the cache the way an online session's writeBlob would have.
      await cache.writeBlob(
        scope: _scope,
        key: SettingsCacheKeys.project(_repoKey),
        value: <String, dynamic>{
          'settings': cachedSettings.toJson(),
          'overridden': const <String>['git_publish.mode'],
        },
      );

      await tester.pumpWidget(ProviderScope(
        overrides: <Override>[
          appDatabaseProvider.overrideWithValue(db),
          cacheScopeProvider.overrideWithValue(_scope),
          projectSettingsServiceProvider
              .overrideWithValue(_OfflineProjectSettingsService()),
          profilesServiceProvider.overrideWithValue(_FakeProfilesService()),
        ],
        child: const MaterialApp(
          home: ProjectSettingsScreen(repoKey: _repoKey, repoLabel: 'acme/widgets'),
        ),
      ));

      // Let the initState refresh() hydrate from the in-memory cache and run the
      // (offline, erroring) revalidate on the real event loop.
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    // Rebuild with the hydrated controller state.
    await tester.pump();
    await tester.pump();

    // The segmented control reflects the CACHED mode (Create PR), not the
    // §3.1 default (Merge & push) — proof the offline screen rendered the
    // last-known value rather than an error or the defaults.
    final segmented = tester.widget<SegmentedButton<GitPublishMode>>(
      find.byKey(const ValueKey('project-settings-publish-mode-segmented')),
    );
    expect(segmented.selected, <GitPublishMode>{GitPublishMode.createPr});

    // The override affordance for the cached overridden leaf is present.
    expect(
      find.byKey(const ValueKey('project-settings-chip-git_publish.mode')),
      findsOneWidget,
    );

    // No error surfaced — the offline GET error was swallowed in favour of cache.
    expect(find.textContaining('offline'), findsNothing);
  });
}
