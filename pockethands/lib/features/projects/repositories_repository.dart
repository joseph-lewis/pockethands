// Projects (git repositories) cache repository — the FIRST vertical cache slice
// (PRD §4.2 / §5 T-C4, Issue #14). It sits between the Riverpod search providers
// and [GitRepositoriesService], owning the cache+network orchestration so the
// public provider shapes (`AsyncValue<GitRepositoriesResult>`) stay unchanged.
//
// PATTERN (this is the template the later domains copy — T-C5…T-C7): cache-first
// with background revalidate, account-namespaced.
//   1. No signed-in account (scope == null) OR a live search query → pass the
//      network result straight through, NEVER touching the cache (an unscoped
//      write would leak across accounts; offline search is non-goal N4).
//   2. Warm cache → return the cached rows IMMEDIATELY (instant paint, the perf
//      + offline win) and kick a background network revalidate that rewrites the
//      cache for the NEXT read (the existing 2-min home refresh / pull-to-refresh
//      re-reads it).
//   3. Cold cache → await the network, persist a non-empty result, return it
//      (so first launch shows spinner → data).
//
// SAFETY INVARIANTS:
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the DAO bakes in `WHERE account_id = ?`).
//   - NEVER WIPE A GOOD CACHE ON A FAILED FETCH: we only persist a NON-EMPTY
//     result. `searchAllLinkedProviders` swallows per-provider errors and
//     returns `[]` when fully offline; an empty result is therefore
//     indistinguishable from "offline" today (connectivity gating is T-C8), so
//     it must never overwrite real cached rows.
//   - GRACEFUL DEGRADATION: if the SQLite cache can't open (e.g. a test
//     environment with no path_provider, or disk pressure), every cache call is
//     wrapped so the repository silently falls back to network-only — the cache
//     is best-effort, never a hard dependency.
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import 'git_repositories_service.dart';
import 'repository.dart';

class RepositoriesRepository {
  RepositoriesRepository(this._db);

  final AppDatabase _db;

  RepositoriesDao get _dao => _db.repositoriesDao;

  /// Hard upper bound on any single cache operation (open + query/write). The
  /// cache is best-effort: if SQLite can't OPEN or RESPOND within this window
  /// (a wedged filesystem, disk pressure, or — in widget tests — a
  /// `path_provider` platform channel with no handler that never replies), we
  /// must NOT let it block the UI. A slow/hung open falls back to network-only;
  /// the open keeps warming in the background so the NEXT read hits cache. This
  /// turns the documented "never a hard dependency" invariant from
  /// error-handling (a throw is caught) into liveness-handling (a hang is
  /// bounded) — a future that never completes is just another way the cache can
  /// be unavailable.
  static const Duration _cacheOpTimeout = Duration(seconds: 2);

  /// Cache-first read of the repo list (PRD §4.2 / T-C4).
  ///
  /// [scope] is the `account_id` (`github:<id>`) from `cacheScopeProvider`;
  /// `null` ⇒ nobody signed in → pure passthrough. [fetch] performs the network
  /// read and returns a typed [GitRepositoriesResult]. [cacheable] is false for
  /// a non-empty search query (live search is not cached). [replaceAll] (true for
  /// the canonical all-providers/empty-query read) atomically swaps the WHOLE
  /// account cache so the offline project COUNT mirrors the last good fetch;
  /// otherwise rows are merged (single-provider chip never nukes siblings).
  /// [providerFilter] (non-null for the single-provider chip) scopes cache reads
  /// to one provider's rows.
  ///
  /// [isOffline] (T-C8c) is the CONFIRMED-offline signal from
  /// `connectivityControllerProvider`. When true we serve cache-only and skip
  /// the network ENTIRELY (no background revalidate, no cold-cache fetch) so an
  /// offline read never blocks on a doomed request — it returns the cached rows
  /// instantly, or an empty result if the cache is cold. It defaults to false so
  /// every existing caller (and the unit tests) keep the network-first
  /// behaviour; only `unknown` collapses to online, never the reverse.
  Future<GitRepositoriesResult> read({
    required String? scope,
    required Future<GitRepositoriesResult> Function() fetch,
    bool cacheable = true,
    bool replaceAll = false,
    String? providerFilter,
    bool isOffline = false,
  }) async {
    if (scope == null || !cacheable) return fetch();

    final List<CacheRepository> cached;
    try {
      cached = await _readCache(scope, providerFilter).timeout(_cacheOpTimeout);
    } catch (_) {
      // Cache unavailable (DB couldn't open, or didn't respond within
      // [_cacheOpTimeout]) → behave exactly like the old network-only provider.
      return fetch();
    }

    if (cached.isNotEmpty) {
      // SWR: serve cache now, refresh the cache in the background for next read.
      // OFFLINE (T-C8c): skip the revalidate — there's no network to hit, and a
      // doomed fetch would just churn. The cache already has what we serve.
      if (!isOffline) unawaited(_revalidate(scope, fetch, replaceAll));
      return GitRepositoriesOk(cached.map(_decode).toList());
    }

    // Cold cache, OFFLINE (T-C8c): nothing cached and no network — return an
    // empty cache-only result instead of awaiting a doomed fetch (avoids the
    // spinner-to-timeout jank §5 T-C8 calls out).
    if (isOffline) return const GitRepositoriesOk([]);

    // Cold cache: await the network so the UI shows a spinner, not an empty
    // list. Persist in the BACKGROUND — the network result is already in hand,
    // so the caller must never wait on (and a hung DB write must never block)
    // the cache write.
    final result = await fetch();
    unawaited(_persist(scope, result, replaceAll));
    return result;
  }

