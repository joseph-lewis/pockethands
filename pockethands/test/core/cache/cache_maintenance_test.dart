// T-C10 unit tests for [CacheMaintenance] (PRD §4.4 / §5 T-C10, Issue #14).
//
// Covers the sign-out wipe (every cache table + outbox + namespaced cache_meta
// keys erased for ONE account, the OTHER account untouched — the per-user
// isolation gate, AGENTS.md rule 3), the null/empty-scope no-op, and the
// launch-time TTL + LRU eviction (old content dropped, fresh content kept, the
// durable outbox exempt, caps trim oldest-first).
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_maintenance.dart';

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;
  late CacheMaintenance maint;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    maint = CacheMaintenance(db);
  });

  tearDown(() async {
    await db.close();
  });

  // ---- helpers -------------------------------------------------------------

  Future<void> seedConversation(String account, String id,
      {DateTime? cachedAt}) {
    return db.conversationsDao.upsert(
      CacheConversationsCompanion.insert(
        accountId: account,
        id: id,
        rawJson: '{"id":"$id"}',
        cachedAt: cachedAt == null ? const Value.absent() : Value(cachedAt),
      ),
    );
  }

  Future<void> seedRepository(String account, String fullName,
      {DateTime? cachedAt}) {
    return db.repositoriesDao.upsert(
      CacheRepositoriesCompanion.insert(
        accountId: account,
        gitProvider: 'github',
        fullName: fullName,
        rawJson: '{"full_name":"$fullName"}',
        cachedAt: cachedAt == null ? const Value.absent() : Value(cachedAt),
      ),
    );
  }

  Future<void> seedEvent(String account, String conv, String eventId, int seq,
      {DateTime? cachedAt}) {
    return db.eventsDao.upsert(
      CacheEventsCompanion.insert(
        accountId: account,
        conversationId: conv,
        eventId: eventId,
        seq: seq,
        rawJson: '{"id":"$eventId"}',
        cachedAt: cachedAt == null ? const Value.absent() : Value(cachedAt),
      ),
    );
  }

  Future<void> seedProfile(String account, String name, {DateTime? cachedAt}) {
    return db.profilesDao.upsert(
      CacheProfilesCompanion.insert(
        accountId: account,
        name: name,
        rawJson: '{"name":"$name"}',
        cachedAt: cachedAt == null ? const Value.absent() : Value(cachedAt),
      ),
    );
  }

  Future<void> seedSetting(String account, String key, {DateTime? cachedAt}) {
    return db.settingsDao.put(
      CacheSettingsCompanion.insert(
        accountId: account,
        key: key,
        rawJson: '{}',
        cachedAt: cachedAt == null ? const Value.absent() : Value(cachedAt),
      ),
    );
  }

  Future<void> seedOutbox(String account, String conv, String body) {
    return db.outboxDao.enqueue(
      OutboxPromptsCompanion.insert(
        accountId: account,
        conversationId: conv,
        body: body,
      ),
    );
  }

  Future<int> metaCount(String account) async {
    final rows = await db.select(db.cacheMeta).get();
    return rows.where((r) => r.key.startsWith('sync:$account:')).length;
  }

  // ---- sign-out wipe -------------------------------------------------------

  group('wipeAccount', () {
    setUp(() async {
      // Seed BOTH accounts across every table so the isolation guarantee is
      // exercised (account B must survive a wipe of account A).
      for (final acc in [accountA, accountB]) {
        await seedConversation(acc, 'conv-$acc');
        await seedRepository(acc, 'owner/$acc');
        await seedEvent(acc, 'conv-$acc', 'evt-$acc', 0);
        await seedProfile(acc, 'profile-$acc');
        await db.profilesDao.setActiveProfile(acc, 'profile-$acc');
        await seedSetting(acc, 'system_prompt');
        await seedOutbox(acc, 'conv-$acc', 'queued for $acc');
        await db.into(db.cacheMeta).insert(
              CacheMetaCompanion.insert(
                key: 'sync:$acc:home',
                value: 'ts',
              ),
            );
      }
    });

    test('erases EVERY cache table + outbox + sync meta for the account',
        () async {
      await maint.wipeAccount(accountA);

      expect(await db.conversationsDao.getForAccount(accountA), isEmpty);
      expect(await db.repositoriesDao.getForAccount(accountA), isEmpty);
      expect(
          await db.eventsDao.getForConversation(accountA, 'conv-$accountA'),
          isEmpty);
      expect(await db.profilesDao.getForAccount(accountA), isEmpty);
      expect(await db.profilesDao.getActiveProfile(accountA), isNull);
      expect(await db.settingsDao.getForAccount(accountA), isEmpty);
      expect(await db.outboxDao.getForAccount(accountA), isEmpty);
      expect(await metaCount(accountA), 0);
    });

    test('leaves the OTHER account fully intact (per-user isolation gate)',
        () async {
      await maint.wipeAccount(accountA);

      expect(await db.conversationsDao.getForAccount(accountB), hasLength(1));
      expect(await db.repositoriesDao.getForAccount(accountB), hasLength(1));
      expect(
          await db.eventsDao.getForConversation(accountB, 'conv-$accountB'),
          hasLength(1));
      expect(await db.profilesDao.getForAccount(accountB), hasLength(1));
      expect(await db.profilesDao.getActiveProfile(accountB),
          'profile-$accountB');
      expect(await db.settingsDao.getForAccount(accountB), hasLength(1));
      expect(await db.outboxDao.getForAccount(accountB), hasLength(1));
      expect(await metaCount(accountB), 1);
    });

    test('null / empty scope is a pure no-op', () async {
      await maint.wipeAccount(null);
      await maint.wipeAccount('');
      // Both accounts untouched.
      expect(await db.conversationsDao.getForAccount(accountA), hasLength(1));
      expect(await db.conversationsDao.getForAccount(accountB), hasLength(1));
    });
  });

  // ---- launch eviction: TTL ------------------------------------------------

  group('evictStaleAndOverflow — TTL', () {
    test('drops content older than 7d, keeps fresh, exempts the outbox',
        () async {
      final now = DateTime(2026, 6, 5, 12);
      final stale = now.subtract(const Duration(days: 8));
      final fresh = now.subtract(const Duration(days: 1));

      await seedConversation(accountA, 'old', cachedAt: stale);
      await seedConversation(accountA, 'new', cachedAt: fresh);
      await seedRepository(accountA, 'owner/old', cachedAt: stale);
      await seedEvent(accountA, 'c', 'e-old', 0, cachedAt: stale);
      await seedEvent(accountA, 'c', 'e-new', 1, cachedAt: fresh);
      await seedProfile(accountA, 'p-old', cachedAt: stale);
      await seedSetting(accountA, 'system_prompt', cachedAt: stale);
      // The durable outbox is NEVER TTL-evicted regardless of age.
      await seedOutbox(accountA, 'c', 'queued long ago');

      await maint.evictStaleAndOverflow(accountA, now: now);

      final convs = await db.conversationsDao.getForAccount(accountA);
      expect(convs.map((c) => c.id), ['new']);
      expect(await db.repositoriesDao.getForAccount(accountA), isEmpty);
      final events = await db.eventsDao.getForConversation(accountA, 'c');
      expect(events.map((e) => e.eventId), ['e-new']);
      expect(await db.profilesDao.getForAccount(accountA), isEmpty);
      expect(await db.settingsDao.getForAccount(accountA), isEmpty);
      // Outbox survives the TTL pass.
      expect(await db.outboxDao.getForAccount(accountA), hasLength(1));
    });

    test('TTL is account-scoped — never touches another account', () async {
      final now = DateTime(2026, 6, 5, 12);
      final stale = now.subtract(const Duration(days: 30));
      await seedConversation(accountB, 'b-old', cachedAt: stale);

      await maint.evictStaleAndOverflow(accountA, now: now);

      // Evicting A leaves B's stale row alone.
      expect(await db.conversationsDao.getForAccount(accountB), hasLength(1));
    });

    test('null / empty scope is a no-op', () async {
      final now = DateTime(2026, 6, 5, 12);
      await seedConversation(accountA, 'old',
          cachedAt: now.subtract(const Duration(days: 30)));
      await maint.evictStaleAndOverflow(null, now: now);
      await maint.evictStaleAndOverflow('', now: now);
      expect(await db.conversationsDao.getForAccount(accountA), hasLength(1));
    });
  });

  // ---- launch eviction: LRU caps ------------------------------------------

  group('evictStaleAndOverflow — LRU caps', () {
    test('conversation cap keeps the newest kMaxConversations, trims oldest',
        () async {
      final now = DateTime(2026, 6, 5, 12);
      const overflow = 4;
      // All within TTL so only the LRU cap can remove rows. Distinct, strictly
      // increasing cachedAt so the newest-N is unambiguous.
      final rows = <CacheConversationsCompanion>[
        for (var i = 0; i < kMaxConversations + overflow; i++)
          CacheConversationsCompanion.insert(
            accountId: accountA,
            id: 'c$i',
            rawJson: '{}',
            cachedAt: Value(now.subtract(Duration(seconds: i))),
          ),
      ];
      await db.conversationsDao.upsertAll(rows);
      expect((await db.conversationsDao.getForAccount(accountA)).length,
          kMaxConversations + overflow);

      await maint.evictStaleAndOverflow(accountA, now: now);

      final kept = await db.conversationsDao.getForAccount(accountA);
      expect(kept.length, kMaxConversations);
      // The OLDEST `overflow` rows (largest subtracted seconds) were trimmed.
      final keptIds = kept.map((c) => c.id).toSet();
      expect(keptIds.contains('c0'), isTrue); // newest survives
      expect(keptIds.contains('c${kMaxConversations + overflow - 1}'), isFalse);
    });

    test('event cap keeps the newest kMaxEvents, trims oldest', () async {
      final now = DateTime(2026, 6, 5, 12);
      const overflow = 4;
      final rows = <CacheEventsCompanion>[
        for (var i = 0; i < kMaxEvents + overflow; i++)
          CacheEventsCompanion.insert(
            accountId: accountA,
            conversationId: 'c',
            eventId: 'e$i',
            seq: i,
            rawJson: '{}',
            cachedAt: Value(now.subtract(Duration(seconds: i))),
          ),
      ];
      await db.eventsDao.upsertAll(rows);

      await maint.evictStaleAndOverflow(accountA, now: now);

      final kept = await db.eventsDao.getForConversation(accountA, 'c');
      expect(kept.length, kMaxEvents);
      final keptIds = kept.map((e) => e.eventId).toSet();
      expect(keptIds.contains('e0'), isTrue);
      expect(keptIds.contains('e${kMaxEvents + overflow - 1}'), isFalse);
    });

    test('under-cap accounts are left untouched', () async {
      final now = DateTime(2026, 6, 5, 12);
      await seedConversation(accountA, 'only-one', cachedAt: now);
      await maint.evictStaleAndOverflow(accountA, now: now);
      expect(await db.conversationsDao.getForAccount(accountA), hasLength(1));
    });
  });
}
