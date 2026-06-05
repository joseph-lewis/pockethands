// Bootstrap cache warm-up (PRD §5 T-C11, Issue #14).
//
// On launch, right after the AuthController resolves to an already-signed-in
// account (see app.dart `_GoCodeAppState.initState`), this proactively opens the
// drift cache DB and pulls the MOST-USED caches — recent chats, projects, and
// the active LLM profile — into memory while the splash is still up. The
// dominant cold-launch cost of the first cache read is the SQLite open
// (path_provider + file open + first page reads); paying it during splash means
// Home's first stale-while-revalidate read hits an already-open, warm DB and
// paints from cache on the very first frame — no cold-open spinner (PRD §9 DoD
// "Navigation visibly snappier on warm cache", "no spinners when cache present").
//
// SAFETY (same family as the cache repositories + CacheMaintenance):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every warm is scoped to the active
//     [accountId]; each repository's `warm` reads `WHERE account_id = ?` only.
//   - NON-BLOCKING: fire-and-forget off the launch path. Each repo `warm` is
//     individually time-bounded and swallows its own errors, so a wedged/cold
//     cache can never block or crash app startup — it just warms nothing.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/conversations/profiles_repository.dart';
import '../../features/projects/conversations_repository.dart';
import '../../features/projects/repositories_repository.dart';

/// Per-cache counts of the rows pulled into memory by [CacheWarmer.warm].
/// Returned so the launch path can log a one-line warm summary for the perf
/// measurement (PRD §5 T-C11 "measure with a simple stopwatch/log") and so the
/// unit test can assert exactly what was warmed.
class CacheWarmResult {
  const CacheWarmResult({
    required this.conversations,
    required this.repositories,
    required this.profiles,
  });

  /// The all-zero result for the no-op path (nobody signed in).
  static const CacheWarmResult empty =
      CacheWarmResult(conversations: 0, repositories: 0, profiles: 0);

  final int conversations;
  final int repositories;
  final int profiles;

  /// Total cached rows warmed across all three caches.
  int get total => conversations + repositories + profiles;

  @override
  String toString() => 'CacheWarmResult(conversations: $conversations, '
      'repositories: $repositories, profiles: $profiles)';
}

class CacheWarmer {
  CacheWarmer({
    required ConversationsRepository conversations,
    required RepositoriesRepository repositories,
    required ProfilesRepository profiles,
  })  : _conversations = conversations,
        _repositories = repositories,
        _profiles = profiles;

  final ConversationsRepository _conversations;
  final RepositoriesRepository _repositories;
  final ProfilesRepository _profiles;

  /// Warm the recent-chats, projects, and active-profile caches for [accountId].
  ///
  /// A null/empty scope (nobody signed in) is a pure no-op → [CacheWarmResult.empty].
  /// The three warms run CONCURRENTLY (one shared DB open) and each swallows its
  /// own errors, so this never throws and never blocks the launch path beyond the
  /// repositories' own cache-op timeout.
  Future<CacheWarmResult> warm(String? accountId) async {
    if (accountId == null || accountId.isEmpty) return CacheWarmResult.empty;
    final counts = await Future.wait<int>([
      _conversations.warm(accountId),
      _repositories.warm(accountId),
      _profiles.warm(accountId),
    ]);
    return CacheWarmResult(
      conversations: counts[0],
      repositories: counts[1],
      profiles: counts[2],
    );
  }
}

/// Riverpod-injectable singleton, built on the same cache repositories Home
/// reads through (so warming opens the EXACT process-wide [appDatabaseProvider]
/// the providers later query). The launch path (app.dart) reads this.
final cacheWarmerProvider = Provider<CacheWarmer>((ref) {
  return CacheWarmer(
    conversations: ref.watch(conversationsRepositoryProvider),
    repositories: ref.watch(repositoriesRepositoryProvider),
    profiles: ref.watch(profilesRepositoryProvider),
  );
});
