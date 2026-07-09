// T-C7b-1 — controller-level wiring test for [ProfilesListController].
//
// T-C7a unit-tested [ProfilesRepository] in isolation; this test proves the
// CONTROLLER now reads THROUGH that repository so the LLM-profiles list hydrates
// cache-first. The behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network and shows the fetched list,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN profiles
//     instead of an error (the T-C7 "read-only Settings render offline" win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed error still surfaces (no regression).
//
// Uses an in-memory drift DB (no path_provider) + a fake [ProfilesService], and
// overrides [appDatabaseProvider] / [profilesServiceProvider] / [cacheScopeProvider]
// so the real auth + network stack is never touched.
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/conversations/profiles_repository.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_profiles_screen.dart';

const _scope = 'github:1';

/// Forces the connectivity tri-state to ONLINE so `ConnectivityController`
/// never touches the real `connectivity_plus` platform channel — that channel
/// is unavailable under `flutter_test` and throws
/// `Binding has not yet been initialized` when the controller's `build()`
/// wires up `EventChannel.receiveBroadcastStream` (matches the pattern in
/// `projects_offline_cache_widget_test.dart` / `home_greeting_count_test.dart`).
class _OnlineConnectivitySource implements ConnectivitySource {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream<List<ConnectivityResult>>.empty();
}

/// Returns whatever [_responder] yields on every `list()` call, ignoring the
/// real network. Extends [ProfilesService] (a dummy Dio satisfies the ctor) so
/// it is a drop-in override for [profilesServiceProvider].
class _FakeProfilesService extends ProfilesService {
  _FakeProfilesService(this._responder) : super(dio: Dio());

  final ListProfilesResult Function() _responder;
  int listCalls = 0;

  @override
  Future<ListProfilesResult> list({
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
  (ProviderContainer, ProfilesListController) makeController(
    ProfilesService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      profilesServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
      connectivitySourceProvider.overrideWithValue(_OnlineConnectivitySource()),
    ]);
    addTearDown(container.dispose);
    final sub = container.listen(
      profilesListControllerProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return (container, container.read(profilesListControllerProvider.notifier));
  }

  test('cold cache: controller fetches via the service and shows the list',
      () async {
    final (container, controller) = makeController(
      _FakeProfilesService(() => const ListProfilesOk(
            profiles: [LlmProfile(name: 'opus'), LlmProfile(name: 'haiku')],
            activeProfile: 'opus',
          )),
    );

    await controller.refresh();

    final state = container.read(profilesListControllerProvider);
    expect(state.profiles.map((p) => p.name), ['opus', 'haiku']);
    expect(state.activeProfile, 'opus');
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
  });

  test('warm cache + OFFLINE service: paints the last-known profiles', () async {
    // Seed the cache the same way a prior online session would have.
    final repo = ProfilesRepository(db);
    await repo.read(
      scope: _scope,
      fetch: () async => const ListProfilesOk(
        profiles: [LlmProfile(name: 'opus')],
        activeProfile: 'opus',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Now relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) =
        makeController(_FakeProfilesService(() => const ListProfilesError('offline')));

    await controller.refresh();

    final state = container.read(profilesListControllerProvider);
    expect(state.profiles.single.name, 'opus'); // served from cache
    expect(state.activeProfile, 'opus');
    expect(state.lastError, isNull); // the offline error never reaches the UI
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeProfilesService(() => const ListProfilesOk(
            profiles: [LlmProfile(name: 'opus')],
          )),
      scope: null,
    );

    await controller.refresh();

    final state = container.read(profilesListControllerProvider);
    expect(state.profiles.single.name, 'opus');
    // A signed-out session must NEVER write to the (account-scoped) cache.
    final cached = await db.profilesDao.getForAccount(_scope);
    expect(cached, isEmpty);
  });

  test('cold cache + offline: the typed error still surfaces (no regression)',
      () async {
    final (container, controller) =
        makeController(_FakeProfilesService(() => const ListProfilesError('offline')));

    await controller.refresh();

    final state = container.read(profilesListControllerProvider);
    expect(state.profiles, isEmpty);
    expect(state.lastError, 'offline');
    expect(state.isLoading, isFalse);
  });
}
