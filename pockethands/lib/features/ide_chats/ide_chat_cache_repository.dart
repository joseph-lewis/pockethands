// IdeChatCacheRepository — on-device, account-scoped cache of synced IDE chat
// transcripts (D4.1). Powers the "Continue in GoCode loads instantly + works
// offline" flow:
//
//   - The viewer ([ExternalIdeChatScreen]) reads cache-first so a
//     previously-opened IDE chat paints its transcript INSTANTLY (no network
//     round-trip), then fires a background fetch and upserts the fresh copy
//     (stale-while-revalidate). When the device is offline, the cached copy is
//     all we need — the transcript renders + "Continue in GoCode" can seed a
//     LOCAL-model turn with it.
//
// STORAGE: the long-defined [IdeChatCache] drift table (id, account_id, title,
// repo_key, transcript_json, updated_at, cached_at). The full [IdeChatDetail]
// is JSON-serialised into `transcript_json` so the read round-trips back to the
// exact same object the live fetch would have produced.
//
// ACCOUNT ISOLATION (AGENTS.md rule 3 / per-user isolation is non-negotiable):
// every read/write/delete is fenced by `account_id` via the [IdeChatCacheDao];
// account A can never read account B's cached IDE transcripts.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart' show Value;

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import 'ide_chats_service.dart';

/// Thin persistence wrapper over [IdeChatCacheDao]. No network — the screen
/// owns the live fetch and writes successes through [put].
class IdeChatCacheRepository {
  IdeChatCacheRepository(this._dao, {DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  final IdeChatCacheDao _dao;
  final DateTime Function() _now;

  /// Persist (insert or replace) a fetched transcript for [accountId]. The full
  /// [detail] is JSON-encoded into `transcript_json`; `updated_at` mirrors the
  /// server's value (falling back to now) so the most-recent row sorts first.
  Future<void> put(String accountId, IdeChatDetail detail) async {
    if (accountId.isEmpty || detail.externalChatId.isEmpty) return;
    final now = _now();
    await _dao.upsert(
      IdeChatCacheCompanion.insert(
        id: detail.externalChatId,
        accountId: accountId,
        title: Value(detail.title),
        repoKey: Value(detail.repoKey),
        transcriptJson: jsonEncode(detail.toJson()),
        updatedAt: detail.updatedAt ?? now,
        cachedAt: now,
      ),
    );
  }

  /// Read the cached transcript for [accountId] + [externalChatId], or null when
  /// not cached (first open / evicted) or the stored JSON is unreadable.
  Future<IdeChatDetail?> get(String accountId, String externalChatId) async {
    if (accountId.isEmpty || externalChatId.isEmpty) return null;
    final row = await _dao.getById(accountId, externalChatId);
    if (row == null) return null;
    try {
      final decoded = jsonDecode(row.transcriptJson);
      if (decoded is! Map<String, dynamic>) return null;
      return IdeChatDetail.fromJson(decoded);
    } catch (_) {
      // Corrupt / schema-drifted row → treat as a cache miss so the caller
      // falls back to a live fetch and re-caches a clean copy.
      return null;
    }
  }

  /// Remove one cached transcript ("delete my synced chats" / eviction).
  Future<void> remove(String accountId, String externalChatId) =>
      _dao.remove(accountId, externalChatId);
}

/// Process-wide repository, bound to the shared [appDatabaseProvider]'s
/// [IdeChatCacheDao]. Account scoping is applied per-call by the caller passing
/// [cacheScopeProvider]'s value (mirrors the other cache repositories).
final ideChatCacheRepositoryProvider = Provider<IdeChatCacheRepository>((ref) {
  return IdeChatCacheRepository(ref.watch(appDatabaseProvider).ideChatCacheDao);
});
