// Conversations (chat list) cache repository — the SECOND vertical cache slice
// (PRD §4.2 / §5 T-C5, Issue #14). It copies the cache-first + background
// revalidate pattern proven by [RepositoriesRepository] (T-C4) and sits between
// the Riverpod `appConversationsSearchProvider` and [AppConversationsService] so
// the public provider shape (`AsyncValue<AppConversationsResult>`) stays
// unchanged.
//
// PATTERN (same template as repositories_repository.dart, account-namespaced):
//   1. No signed-in account (scope == null) OR a non-cacheable read (live title
//      search / status filter / sandbox filter) → pass the network result
//      straight through, NEVER touching the cache (an unscoped write would leak
//      across accounts; offline search is non-goal N4).
//   2. Warm cache → return the cached rows IMMEDIATELY (instant paint, the
//      offline + perf win) and kick a background network revalidate that MERGES
//      fresh rows into the cache for the next read.
//   3. Cold cache → await the network, persist a non-empty result, return it
//      (so the first launch shows spinner → data).
//
// WHY MERGE, NOT replaceAll (the one deliberate divergence from T-C4):
//   Conversations live in ONE table keyed `(account_id, id)`. Two cacheable
//   read shapes share it — the Home "recent chats" read (limited to the N most
//   recent across ALL projects) and the per-project read (filtered by
//   `selected_repository`, UNlimited). If the limited Home read did a
//   replaceAll it would nuke a project's older cached chats that aren't in the
//   recent-N window. So writes MERGE (upsert by id); server-side deletions are
//   reconciled later by TTL/LRU eviction (T-C10), which is acceptable for a
//   best-effort cache.
//
// SAFETY INVARIANTS (identical to T-C4):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the DAO bakes in `WHERE account_id = ?`).
//   - NEVER WIPE A GOOD CACHE ON A FAILED FETCH: only a NON-EMPTY successful
//     result is persisted. An offline/empty/typed-error fetch leaves the cache
//     untouched, so a transient outage can't erase last-known chats.
//   - GRACEFUL DEGRADATION: every cache call is time-bounded + wrapped so a
//     wedged or unavailable SQLite cache silently falls back to network-only —
//     the cache is best-effort, never a hard dependency.
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import 'app_conversation.dart';
import 'app_conversations_service.dart';

class ConversationsRepository {
  ConversationsRepository(this._db);

  final AppDatabase _db;

  ConversationsDao get _dao => _db.conversationsDao;

  /// Hard upper bound on any single cache operation (open + query/write). Mirror
  /// of [RepositoriesRepository] — a slow/hung SQLite open (or, in widget tests,
  /// a `path_provider` channel with no handler that never replies) must NOT
  /// block the UI; it falls back to network-only and keeps warming in the
  /// background so the NEXT read hits cache.
  static const Duration _cacheOpTimeout = Duration(seconds: 2);

  /// Cache-first read of a conversation list (PRD §4.2 / T-C5).
  ///
  /// [scope] is the `account_id` (`github:<id>`) from `cacheScopeProvider`;
  /// `null` ⇒ nobody signed in → pure passthrough. [fetch] performs the network
  /// read and returns a typed [AppConversationsResult]. [cacheable] is false for
  /// live title search / status / sandbox filters (live-only; offline search is
  /// non-goal N4). [selectedRepository] (non-null for a project's chat list)
  /// scopes cache reads to that repo's rows; null reads the account-wide recent
  /// list. [limit] caps the served cache rows to mirror the Home recent-chats
  /// window (rows come back ordered by `last_updated_at DESC`).
  ///
  /// [isOffline] (T-C8c) is the CONFIRMED-offline signal from
  /// `connectivityControllerProvider`. When true we serve cache-only and skip
  /// the network ENTIRELY (no background revalidate, no cold-cache fetch). It
  /// defaults to false so existing callers/tests keep network-first behaviour.
  Future<AppConversationsResult> read({
    required String? scope,
    required Future<AppConversationsResult> Function() fetch,
    bool cacheable = true,
    String? selectedRepository,
    int? limit,
    bool isOffline = false,
  }) async {
    if (scope == null || !cacheable) return fetch();

    final List<CacheConversation> cached;
    try {
      cached = await _readCache(scope, selectedRepository, limit)
          .timeout(_cacheOpTimeout);
    } catch (_) {
      // Cache unavailable (DB couldn't open, or didn't respond within
      // [_cacheOpTimeout]) → behave exactly like the old network-only provider.
      return fetch();
    }

    if (cached.isNotEmpty) {
      // SWR: serve cache now, refresh the cache in the background for next read.
      // OFFLINE (T-C8c): skip the revalidate — no network to hit.
      if (!isOffline) unawaited(_revalidate(scope, fetch));
      return AppConversationsOk(cached.map(_decode).toList());
    }

    // Cold cache, OFFLINE (T-C8c): nothing cached and no network — return an
    // empty cache-only result instead of awaiting a doomed fetch.
    if (isOffline) return const AppConversationsOk(<AppConversation>[]);

    // Cold cache: await the network so the UI shows a spinner, not an empty
    // list. Persist in the BACKGROUND — the network result is already in hand,
    // so the caller must never wait on (and a hung DB write must never block)
    // the cache write.
    final result = await fetch();
    unawaited(_persist(scope, result));
    return result;
  }

