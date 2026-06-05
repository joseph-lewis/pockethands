// T-C5 unit tests for [ConversationsRepository] — the conversations (chat list)
// vertical cache slice (PRD §4.2 / §5 T-C5). Uses an in-memory drift database,
// so it's fast and hermetic (no path_provider). Proves the cache-first +
// background revalidate behaviour AND the safety invariants: per-account
// isolation, never-wipe-on-empty-fetch, last_updated_at ordering, the
// per-project (selected_repository) keying, and the recent-chats `limit` window.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/conversations_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';

AppConversation _conv(
  String id, {
  String? repo,
  DateTime? updatedAt,
  String title = 'Chat',
}) =>
    AppConversation(
      id: id,
      title: title,
      selectedRepository: repo,
      lastUpdatedAt: updatedAt,
    );

void main() {
  late AppDatabase db;
  late ConversationsRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ConversationsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<AppConversationsResult> read(
    String? scope,
    Future<AppConversationsResult> Function() fetch, {
    bool cacheable = true,
    String? selectedRepository,
    int? limit,
  }) =>
      repo.read(
        scope: scope,
        fetch: fetch,
        cacheable: cacheable,
        selectedRepository: selectedRepository,
        limit: limit,
      );

  List<AppConversation> itemsOf(AppConversationsResult r) =>
      (r as AppConversationsOk).items;

  test('cold cache: awaits the network and persists the result', () async {
    final fetched = [_conv('a'), _conv('b')];
    final result = await read(accountA, () async => AppConversationsOk(fetched));

    expect(itemsOf(result).map((c) => c.id), ['a', 'b']);

    final cached = await db.conversationsDao.getForAccount(accountA);
    expect(cached.map((c) => c.id).toSet(), {'a', 'b'});
  });

  test('warm cache: serves cache instantly without awaiting the network',
      () async {
    await read(accountA, () async => AppConversationsOk([_conv('a')]));

    // Second read while OFFLINE (the service surfaces a typed error). The cached
    // row must still be served from cache.
    final result = await read(
      accountA,
      () async => const AppConversationsError('offline'),
    );
    expect(itemsOf(result).map((c) => c.id), ['a']);
  });

  test('offline launch: a typed error never reaches the UI when cache is warm',
      () async {
    await read(accountA, () async => AppConversationsOk([_conv('a')]));

    final result = await read(
      accountA,
      () async => const AppConversationsUnauthorized(),
    );
    // Cache wins — the user still sees their last-known chats offline.
    expect(result, isA<AppConversationsOk>());
    expect(itemsOf(result).single.id, 'a');
  });

  test('cache is ordered by last_updated_at DESC', () async {
    final older = DateTime.utc(2026, 1, 1);
    final newer = DateTime.utc(2026, 6, 1);
    // Seed out of order; the cache read must return newest-first.
    await read(
      accountA,
      () async => AppConversationsOk([
        _conv('old', updatedAt: older),
        _conv('new', updatedAt: newer),
      ]),
    );

    final result =
        await read(accountA, () async => const AppConversationsError('offline'));
    expect(itemsOf(result).map((c) => c.id), ['new', 'old']);
  });

  test('limit caps the served recent-chats window (newest-first)', () async {
    await read(
      accountA,
      () async => AppConversationsOk([
        _conv('1', updatedAt: DateTime.utc(2026, 1, 1)),
        _conv('2', updatedAt: DateTime.utc(2026, 2, 1)),
        _conv('3', updatedAt: DateTime.utc(2026, 3, 1)),
      ]),
    );

    final result = await read(
      accountA,
      () async => const AppConversationsError('offline'),
      limit: 2,
    );
    // The 2 most-recent only.
    expect(itemsOf(result).map((c) => c.id), ['3', '2']);
  });

  test('per-project read is keyed by selected_repository', () async {
    // Seed the account-wide recent list spanning two projects.
    await read(
      accountA,
      () async => AppConversationsOk([
        _conv('x', repo: 'acme/one', updatedAt: DateTime.utc(2026, 1, 1)),
        _conv('y', repo: 'acme/two', updatedAt: DateTime.utc(2026, 2, 1)),
        _conv('z', repo: 'acme/one', updatedAt: DateTime.utc(2026, 3, 1)),
      ]),
    );

    // A project's chat list (offline) shows ONLY that repo's chats, newest-first.
    final result = await read(
      accountA,
      () async => const AppConversationsError('offline'),
      selectedRepository: 'acme/one',
    );
    expect(itemsOf(result).map((c) => c.id), ['z', 'x']);
  });

  test('an empty/offline fetch never wipes a good cache', () async {
    await read(accountA, () async => AppConversationsOk([_conv('a'), _conv('b')]));

    // Background revalidate returns empty (offline) — must NOT clear the cache.
    await read(accountA, () async => const AppConversationsOk([]));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cached = await db.conversationsDao.getForAccount(accountA);
    expect(cached.map((c) => c.id).toSet(), {'a', 'b'});
  });

  test('revalidate MERGES (does not truncate) — limited home read keeps siblings',
      () async {
    // Seed a project chat that is NOT in the recent window.
    await read(
      accountA,
      () async => AppConversationsOk([
        _conv('old-project-chat',
            repo: 'acme/proj', updatedAt: DateTime.utc(2026, 1, 1)),
      ]),
    );

    // A limited Home recent-chats read returns a different, newer chat. Because
    // writes MERGE (not replaceAll), the older project chat must survive.
    await read(
      accountA,
      () async => AppConversationsOk([
        _conv('recent', updatedAt: DateTime.utc(2026, 6, 1)),
      ]),
      limit: 1,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cached = await db.conversationsDao.getForAccount(accountA);
    expect(cached.map((c) => c.id).toSet(), {'old-project-chat', 'recent'});
  });

  test('per-account isolation: account B never sees account A rows', () async {
    await read(accountA, () async => AppConversationsOk([_conv('a')]));
    await read(accountB, () async => AppConversationsOk([_conv('b')]));

    final aResult =
        await read(accountA, () async => const AppConversationsError('offline'));
    final bResult =
        await read(accountB, () async => const AppConversationsError('offline'));

    expect(itemsOf(aResult).map((c) => c.id), ['a']);
    expect(itemsOf(bResult).map((c) => c.id), ['b']);
  });

  test('null scope (signed out) is pure passthrough — nothing cached', () async {
    final result = await read(null, () async => AppConversationsOk([_conv('a')]));
    expect(itemsOf(result).map((c) => c.id), ['a']);

    final a = await db.conversationsDao.getForAccount(accountA);
    expect(a, isEmpty);
  });

  test('non-cacheable (live search) bypasses the cache', () async {
    await read(accountA, () async => AppConversationsOk([_conv('a')]));

    final result = await read(
      accountA,
      () async => AppConversationsOk([_conv('search-hit')]),
      cacheable: false,
    );
    expect(itemsOf(result).map((c) => c.id), ['search-hit']);

    final cached = await db.conversationsDao.getForAccount(accountA);
    expect(cached.map((c) => c.id), ['a']); // unchanged
  });

  test('typed failure on a cold cache is surfaced (sign-in / reconnect states)',
      () async {
    final result = await read(
      accountA,
      () async => const AppConversationsUnauthorized(),
    );
    expect(result, isA<AppConversationsUnauthorized>());
  });

  test('rawJson round-trips forward-compat fields through the cache', () async {
    final fromServer = AppConversation.fromJson(<String, dynamic>{
      'id': 'fwd',
      'title': 'Forward',
      'selected_repository': 'acme/fwd',
      'pending_message_count': 3,
      'mystery_field': 'survives', // unmodeled — must survive the round-trip
    })!;
    await read(accountA, () async => AppConversationsOk([fromServer]));

    final back =
        await read(accountA, () async => const AppConversationsError('offline'));
    final c = itemsOf(back).single;
    expect(c.id, 'fwd');
    expect(c.selectedRepository, 'acme/fwd');
    expect(c.pendingMessageCount, 3);
    expect(c.raw?['mystery_field'], 'survives');
  });
}
