// T-C7b-2b — controller-level wiring test for [RulesListController].
//
// Proves the global-rules controller now hydrates cache-first via
// [SettingsCacheRepository] so the read-only Rules screen paints its
// last-known list offline (the T-C7 "read-only Settings render offline" win).
// Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched rules,
//                   and PERSISTS them for next launch,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN rules
//     instead of an error (the offline win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// Uses an in-memory drift DB (no path_provider) + a fake [UserSkillsService],
// and overrides [appDatabaseProvider] / [userSkillsServiceProvider] /
// [cacheScopeProvider] so the real auth + network stack is never touched.
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/rules/rules_global_screen.dart';
import 'package:pockethands/features/settings/rules/user_skills_service.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const _scope = 'github:1';
const _key = 'rules_global'; // == SettingsCacheKeys.rulesGlobal

/// Returns whatever [_responder] yields on every `list()` call, ignoring the
/// real network. Extends [UserSkillsService] (a dummy Dio satisfies the ctor)
/// so it is a drop-in override for [userSkillsServiceProvider].
class _FakeUserSkillsService extends UserSkillsService {
  _FakeUserSkillsService(this._responder) : super(dio: Dio());

  final ListUserSkillsResult Function() _responder;
  int listCalls = 0;

  @override
  Future<ListUserSkillsResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    listCalls++;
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
  (ProviderContainer, RulesListController) makeController(
    UserSkillsService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      userSkillsServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
    ]);
    addTearDown(container.dispose);
    final sub = container.listen(
      rulesListControllerProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return (
      container,
      container.read(rulesListControllerProvider.notifier),
    );
  }

  ListUserSkillsOk ok(List<UserSkill> skills) =>
      ListUserSkillsOk(List<UserSkill>.unmodifiable(skills));

  const rule = UserSkill(
    name: 'flutter',
    content: '---\ntriggers: [dart]\n---\nPrefer composition.',
    triggers: ['dart'],
  );

  test('cold cache: fetches via the service, shows + persists the rules',
      () async {
    final (container, controller) = makeController(
      _FakeUserSkillsService(() => ok(const [rule])),
    );

    await controller.refresh();

    final state = container.read(rulesListControllerProvider);
    expect(state.skills.map((s) => s.name), ['flutter']);
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
    // The fresh list was persisted for the next cold/offline launch.
    final cached = await db.settingsDao.getValue(_scope, _key);
    expect(cached, isNotNull);
    expect(cached, contains('flutter'));
  });

  test('warm cache + OFFLINE service: paints the last-known rules', () async {
    // Seed the cache the same way a prior online session would have.
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(
      scope: _scope,
      key: _key,
      value: [rule.toJson()],
    );

    // Relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) = makeController(
      _FakeUserSkillsService(() => const ListUserSkillsError('offline')),
    );

    await controller.refresh();

    final state = container.read(rulesListControllerProvider);
    expect(state.skills.map((s) => s.name), ['flutter']); // served from cache
    expect(state.skills.single.triggers, ['dart']); // round-tripped losslessly
    expect(state.lastError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeUserSkillsService(() => ok(const [rule])),
      scope: null,
    );

    await controller.refresh();

    final state = container.read(rulesListControllerProvider);
    expect(state.skills.map((s) => s.name), ['flutter']);
    // A signed-out session must NEVER write to the account-scoped cache.
    expect(await db.settingsDao.getValue(_scope, _key), isNull);
  });

  test(
      'cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeUserSkillsService(() => const ListUserSkillsError('offline')),
    );

    await controller.refresh();

    final state = container.read(rulesListControllerProvider);
    expect(state.lastError, 'offline');
    expect(state.skills, isEmpty); // nothing cached to fall back to
    expect(state.isLoading, isFalse);
  });
}
