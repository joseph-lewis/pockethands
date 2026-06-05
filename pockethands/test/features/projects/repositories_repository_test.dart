// T-C4 unit tests for [RepositoriesRepository] — the projects vertical cache
// slice (PRD §4.2 / §5 T-C4). Uses an in-memory drift database, so it's fast and
// hermetic (no path_provider). Proves the cache-first + revalidate behaviour AND
// the safety invariants: per-account isolation, never-wipe-on-empty-fetch, and
// the atomic replaceAll swap that keeps the offline project count exact.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repositories_repository.dart';
import 'package:pockethands/features/projects/repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';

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

  Future<GitRepositoriesResult> readAll(
    String? scope,
    Future<GitRepositoriesResult> Function() fetch, {
    bool cacheable = true,
  }) =>
      repo.read(
        scope: scope,
        fetch: fetch,
        cacheable: cacheable,
        replaceAll: true,
      );

  List<Repository> itemsOf(GitRepositoriesResult r) =>
      (r as GitRepositoriesOk).items;

  test('cold cache: awaits the network and persists the result', () async {
    final fetched = [_repo('acme/one'), _repo('acme/two')];
    final result =
        await readAll(accountA, () async => GitRepositoriesOk(fetched));

    expect(itemsOf(result).map((r) => r.fullName), ['acme/one', 'acme/two']);

    // The fetch is now cached for the account.
    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName), ['acme/one', 'acme/two']);
  });

  test('warm cache: serves cache instantly without awaiting the network',
      () async {
    // Seed via a first online read.
    await readAll(accountA, () async => GitRepositoriesOk([_repo('acme/one')]));

    // Second read while OFFLINE: searchAllLinkedProviders returns [] when there
    // is no connectivity. The cached row must still be served.
    final result = await readAll(accountA, () async => const GitRepositoriesOk([]));
    expect(itemsOf(result).map((r) => r.fullName), ['acme/one']);
  });

  test('an empty/offline fetch never wipes a good cache', () async {
    await readAll(
      accountA,
      () async => GitRepositoriesOk([_repo('acme/one'), _repo('acme/two')]),
    );

    // Background revalidate returns empty (offline) — must NOT clear the cache.
    await readAll(accountA, () async => const GitRepositoriesOk([]));
    // Give the fire-and-forget background revalidate a turn to (not) run.
    await Future<void>.delayed(const Duration(milliseconds: 10));

    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName), ['acme/one', 'acme/two']);
  });

  test('replaceAll swaps the whole set so the count stays exact', () async {
    await readAll(
      accountA,
      () async => GitRepositoriesOk([_repo('acme/one'), _repo('acme/two')]),
    );

    // A fresh online fetch where one repo was deleted server-side and a new one
    // appeared. The cache must mirror EXACTLY the new set (no stale 'acme/two').
    final result = await readAll(
      accountA,
      () async => GitRepositoriesOk([_repo('acme/one'), _repo('acme/three')]),
    );
    // Warm path returns the (old) cache instantly; the background revalidate
    // rewrites the cache. Wait for it to land.
    expect(itemsOf(result).length, 2);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName).toSet(), {'acme/one', 'acme/three'});
    expect(cached, hasLength(2));
  });

  test('per-account isolation: account B never sees account A rows', () async {
    await readAll(accountA, () async => GitRepositoriesOk([_repo('acme/a')]));
    await readAll(accountB, () async => GitRepositoriesOk([_repo('acme/b')]));

    final aResult = await readAll(accountA, () async => const GitRepositoriesOk([]));
    final bResult = await readAll(accountB, () async => const GitRepositoriesOk([]));

    expect(itemsOf(aResult).map((r) => r.fullName), ['acme/a']);
    expect(itemsOf(bResult).map((r) => r.fullName), ['acme/b']);
  });

  test('null scope (signed out) is pure passthrough — nothing cached', () async {
    final result =
        await readAll(null, () async => GitRepositoriesOk([_repo('acme/one')]));
    expect(itemsOf(result).map((r) => r.fullName), ['acme/one']);

    // Nothing was written under any account (an unscoped write would leak).
    final a = await db.repositoriesDao.getForAccount(accountA);
    expect(a, isEmpty);
  });

  test('non-cacheable (live search query) bypasses the cache', () async {
    // Seed the canonical cache.
    await readAll(accountA, () async => GitRepositoriesOk([_repo('acme/one')]));

    // A search read (cacheable: false) returns ONLY the network result and does
    // not touch the cached set.
    final result = await repo.read(
      scope: accountA,
      fetch: () async => GitRepositoriesOk([_repo('acme/search-hit')]),
      cacheable: false,
      replaceAll: true,
    );
    expect(itemsOf(result).map((r) => r.fullName), ['acme/search-hit']);

    final cached = await db.repositoriesDao.getForAccount(accountA);
    expect(cached.map((r) => r.fullName), ['acme/one']); // unchanged
  });

  test('typed failure on a cold cache is surfaced (sign-in / reconnect states)',
      () async {
    final result = await repo.read(
      scope: accountA,
      fetch: () async => const GitRepositoriesUnauthorized(),
      cacheable: true,
      replaceAll: false,
      providerFilter: 'github',
    );
    expect(result, isA<GitRepositoriesUnauthorized>());
  });

  test('rawJson round-trips forward-compat fields through the cache', () async {
    // A repo decoded from a server payload carrying an unmodeled field.
    final fromServer = Repository.fromJson(<String, dynamic>{
      'full_name': 'acme/forward',
      'git_provider': 'gitlab',
      'is_private': true,
      'description': 'hi',
      'stars': 42, // unmodeled — must survive the cache round-trip
    })!;
    await readAll(accountA, () async => GitRepositoriesOk([fromServer]));

    final back = await readAll(accountA, () async => const GitRepositoriesOk([]));
    final r = itemsOf(back).single;
    expect(r.fullName, 'acme/forward');
    expect(r.gitProvider, 'gitlab');
    expect(r.isPrivate, isTrue);
    expect(r.raw?['stars'], 42);
  });
}
