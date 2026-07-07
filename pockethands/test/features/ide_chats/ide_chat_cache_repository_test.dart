// Tests for IdeChatCacheRepository (D4.1) — the on-device transcript cache that
// makes "Continue in GoCode loads instantly + works offline". Pure drift
// (in-memory NativeDatabase), no network.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/ide_chats/ide_chat_cache_repository.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';

void main() {
  late AppDatabase db;
  late IdeChatCacheRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = IdeChatCacheRepository(db.ideChatCacheDao);
  });

  tearDown(() async {
    await db.close();
  });

  IdeChatDetail sample({
    String id = 'ext-1',
    String? title = 'Refactor auth',
    int messages = 3,
  }) {
    return IdeChatDetail(
      externalChatId: id,
      source: 'cursor',
      status: 'finished',
      title: title,
      repoKey: 'github:octocat/repo',
      repoLabel: 'octocat/repo',
      gitProvider: 'github',
      branch: 'main',
      synced: true,
      updatedAt: DateTime.utc(2026, 6, 18, 10, 30),
      messages: [
        for (var i = 0; i < messages; i++)
          IdeChatMessage(
            role: i.isEven ? 'user' : 'assistant',
            content: 'message $i',
            ts: '2026-06-18T10:0$i:00Z',
          ),
      ],
    );
  }

  test('put then get round-trips the full transcript', () async {
    final detail = sample();
    await repo.put('acct-A', detail);

    final got = await repo.get('acct-A', 'ext-1');
    expect(got, isNotNull);
    expect(got!.externalChatId, 'ext-1');
    expect(got.source, 'cursor');
    expect(got.title, 'Refactor auth');
    expect(got.repoKey, 'github:octocat/repo');
    expect(got.repoLabel, 'octocat/repo');
    expect(got.gitProvider, 'github');
    expect(got.branch, 'main');
    expect(got.synced, isTrue);
    expect(got.canAutoResolveRepo, isTrue);
    expect(got.updatedAt, DateTime.utc(2026, 6, 18, 10, 30).toLocal());
    expect(got.messages, hasLength(3));
    expect(got.messages.first.role, 'user');
    expect(got.messages.first.content, 'message 0');
    expect(got.messages[1].role, 'assistant');
    expect(got.messages.last.ts, '2026-06-18T10:02:00Z');
  });

  test('get returns null for an uncached id', () async {
    expect(await repo.get('acct-A', 'never-cached'), isNull);
  });

  test('put replaces an existing row (upsert, latest wins)', () async {
    await repo.put('acct-A', sample(title: 'Old title', messages: 2));
    await repo.put('acct-A', sample(title: 'New title', messages: 5));

    final got = await repo.get('acct-A', 'ext-1');
    expect(got!.title, 'New title');
    expect(got.messages, hasLength(5));
  });

  test('account isolation: account B cannot read account A\'s cache', () async {
    await repo.put('acct-A', sample());
    expect(await repo.get('acct-B', 'ext-1'), isNull,
        reason: 'per-user isolation (AGENTS.md rule 3)');
    // A still sees its own.
    expect(await repo.get('acct-A', 'ext-1'), isNotNull);
  });

  test('remove deletes only the targeted row, account-fenced', () async {
    await repo.put('acct-A', sample(id: 'ext-1'));
    await repo.put('acct-A', sample(id: 'ext-2'));
    await repo.remove('acct-A', 'ext-1');

    expect(await repo.get('acct-A', 'ext-1'), isNull);
    expect(await repo.get('acct-A', 'ext-2'), isNotNull);
  });

  test('empty accountId / chatId are no-ops on put and null on get', () async {
    await repo.put('', sample());
    await repo.put('acct-A', sample(id: ''));
    expect(await repo.get('', 'ext-1'), isNull);
    expect(await repo.get('acct-A', ''), isNull);
  });

  test('corrupt stored JSON is treated as a cache miss (graceful)', () async {
    // Write a deliberately invalid transcript_json straight through the DAO.
    await db.ideChatCacheDao.upsert(
      IdeChatCacheCompanion.insert(
        id: 'bad',
        accountId: 'acct-A',
        transcriptJson: 'not-json{',
        updatedAt: DateTime.utc(2026, 1, 1),
        cachedAt: DateTime.utc(2026, 1, 1),
      ),
    );
    expect(await repo.get('acct-A', 'bad'), isNull);
  });
}