  /// T-C11 bootstrap warm-up (PRD §5). Opens the cache DB and pulls this
  /// account's recent-chats rows into memory during app launch so the first SWR
  /// [read] on Home hits an already-open, warm DB (no cold-open spinner). The
  /// dominant cold-launch cost is the SQLite open (path_provider + file open);
  /// doing it during splash makes Home paint from cache on the first frame.
  /// Best-effort + time-bounded + never throws; returns the number of cached
  /// rows warmed (0 when the cache is cold or unavailable).
  Future<int> warm(String scope) async {
    try {
      final rows = await _readCache(scope, null, null).timeout(_cacheOpTimeout);
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  Future<List<CacheConversation>> _readCache(
    String scope,
    String? selectedRepository,
    int? limit,
  ) async {
    final rows = selectedRepository != null
        ? await _dao.getForRepository(scope, selectedRepository)
        : await _dao.getForAccount(scope);
    // Rows already arrive ordered by `last_updated_at DESC` (the DAO bakes in
    // the ordering). Apply the caller's limit so the Home recent-chats window
    // matches the live query's `limit` even though the cache may hold more.
    if (limit != null && limit > 0 && rows.length > limit) {
      return rows.sublist(0, limit);
    }
    return rows;
  }

  /// Background revalidate: re-fetch and merge into the cache. Errors are
  /// swallowed — a failed background refresh must never surface to the UI (the
  /// cached data is already showing) nor wipe the cache.
  Future<void> _revalidate(
    String scope,
    Future<AppConversationsResult> Function() fetch,
  ) async {
    try {
      final result = await fetch();
      await _persist(scope, result);
    } catch (_) {
      // Best-effort; keep the existing cache on any failure.
    }
  }

  /// Writes a NON-EMPTY successful result by MERGING (upsert by `(account_id,
  /// id)`). An empty/failed result is left alone so a transient outage can't
  /// erase a good cache (see class doc).
  Future<void> _persist(String scope, AppConversationsResult result) async {
    if (result is! AppConversationsOk || result.items.isEmpty) return;
    final companions = result.items.map((c) => _toCompanion(scope, c)).toList();
    try {
      await _dao.upsertAll(companions).timeout(_cacheOpTimeout);
    } catch (_) {
      // Cache write failed (DB unavailable) — ignore; network result still
      // returned to the caller.
    }
  }

  AppConversation _decode(CacheConversation row) {
    try {
      final decoded = AppConversation.fromJson(jsonDecode(row.rawJson));
      if (decoded != null) return decoded;
    } catch (_) {
      // Corrupt raw_json → fall back to the denormalised columns below.
    }
    return AppConversation(
      id: row.id,
      title: row.title ?? 'Untitled chat',
      selectedRepository: row.selectedRepository,
      sandboxId: row.sandboxId,
      lastUpdatedAt: row.lastUpdatedAt,
    );
  }

  CacheConversationsCompanion _toCompanion(String scope, AppConversation c) {
    return CacheConversationsCompanion.insert(
      accountId: scope,
      id: c.id,
      selectedRepository: Value(c.selectedRepository),
      title: Value(c.title),
      status: Value(c.status.name),
      sandboxId: Value(c.sandboxId),
      lastUpdatedAt: Value(c.lastUpdatedAt),
      rawJson: jsonEncode(c.toJson()),
    );
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final conversationsRepositoryProvider = Provider<ConversationsRepository>((ref) {
  return ConversationsRepository(ref.watch(appDatabaseProvider));
});
