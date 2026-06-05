// T-C4 widget test: the projects offline-cache vertical slice end-to-end through
// the real `gitRepositoriesAllProvidersSearchProvider` (PRD §5 T-C4 "Verify").
//
//   1. FIRST launch (empty cache) shows a spinner → then the data.
//   2. SECOND launch with the network OFFLINE (the fan-out returns `[]`) still
//      renders the cached projects + the correct COUNT — this is the
//      Home-greeting "N projects" path working offline.
//
// We drive the actual provider with an in-memory drift DB (shared across the two
// "launches") and a fake service, so no path_provider / network is involved.
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';

/// Forces the connectivity tri-state to ONLINE so the provider takes the
/// network path (then falls back to cache when the fan-out returns `[]`). The
/// real plugin's platform channel is unavailable under flutter_test and would
/// surface a `MissingPluginException` as an unexpected test failure; overriding
/// the source keeps the channel untouched (matches home_greeting_count_test).
class _OnlineConnectivitySource implements ConnectivitySource {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream<List<ConnectivityResult>>.empty();
}

/// Fake transport: returns [repos] from the fan-out, or `[]` to simulate the
/// fully-offline result that `searchAllLinkedProviders` yields with no network.
class _FakeService extends GitRepositoriesService {
  _FakeService() : super(dio: Dio());

  List<Repository> repos = const [];
  bool offline = false;

  @override
  Future<List<Repository>> searchAllLinkedProviders({
    required String baseUrl,
    required List<String> providers,
    required String query,
    CancelToken? cancelToken,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    return offline ? const <Repository>[] : repos;
  }
}

/// Minimal consumer: spinner while loading, else "`<count>` projects".
class _ProjectsCount extends ConsumerWidget {
  const _ProjectsCount();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      gitRepositoriesAllProvidersSearchProvider(
        const GitRepositoriesAllProvidersQuery(
          baseUrl: 'https://example.test',
          providers: ['github'],
        ),
      ),
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: async.when(
            loading: () => const CircularProgressIndicator(),
            error: (e, _) => Text('error: $e'),
            data: (r) {
              final n = r is GitRepositoriesOk ? r.items.length : 0;
              return Text('$n projects');
            },
          ),
        ),
      ),
    );
  }
}

void main() {
  late AppDatabase db;
  late _FakeService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    service = _FakeService();
  });

  tearDown(() async {
    await db.close();
  });

  Widget harness() => ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cacheScopeProvider.overrideWithValue('github:111'),
          gitRepositoriesServiceProvider.overrideWithValue(service),
          connectivitySourceProvider
              .overrideWithValue(_OnlineConnectivitySource()),
        ],
        child: const _ProjectsCount(),
      );

  testWidgets('first launch shows spinner then data; offline relaunch shows '
      'cached count', (tester) async {
    service.repos = [
      Repository(fullName: 'acme/one'),
      Repository(fullName: 'acme/two'),
      Repository(fullName: 'acme/three'),
    ];

    // The whole flow runs inside `runAsync` so the REAL async work — the drift
    // (background-isolate) cache reads/writes and the fake service's delayed
    // futures — actually completes. A plain widget test runs in a fake-async
    // zone where those real timers/isolate replies never fire, and the
    // `CircularProgressIndicator`'s perpetual animation means `pumpAndSettle`
    // would spin forever (the SIGTERM hang). We therefore pump discrete frames
    // and let real `Future.delayed`s flush the network + cache between them.
    await tester.runAsync(() async {
      // FIRST LAUNCH — empty cache → spinner first.
      await tester.pumpWidget(harness());
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('3 projects'), findsNothing);

      // …then the fetched data lands (network stub resolves, cache is written).
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('3 projects'), findsOneWidget);

      // The fetch is now cached.
      final cached = await db.repositoriesDao.getForAccount('github:111');
      expect(cached, hasLength(3));

      // Tear the first scope down so the relaunch re-runs the provider from a
      // cold in-memory state and is forced to hydrate from the drift cache.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      // SECOND LAUNCH — network OFFLINE (fan-out returns []). A fresh
      // ProviderScope over the SAME db must serve the cached projects + count.
      service.offline = true;
      await tester.pumpWidget(harness());
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('3 projects'), findsOneWidget);
    });
  });
}
