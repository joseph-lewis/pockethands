// T-C3 RED-on-leak per-account isolation test (AGENTS.md rule 3 / PRD §4.4, R3).
//
// THE CARDINAL RULE: two accounts on one device must NEVER see each other's
// cached data. Every DAO read/delete is `WHERE account_id = ?`. This test writes
// rows under account A AND account B into every cache table, then asserts that a
// query scoped to A returns ONLY A's rows. If a DAO ever drops the account
// filter, one of these expectations turns RED.
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('conversations are invisible across accounts', () async {
    await db.conversationsDao.upsert(CacheConversationsCompanion.insert(
      accountId: accountA,
      id: 'conv-a',
      rawJson: '{"id":"conv-a"}',
      selectedRepository: const Value('owner/a'),
    ));
    await db.conversationsDao.upsert(CacheConversationsCompanion.insert(
      accountId: accountB,
      id: 'conv-b',
      rawJson: '{"id":"conv-b"}',
      selectedRepository: const Value('owner/b'),
    ));

    final a = await db.conversationsDao.getForAccount(accountA);
    expect(a.map((r) => r.id), ['conv-a']);
    expect(a.every((r) => r.accountId == accountA), isTrue);

    // Repository-scoped read must also stay account-fenced.
    final aRepo = await db.conversationsDao.getForRepository(accountA, 'owner/b');
    expect(aRepo, isEmpty, reason: 'account A must not see B\'s repo rows');
  });

  test('repositories are invisible across accounts', () async {
    await db.repositoriesDao.upsert(CacheRepositoriesCompanion.insert(
      accountId: accountA,
      gitProvider: 'github',
      fullName: 'owner/repo-a',
      rawJson: '{"full_name":"owner/repo-a"}',
    ));
    await db.repositoriesDao.upsert(CacheRepositoriesCompanion.insert(
      accountId: accountB,
      gitProvider: 'github',
      fullName: 'owner/repo-b',
      rawJson: '{"full_name":"owner/repo-b"}',
    ));

    final a = await db.repositoriesDao.getForAccount(accountA);
    expect(a.map((r) => r.fullName), ['owner/repo-a']);
  });

  test('events are invisible across accounts', () async {
    await db.eventsDao.upsert(CacheEventsCompanion.insert(
      accountId: accountA,
      conversationId: 'conv',
      eventId: 'evt-a',
      seq: 0,
      rawJson: '{"id":"evt-a"}',
    ));
    await db.eventsDao.upsert(CacheEventsCompanion.insert(
      accountId: accountB,
      conversationId: 'conv', // SAME conversation id — must still be fenced
      eventId: 'evt-b',
      seq: 0,
      rawJson: '{"id":"evt-b"}',
    ));

    final a = await db.eventsDao.getForConversation(accountA, 'conv');
    expect(a.map((r) => r.eventId), ['evt-a']);
  });

  test('profiles + active profile are invisible across accounts', () async {
    await db.profilesDao.upsert(CacheProfilesCompanion.insert(
      accountId: accountA,
      name: 'opus',
      rawJson: '{"name":"opus"}',
    ));
    await db.profilesDao.upsert(CacheProfilesCompanion.insert(
      accountId: accountB,
      name: 'sonnet',
      rawJson: '{"name":"sonnet"}',
    ));
    await db.profilesDao.setActiveProfile(accountA, 'opus');
    await db.profilesDao.setActiveProfile(accountB, 'sonnet');

    final a = await db.profilesDao.getForAccount(accountA);
    expect(a.map((r) => r.name), ['opus']);
    expect(await db.profilesDao.getActiveProfile(accountA), 'opus');
    expect(await db.profilesDao.getActiveProfile(accountB), 'sonnet');
  });

  test('settings are invisible across accounts', () async {
    await db.settingsDao.put(CacheSettingsCompanion.insert(
      accountId: accountA,
      key: 'system_prompt',
      rawJson: '"prompt-a"',
    ));
    await db.settingsDao.put(CacheSettingsCompanion.insert(
      accountId: accountB,
      key: 'system_prompt', // SAME key — must still be fenced
      rawJson: '"prompt-b"',
    ));

    expect(await db.settingsDao.getValue(accountA, 'system_prompt'), '"prompt-a"');
    expect(await db.settingsDao.getValue(accountB, 'system_prompt'), '"prompt-b"');
    final a = await db.settingsDao.getForAccount(accountA);
    expect(a, hasLength(1));
  });

  test('outbox is invisible across accounts and drains oldest-first', () async {
    await db.outboxDao.enqueue(OutboxPromptsCompanion.insert(
      accountId: accountA,
      conversationId: 'conv',
      body: 'a1',
    ));
    await db.outboxDao.enqueue(OutboxPromptsCompanion.insert(
      accountId: accountB,
      conversationId: 'conv',
      body: 'b1',
    ));
    await db.outboxDao.enqueue(OutboxPromptsCompanion.insert(
      accountId: accountA,
      conversationId: 'conv',
      body: 'a2',
    ));

    final a = await db.outboxDao.getForAccount(accountA);
    expect(a.map((r) => r.body), ['a1', 'a2'], reason: 'FIFO + account-fenced');
  });

  test('deleteForAccount wipes only that account (sign-out wipe seam, T-C10)',
      () async {
    for (final acct in [accountA, accountB]) {
      await db.conversationsDao.upsert(CacheConversationsCompanion.insert(
        accountId: acct,
        id: 'c-$acct',
        rawJson: '{}',
      ));
      await db.repositoriesDao.upsert(CacheRepositoriesCompanion.insert(
        accountId: acct,
        gitProvider: 'github',
        fullName: 'o/$acct',
        rawJson: '{}',
      ));
      await db.eventsDao.upsert(CacheEventsCompanion.insert(
        accountId: acct,
        conversationId: 'c',
        eventId: 'e-$acct',
        seq: 0,
        rawJson: '{}',
      ));
      await db.profilesDao.upsert(CacheProfilesCompanion.insert(
        accountId: acct,
        name: 'p',
        rawJson: '{}',
      ));
      await db.profilesDao.setActiveProfile(acct, 'p');
      await db.settingsDao.put(CacheSettingsCompanion.insert(
        accountId: acct,
        key: 'k',
        rawJson: '{}',
      ));
      await db.outboxDao.enqueue(OutboxPromptsCompanion.insert(
        accountId: acct,
        conversationId: 'c',
        body: 'b',
      ));
    }

    await db.conversationsDao.deleteForAccount(accountA);
    await db.repositoriesDao.deleteForAccount(accountA);
    await db.eventsDao.deleteForAccount(accountA);
    await db.profilesDao.deleteForAccount(accountA);
    await db.settingsDao.deleteForAccount(accountA);
    await db.outboxDao.deleteForAccount(accountA);

    // A is empty…
    expect(await db.conversationsDao.getForAccount(accountA), isEmpty);
    expect(await db.repositoriesDao.getForAccount(accountA), isEmpty);
    expect(await db.eventsDao.getForConversation(accountA, 'c'), isEmpty);
    expect(await db.profilesDao.getForAccount(accountA), isEmpty);
    expect(await db.profilesDao.getActiveProfile(accountA), isNull);
    expect(await db.settingsDao.getForAccount(accountA), isEmpty);
    expect(await db.outboxDao.getForAccount(accountA), isEmpty);

    // …but B is fully intact.
    expect(await db.conversationsDao.getForAccount(accountB), hasLength(1));
    expect(await db.repositoriesDao.getForAccount(accountB), hasLength(1));
    expect(await db.eventsDao.getForConversation(accountB, 'c'), hasLength(1));
    expect(await db.profilesDao.getForAccount(accountB), hasLength(1));
    expect(await db.profilesDao.getActiveProfile(accountB), 'p');
    expect(await db.settingsDao.getForAccount(accountB), hasLength(1));
    expect(await db.outboxDao.getForAccount(accountB), hasLength(1));
  });
}