  /// T-C11 bootstrap warm-up (PRD §5). Opens the cache DB and pulls this
  /// account's cached projects into memory during app launch so the first SWR
  /// [read] on Home/Projects hits an already-open, warm DB (no cold-open
  /// spinner) — the dominant cold-launch cost is the SQLite open, so doing it
  /// during splash lets Home paint the project count/list from cache on the
  /// first frame. Best-effort + time-bounded + never throws; returns the number
  /// of cached rows warmed (0 when the cache is cold or unavailable).
  Future<int> warm(String scope) async {
    try {
      final rows = await _readCache(scope, null).timeout(_cacheOpTimeout);
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  Future<List<CacheRepository>> _readCache(
    String scope,
    String? providerFilter,
  ) async {
    final rows = await _dao.getForAccount(scope);
    if (providerFilter == null) return rows;
    return rows.where((r) => r.gitProvider == providerFilter).toList();
  }

  /// Background revalidate: re-fetch and rewrite the cache. Errors are swallowed
  /// — a failed background refresh must never surface to the UI (the cached data
  /// is already showing) nor wipe the cache.
  Future<void> _revalidate(
    String scope,
    Future<GitRepositoriesResult> Function() fetch,
    bool replaceAll,
  ) async {
    try {
      final result = await fetch();
      await _persist(scope, result, replaceAll);
    } catch (_) {
      // Best-effort; keep the existing cache on any failure.
    }
  }

  /// Writes a NON-EMPTY successful result. An empty/failed result is left alone
  /// so a transient outage can't erase a good cache (see class doc).
  Future<void> _persist(
    String scope,
    GitRepositoriesResult result,
    bool replaceAll,
  ) async {
    if (result is! GitRepositoriesOk || result.items.isEmpty) return;
    final companions = result.items.map((r) => _toCompanion(scope, r)).toList();
    try {
      if (replaceAll) {
        // Atomic swap — drift commits the txn once, so a watcher never observes
        // the intermediate empty state, and the project count stays exact.
        await _db.transaction(() async {
          await _dao.deleteForAccount(scope);
          await _dao.upsertAll(companions);
        }).timeout(_cacheOpTimeout);
      } else {
        await _dao.upsertAll(companions).timeout(_cacheOpTimeout);
      }
    } catch (_) {
      // Cache write failed (DB unavailable) — ignore; network result still
      // returned to the caller.
    }
  }

  Repository _decode(CacheRepository row) {
    try {
      final decoded = Repository.fromJson(jsonDecode(row.rawJson));
      if (decoded != null) return decoded;
    } catch (_) {
      // Corrupt raw_json → fall back to the denormalised columns below.
    }
    return Repository(
      fullName: row.fullName,
      gitProvider: row.gitProvider,
      isPrivate: row.isPrivate ?? false,
      description: row.description,
    );
  }

  CacheRepositoriesCompanion _toCompanion(String scope, Repository r) {
    return CacheRepositoriesCompanion.insert(
      accountId: scope,
      gitProvider: r.gitProvider,
      fullName: r.fullName,
      isPrivate: Value(r.isPrivate),
      description: Value(r.description),
      rawJson: jsonEncode(r.toJson()),
    );
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final repositoriesRepositoryProvider = Provider<RepositoriesRepository>((ref) {
  return RepositoriesRepository(ref.watch(appDatabaseProvider));
});
