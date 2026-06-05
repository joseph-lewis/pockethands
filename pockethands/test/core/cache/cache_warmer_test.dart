// T-C11 unit tests for [CacheWarmer] (PRD §5 T-C11, Issue #14).
//
// The bootstrap warm-up opens the cache DB and pulls the most-used caches
// (recent chats, projects, active profile) into memory on launch so Home paints
// from a warm cache on the first frame. These tests assert it:
//   - warms exactly the signed-in account's rows (per-user isolation, AGENTS.md
//     rule 3 — account B's rows are never counted under account A's warm),
//   - is a pure no-op for a null/empty scope (nobody signed in),
//   - never throws and returns zeroes after the underlying DB is closed
//     (graceful degradation — a wedged/unavailable cache can't crash launch).
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_warmer.dart';
import 'package:pockethands/features/conversations/profiles_repository.dart';
import 'package:pockethands/features/projects/conversations_repository.dart';
import 'package:pockethands/features/projects/repositories_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;
  late CacheWarmer warmer;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    warmer = CacheWarmer(
      conversations: ConversationsRepository(db),
      repositories: RepositoriesRepository(db),
      profiles: ProfilesRepository(db),
    );
  });

  tearDown(() async {
    await db.close();
  });

  // ---- helpers -------------------------------------------------------------

  Future<void> seedConversation(String account, String id) {
    return db.conversationsDao.upsert(
      CacheConversationsCompanion.insert(
        accountId: account,
        id: id,
        rawJson: '{"id":"$id"}',
      ),
    );
  }

  Future<void> seedRepository(String account, String fullName) {
    return db.repositoriesDao.upsert(
      CacheRepositoriesCompanion.insert(
        accountId: account,
        gitProvider: 'github',
        fullName: fullName,
        rawJson: '{"full_name":"$fullName"}',
      ),
    );
  }

  Future<void> seedProfile(String account, String name) {
    return db.profilesDao.upsert(
      CacheProfilesCompanion.insert(
        accountId: account,
        name: name,
        rawJson: '{"name":"$name"}',
      ),
    );
  }

  // ---- tests ---------------------------------------------------------------

  test('warms exactly the signed-in account rows across all three caches',
      () async {
    await seedConversation(accountA, 'c1');
    await seedConversation(accountA, 'c2');
    await seedRepository(accountA, 'octo/a');
    await seedRepository(accountA, 'octo/b');
    await seedRepository(accountA, 'octo/c');
    await seedProfile(accountA, 'gpt');
    await db.profilesDao.setActiveProfile(accountA, 'gpt');

    final result = await warmer.warm(accountA);

    expect(result.conversations, 2);
    expect(result.repositories, 3);
    expect(result.profiles, 1);
    expect(result.total, 6);
  });

  test('per-user isolation: another account rows are never warmed', () async {
    // Account B has a full cache; account A has nothing.
    await seedConversation(accountB, 'bc1');
    await seedRepository(accountB, 'octo/b1');
    await seedProfile(accountB, 'claude');

    final result = await warmer.warm(accountA);

    expect(result.conversations, 0);
    expect(result.repositories, 0);
    expect(result.profiles, 0);
    expect(result.total, 0);
  });

  test('null / empty scope is a pure no-op', () async {
    // Even with rows present, an unscoped warm must touch nothing.
    await seedConversation(accountA, 'c1');

    expect((await warmer.warm(null)).total, 0);
    expect((await warmer.warm('')).total, 0);
    expect(identical(await warmer.warm(null), CacheWarmResult.empty), isTrue);
  });

  test('never throws and returns zeroes when the cache DB is unavailable',
      () async {
    await seedConversation(accountA, 'c1');
    await seedRepository(accountA, 'octo/a');
    await seedProfile(accountA, 'gpt');

    // Simulate a wedged/unavailable cache: close the DB out from under it.
    await db.close();

    final result = await warmer.warm(accountA);

    expect(result.conversations, 0);
    expect(result.repositories, 0);
    expect(result.profiles, 0);
  });
}
