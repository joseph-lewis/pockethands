// LLM-profiles cache repository — part of the read-only-Settings vertical cache
// slice (PRD §4.2 / §5 T-C7, Issue #14). Lets the LLM-profiles list (and the
// model badge that reads the active profile) render OFFLINE with the user's
// last-known profiles, and gives an online open an instant first paint while the
// network revalidates. It sits between the profiles UI and [ProfilesService] so
// the public [ListProfilesResult] shape stays unchanged.
//
// PATTERN (the same cache-first + background-revalidate template as
// [ConversationsRepository], account-namespaced over cache_profiles +
// cache_active_profile):
//   1. No signed-in account (scope == null) → pass the network result straight
//      through, NEVER touching the cache (an unscoped write would leak across
//      accounts).
//   2. Warm cache → return the cached profiles + active-profile name IMMEDIATELY
//      (instant paint, the offline win) and kick a background network revalidate
//      that merges fresh rows into the cache for the next read.
//   3. Cold cache → await the network, persist a non-empty Ok result, return it
//      (so the first launch shows spinner → data).
//
// WHY MERGE (upsert), NOT replaceAll — the one deliberate divergence to keep
//   blast radius minimal: the profiles list IS the authoritative full set, so a
//   replaceAll would be more accurate, but it would require either a new DAO
//   "replace" method (touching app_database.dart → a drift codegen rerun) or a
//   delete-then-insert that races [setActiveProfile]. A best-effort cache can
//   tolerate a profile lingering after a server-side delete — TTL/LRU eviction
//   (T-C10) and the sign-out wipe reconcile it, exactly as ConversationsRepository
//   already does. Online reads always show the fresh server list; only the
//   OFFLINE list might briefly include a since-deleted profile.
//
// SAFETY INVARIANTS (identical to T-C4/T-C5/T-C6):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the ProfilesDao bakes in `WHERE account_id = ?`).
//   - NEVER WIPE A GOOD CACHE ON A FAILED FETCH: only a NON-EMPTY successful
//     [ListProfilesOk] is persisted. An offline/empty/typed-error fetch leaves
//     the cache untouched, so a transient outage can't erase last-known profiles.
//   - GRACEFUL DEGRADATION: every cache call is time-bounded + wrapped so a
//     wedged or unavailable SQLite cache silently falls back to network-only.
//   - NO SECRETS (guardrail 2): [LlmProfile] surfaces `api_key_set: bool`, never
//     the key value, so nothing secret is ever serialized into the blob.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import 'profiles_service.dart';

class ProfilesRepository {
  ProfilesRepository(this._db);

  final AppDatabase _db;

  ProfilesDao get _dao => _db.profilesDao;

  /// Hard upper bound on any single cache operation — see the sibling
  /// repositories. A wedged/slow SQLite open must never block the profiles UI.
  static const Duration _cacheOpTimeout = Duration(seconds: 2);

  /// Cache-first read of the LLM-profiles list (PRD §4.1 / T-C7).
  ///
  /// [scope] is the `account_id` (`github:<id>`) from `cacheScopeProvider`;
  /// `null` ⇒ nobody signed in → pure passthrough. [fetch] performs the network
  /// read and returns a typed [ListProfilesResult].
  ///
  /// [isOffline] (T-C8c) is the CONFIRMED-offline signal from
  /// `connectivityControllerProvider`. When true we serve cache-only and skip
  /// the network ENTIRELY (no background revalidate, no cold-cache fetch). It
  /// defaults to false so existing callers/tests keep network-first behaviour.
  Future<ListProfilesResult> read({
    required String? scope,
    required Future<ListProfilesResult> Function() fetch,
    bool isOffline = false,
  }) async {
    if (scope == null) return fetch();

    final List<LlmProfile> cached;
    final String? cachedActive;
    try {
      cached = await _readCache(scope).timeout(_cacheOpTimeout);
      cachedActive = await _dao.getActiveProfile(scope).timeout(_cacheOpTimeout);
    } catch (_) {
      // Cache unavailable → behave exactly like the old network-only provider.
      return fetch();
    }

    if (cached.isNotEmpty) {
      // SWR: serve cache now, refresh the cache in the background for next read.
      // OFFLINE (T-C8c): skip the revalidate — no network to hit.
      if (!isOffline) unawaited(_revalidate(scope, fetch));
      return ListProfilesOk(profiles: cached, activeProfile: cachedActive);
    }

    // Cold cache, OFFLINE (T-C8c): nothing cached and no network — return an
    // empty cache-only result (the last-known active profile, if any) instead
    // of awaiting a doomed fetch.
    if (isOffline) {
      return ListProfilesOk(
        profiles: const <LlmProfile>[],
        activeProfile: cachedActive,
      );
    }

    // Cold cache: await the network so the UI shows a spinner, not an empty
    // list. Persist in the BACKGROUND — the result is already in hand.
    final result = await fetch();
    unawaited(_persist(scope, result));
    return result;
  }

