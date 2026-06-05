// T-C8c unit tests for [RepositoriesRepository] — the CONFIRMED-offline skip
// path (PRD §5 T-C8: "When offline, repositories serve cache-only — skip the
// network fetch entirely"). When `isOffline: true` the repository must NEVER
// invoke the `fetch` callback: a warm cache is served instantly with no
// background revalidate; a cold cache returns an empty result rather than
// awaiting a doomed network call. `isOffline: false` (the default) must keep the
// existing network-first behaviour intact. Uses an in-memory drift DB — fast and
// hermetic, no path_provider. Mirrors repositories_repository_test.dart.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repositories_repository.dart';
import 'package:pockethands/features/projects/repository.dart';

const accountA = 'github:111';

Repository _repo(String fullName, {String provider = 'github'}) =>
    Repository(fullName: fullName, gitProvider: provider);

void main() {
  late AppDatabase db;
  late RepositoriesRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = RepositoriesRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  List<Repository> itemsOf(GitRepositoriesResult r) =>
      (r as GitRepositoriesOk).items;

  test(
      'offline + warm cache: serves cache WITHOUT calling fetch (no revalidate)',
      () async {
    // Seed the cache via a normal online read.
    await repo.read(
      scope: accountA,
      fetch: () async => GitRepositoriesOk([_repo('acme/one')]),
      replaceAll: true,
    );

    var fetchCalls = 0;
    final result = await repo.read(
      scope: accountA,
      fetch: () async {
        fetchCalls++;
        return GitRepositoriesOk([_repo('acme/updated')]);
      },
      replaceAll: true,
      isOffline: true,
    );

    expect(itemsOf(result).map((r) => r.fullName), ['acme/one']);
    // Give any (erroneously scheduled) fire-and-forget revalidate a turn.
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(fetchCalls, 0, reason: 'offline must skip the network entirely');

    // Cache is untouched — the offline revalidate never ran.
    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName), ['acme/one']);
  });

  test('offline + cold cache: returns an empty result WITHOUT calling fetch',
      () async {
    var fetchCalls = 0;
    final result = await repo.read(
      scope: accountA,
      fetch: () async {
        fetchCalls++;
        return GitRepositoriesOk([_repo('acme/one')]);
      },
      replaceAll: true,
      isOffline: true,
    );

    expect(itemsOf(result), isEmpty);
    expect(fetchCalls, 0, reason: 'cold + offline must not hit the network');

    // Nothing was persisted (no network result to persist).
    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached, isEmpty);
  });

  test('online (default) + warm cache: still revalidates via fetch', () async {
    await repo.read(
      scope: accountA,
      fetch: () async => GitRepositoriesOk([_repo('acme/one')]),
      replaceAll: true,
    );

    var fetchCalls = 0;
    await repo.read(
      scope: accountA,
      fetch: () async {
        fetchCalls++;
        return GitRepositoriesOk([_repo('acme/one'), _repo('acme/two')]);
      },
      replaceAll: true,
      // isOffline defaults to false → network-first behaviour preserved.
    );

    // Background revalidate runs and rewrites the cache.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fetchCalls, 1, reason: 'online warm cache must revalidate');
    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName).toSet(), {'acme/one', 'acme/two'});
  });
}
