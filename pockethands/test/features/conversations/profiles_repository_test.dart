// T-C7a unit tests for [ProfilesRepository] — the LLM-profiles vertical cache
// slice (PRD §4.1 / §5 T-C7). Uses an in-memory drift database, so it's fast and
// hermetic (no path_provider). Proves the cache-first + background revalidate
// behaviour AND the safety invariants: per-account isolation,
// never-wipe-on-empty-fetch, active-profile persistence, null-scope passthrough,
// and lossless rawJson round-trip of forward-compat fields.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/profiles_repository.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';

const accountA = 'github:111';
const accountB = 'github:222';

LlmProfile _profile(String name, {String? model}) =>
    LlmProfile(name: name, model: model);

void main() {
  late AppDatabase db;
  late ProfilesRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProfilesRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<ListProfilesResult> read(
    String? scope,
    Future<ListProfilesResult> Function() fetch,
  ) =>
      repo.read(scope: scope, fetch: fetch);

  List<LlmProfile> profilesOf(ListProfilesResult r) =>
      (r as ListProfilesOk).profiles;

  test('cold cache: awaits the network and persists the result', () async {
    final result = await read(
      accountA,
      () async => ListProfilesOk(
        profiles: [_profile('opus'), _profile('haiku')],
        activeProfile: 'opus',
      ),
    );
    expect(profilesOf(result).map((p) => p.name), ['opus', 'haiku']);

    final cached = await db.profilesDao.getForAccount(accountA);
    expect(cached.map((p) => p.name).toSet(), {'opus', 'haiku'});
    expect(await db.profilesDao.getActiveProfile(accountA), 'opus');
  });

  test('warm cache: serves cache instantly when the network is offline',
      () async {
    await read(
      accountA,
      () async => const ListProfilesOk(
        profiles: [LlmProfile(name: 'opus')],
        activeProfile: 'opus',
      ),
    );

    // Second read while OFFLINE (typed error) must still serve cached profiles
    // AND the cached active-profile name.
    final result = await read(
      accountA,
      () async => const ListProfilesError('offline'),
    );
    expect(result, isA<ListProfilesOk>());
    expect(profilesOf(result).single.name, 'opus');
    expect((result as ListProfilesOk).activeProfile, 'opus');
  });

  test('offline launch: an unauthorized fetch never reaches the UI when warm',
      () async {
    await read(
      accountA,
      () async => const ListProfilesOk(profiles: [LlmProfile(name: 'opus')]),
    );

    final result = await read(
      accountA,
      () async => const ListProfilesUnauthorized(),
    );
    expect(result, isA<ListProfilesOk>());
    expect(profilesOf(result).single.name, 'opus');
  });

  test('an empty/offline fetch never wipes a good cache', () async {
    await read(
      accountA,
      () async =>
          const ListProfilesOk(profiles: [LlmProfile(name: 'opus')]),
    );

    // Background revalidate returns empty (offline) — must NOT clear the cache.
    await read(accountA, () async => const ListProfilesOk(profiles: []));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cached = await db.profilesDao.getForAccount(accountA);
    expect(cached.map((p) => p.name).toSet(), {'opus'});
  });

  test('revalidate MERGES fresh profiles into the cache', () async {
    await read(
      accountA,
      () async => const ListProfilesOk(profiles: [LlmProfile(name: 'opus')]),
    );

    // A warm read triggers a background revalidate that returns a new profile.
    await read(
      accountA,
      () async => const ListProfilesOk(
        profiles: [LlmProfile(name: 'opus'), LlmProfile(name: 'sonnet')],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cached = await db.profilesDao.getForAccount(accountA);
    expect(cached.map((p) => p.name).toSet(), {'opus', 'sonnet'});
  });

  test('per-account isolation: account B never sees account A profiles',
      () async {
    await read(
      accountA,
      () async => const ListProfilesOk(profiles: [LlmProfile(name: 'a-only')]),
    );
    await read(
      accountB,
      () async => const ListProfilesOk(profiles: [LlmProfile(name: 'b-only')]),
    );

    final aResult =
        await read(accountA, () async => const ListProfilesError('offline'));
    final bResult =
        await read(accountB, () async => const ListProfilesError('offline'));

    expect(profilesOf(aResult).map((p) => p.name), ['a-only']);
    expect(profilesOf(bResult).map((p) => p.name), ['b-only']);
  });

  test('null scope (signed out) is pure passthrough — nothing cached', () async {
    final result = await read(
      null,
      () async => const ListProfilesOk(profiles: [LlmProfile(name: 'opus')]),
    );
    expect(profilesOf(result).single.name, 'opus');

    final cached = await db.profilesDao.getForAccount(accountA);
    expect(cached, isEmpty);
  });

  test('typed failure on a cold cache is surfaced (sign-in / reconnect states)',
      () async {
    final result = await read(
      accountA,
      () async => const ListProfilesUnauthorized(),
    );
    expect(result, isA<ListProfilesUnauthorized>());
  });

  test('rawJson round-trips forward-compat fields through the cache', () async {
    final fromServer = LlmProfile.fromJson(<String, dynamic>{
      'name': 'opus',
      'model': 'cp/claude-opus-4-7',
      'api_key_set': true,
      'mystery_field': 'survives', // unmodeled — must survive the round-trip
    })!;
    await read(
      accountA,
      () async => ListProfilesOk(profiles: [fromServer]),
    );

    final back =
        await read(accountA, () async => const ListProfilesError('offline'));
    final p = profilesOf(back).single;
    expect(p.name, 'opus');
    expect(p.model, 'cp/claude-opus-4-7');
    expect(p.apiKeySet, true);
    expect(p.raw?['mystery_field'], 'survives');
  });
}