  /// T-C11 bootstrap warm-up (PRD §5). Opens the cache DB and pulls this
  /// account's cached LLM profiles + active-profile pointer into memory during
  /// app launch so the first SWR [read] (the model badge / profiles list) hits
  /// an already-open, warm DB — Home/the chat model badge paint the active
  /// profile from cache on the first frame. Best-effort + time-bounded + never
  /// throws; returns the number of cached profiles warmed (0 when cold/unavailable).
  Future<int> warm(String scope) async {
    try {
      final rows = await _readCache(scope).timeout(_cacheOpTimeout);
      // Warm the tiny active-profile pointer the model badge reads, too.
      await _dao.getActiveProfile(scope).timeout(_cacheOpTimeout);
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  Future<List<LlmProfile>> _readCache(String scope) async {
    final rows = await _dao.getForAccount(scope);
    final out = <LlmProfile>[];
    for (final row in rows) {
      out.add(_decode(row));
    }
    return out;
  }

  /// Background revalidate: re-fetch and merge into the cache. Errors are
  /// swallowed — a failed background refresh must never surface to the UI (the
  /// cached data is already showing) nor wipe the cache.
  Future<void> _revalidate(
    String scope,
    Future<ListProfilesResult> Function() fetch,
  ) async {
    try {
      final result = await fetch();
      await _persist(scope, result);
    } catch (_) {
      // Best-effort; keep the existing cache on any failure.
    }
  }

  /// Writes a NON-EMPTY successful result by MERGING (upsert by `(account_id,
  /// name)`) and records the active-profile name when present. An empty/failed
  /// result is left alone so a transient outage can't erase a good cache.
  Future<void> _persist(String scope, ListProfilesResult result) async {
    if (result is! ListProfilesOk || result.profiles.isEmpty) return;
    final companions =
        result.profiles.map((p) => _toCompanion(scope, p)).toList();
    try {
      await _dao.upsertAll(companions).timeout(_cacheOpTimeout);
      final active = result.activeProfile;
      if (active != null && active.isNotEmpty) {
        await _dao.setActiveProfile(scope, active).timeout(_cacheOpTimeout);
      }
    } catch (_) {
      // Cache write failed (DB unavailable) — ignore; result already returned.
    }
  }

  LlmProfile _decode(CacheProfile row) {
    try {
      final decoded = LlmProfile.fromJson(jsonDecode(row.rawJson));
      if (decoded != null) return decoded;
    } catch (_) {
      // Corrupt raw_json → fall back to the denormalised name column below.
    }
    return LlmProfile(name: row.name);
  }

  CacheProfilesCompanion _toCompanion(String scope, LlmProfile p) {
    return CacheProfilesCompanion.insert(
      accountId: scope,
      name: p.name,
      rawJson: jsonEncode(p.toJson()),
    );
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final profilesRepositoryProvider = Provider<ProfilesRepository>((ref) {
  return ProfilesRepository(ref.watch(appDatabaseProvider));
});
