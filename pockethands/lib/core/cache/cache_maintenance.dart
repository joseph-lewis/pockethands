// Cache lifecycle maintenance (PRD §4.4 "TTL / eviction" + §5 T-C10, Issue #14).
//
// Two responsibilities, both keyed to the cardinal per-user isolation rule
// (AGENTS.md rule 3): every operation is scoped `WHERE account_id = ?` so it can
// only ever touch the named account's rows.
//
//   1. [wipeAccount] — on sign-out, delete that account's rows from EVERY cache
//      table + the outbox + the namespaced `cache_meta` sync bookkeeping keys.
//      This is the durable other half of account-switch isolation: switching
//      accounts is already safe because the active scope changes and the other
//      account's rows are simply never queried (T-C3), but a full SIGN-OUT must
//      additionally erase the cache so re-launching offline shows onboarding —
//      never the previous user's stale chats (PRD §4.4 / §5 T-C10 "Verify").
//
//   2. [evictStaleAndOverflow] — run opportunistically on launch to bound DB
//      growth (PRD R5). TTL: drop cached content older than [kCacheTtl] (7d).
//      LRU caps: keep only the newest [kMaxConversations] conversations and
//      [kMaxEvents] events per account (evict oldest `cached_at`). The outbox is
//      NEVER evicted here — it is a durable outgoing queue, not cached content.
//
// Every method swallows drift errors (graceful degradation, same family as the
// cache repositories): a wedged/unavailable cache must never crash sign-out or
// app launch.
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';

/// PRD §4.4: default content TTL. Cached rows older than this are evicted on
/// launch — the cache is best-effort, not a system of record.
const Duration kCacheTtl = Duration(days: 7);

/// PRD §4.4: per-account LRU cap on cached conversations (~2000).
const int kMaxConversations = 2000;

/// PRD §4.4: per-account LRU cap on cached events (~20000).
const int kMaxEvents = 20000;

class CacheMaintenance {
  CacheMaintenance(this._db);

  final AppDatabase _db;

  /// Sign-out wipe (PRD §5 T-C10). Deletes [accountId]'s rows from every cache
  /// table, the outbox, and the namespaced `cache_meta` sync keys, inside one
  /// transaction so a partial wipe can't leave a half-erased cache. A null/empty
  /// scope is a pure no-op; a DB error is swallowed (best-effort). Never throws.
  Future<void> wipeAccount(String? accountId) async {
    if (accountId == null || accountId.isEmpty) return;
    try {
      await _db.transaction(() async {
        await _db.conversationsDao.deleteForAccount(accountId);
        await _db.repositoriesDao.deleteForAccount(accountId);
        await _db.eventsDao.deleteForAccount(accountId);
        await _db.profilesDao.deleteForAccount(accountId);
        await _db.settingsDao.deleteForAccount(accountId);
        await _db.outboxDao.deleteForAccount(accountId);
        // `cache_meta` has no account_id column — per-account sync bookkeeping
        // lives under namespaced keys `sync:<account_id>:<scope>` (see
        // app_database.dart CacheMeta). Erase those too so no trace remains.
        await (_db.delete(_db.cacheMeta)
              ..where((t) => t.key.like('sync:$accountId:%')))
            .go();
      });
    } catch (_) {
      // Best-effort — a wedged cache must not block sign-out. The active pointer
      // is already cleared by the account store, so the user is signed out
      // regardless; the stale rows (if any survived) stay invisible because the
      // scope no longer matches, and the next successful wipe/eviction clears
      // them.
    }
  }

  /// Opportunistic launch-time eviction for [accountId] (PRD §4.4 / §5 T-C10).
  /// TTL-drops content older than [kCacheTtl] then enforces the conversation /
  /// event LRU caps. [now] is injectable for tests. Never throws.
  Future<void> evictStaleAndOverflow(String? accountId, {DateTime? now}) async {
    if (accountId == null || accountId.isEmpty) return;
    final cutoff = (now ?? DateTime.now()).subtract(kCacheTtl);
    try {
      await _evictTtl(accountId, cutoff);
      await _capConversations(accountId);
      await _capEvents(accountId);
    } catch (_) {
      // Best-effort — eviction is a space optimisation, never correctness.
    }
  }

  /// TTL pass: delete cached CONTENT older than [cutoff] for [accountId]. The
  /// outbox (a durable outgoing queue) and the tiny active-profile pointer are
  /// deliberately exempt.
  Future<void> _evictTtl(String accountId, DateTime cutoff) async {
    await (_db.delete(_db.cacheConversations)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
    await (_db.delete(_db.cacheRepositories)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
    await (_db.delete(_db.cacheEvents)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
    await (_db.delete(_db.cacheProfiles)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
    await (_db.delete(_db.cacheSettings)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
  }

  /// LRU cap on conversations: keep the newest [kMaxConversations] by
  /// `cached_at`, delete the rest. Reads only the `cached_at` of the boundary
  /// row (not every blob) so a large cache stays cheap to trim.
  Future<void> _capConversations(String accountId) async {
    final cutoff = await _nthNewestCachedAt(
      _db.cacheConversations,
      _db.cacheConversations.accountId,
      _db.cacheConversations.cachedAt,
      accountId,
      kMaxConversations,
    );
    if (cutoff == null) return;
    await (_db.delete(_db.cacheConversations)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
  }

  /// LRU cap on events: keep the newest [kMaxEvents] by `cached_at`.
  Future<void> _capEvents(String accountId) async {
    final cutoff = await _nthNewestCachedAt(
      _db.cacheEvents,
      _db.cacheEvents.accountId,
      _db.cacheEvents.cachedAt,
      accountId,
      kMaxEvents,
    );
    if (cutoff == null) return;
    await (_db.delete(_db.cacheEvents)
          ..where((t) =>
              t.accountId.equals(accountId) &
              t.cachedAt.isSmallerThanValue(cutoff)))
        .go();
  }

  /// Returns the `cached_at` of the [cap]-th newest row for [accountId] in
  /// [table], or `null` when the account holds `<= cap` rows (nothing to trim).
  /// Rows with `cached_at == cutoff` are KEPT by the callers (they delete
  /// strictly-older rows), so the effective cap is "~[cap]" — boundary ties may
  /// keep a few extra, but an older row is never kept over a newer one.
  Future<DateTime?> _nthNewestCachedAt<T extends HasResultSet, R>(
    ResultSetImplementation<T, R> table,
    GeneratedColumn<String> accountIdColumn,
    GeneratedColumn<DateTime> cachedAtColumn,
    String accountId,
    int cap,
  ) async {
    final query = _db.selectOnly(table)
      ..addColumns([cachedAtColumn])
      ..where(accountIdColumn.equals(accountId))
      ..orderBy([OrderingTerm(expression: cachedAtColumn, mode: OrderingMode.desc)])
      ..limit(1, offset: cap - 1);
    final row = await query.getSingleOrNull();
    return row?.read(cachedAtColumn);
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider]
/// (same wiring as the cache repositories). The sign-out wipe (app.dart) and the
/// launch-time eviction read this.
final cacheMaintenanceProvider = Provider<CacheMaintenance>((ref) {
  return CacheMaintenance(ref.watch(appDatabaseProvider));
});
