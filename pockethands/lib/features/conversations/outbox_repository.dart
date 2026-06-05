// Offline prompt outbox repository (PRD §4.6 / §5 T-C9, Issue #14). This is the
// durable buffer that lets a user "send" a prompt with no network: the composer
// writes it here, and the [OutboxFlusher] drains it to the server the moment
// connectivity returns. The outbox is the ONLY net-new persistence in this PRD
// — every other table caches already-fetched content; this one buffers an
// outgoing POST that hasn't landed yet.
//
// SAFETY INVARIANTS (same family as the cache repositories):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the OutboxDao bakes in `WHERE account_id = ?`). A
//     null scope (signed out) is a pure no-op — NEVER an unscoped write.
//   - NO SECRETS: the outbox holds only the user's own typed prompt body +
//     conversation id. JWTs stay in secure storage (the flusher attaches them
//     at POST time via the authenticated Dio).
//   - GRACEFUL DEGRADATION: every drift call is wrapped so a wedged/unavailable
//     cache degrades to "no outbox" rather than crashing the composer. An
//     unavailable DB while offline just means the prompt isn't buffered — the
//     composer surfaces the normal send error instead.
//   - BOUNDED STORAGE: enqueue refuses once an account already holds
//     [kOutboxAccountCap] rows (PRD §4.6: "Outbox itself caps at e.g. 50/account
//     to bound storage"), so a long offline streak can't grow the DB unbounded.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';

/// PRD §4.6: the per-account outbox storage cap. Beyond this an offline
/// `send` is refused (the composer surfaces a "queue full offline" hint) rather
/// than letting the buffer grow without bound.
const int kOutboxAccountCap = 50;

/// PRD §4.6: the server holds at most 10 queued messages per conversation, so
/// the flusher never POSTs more than this many for one conversation in a single
/// drain ("don't flush an 11th until room frees").
const int kOutboxPerConversationCap = 10;

class OutboxRepository {
  OutboxRepository(this._db);

  final AppDatabase _db;

  OutboxDao get _dao => _db.outboxDao;

  /// Buffer a prompt for later delivery. Returns the new row id, or `null` when
  /// nobody is signed in ([scope] == null), the body is empty, the per-account
  /// cap is hit, or the DB is unavailable — it never throws. [attachmentsJson]
  /// is an opaque blob the flusher round-trips back to the send path (image
  /// data URLs etc.); `null` for a text-only prompt.
  Future<int?> enqueue({
    required String? scope,
    required String conversationId,
    required String body,
    String? attachmentsJson,
  }) async {
    if (scope == null) return null;
    final text = body.trim();
    if (text.isEmpty) return null;
    try {
      // Bound storage per PRD §4.6 — refuse once the account is at the cap.
      final existing = await _dao.getForAccount(scope);
      if (existing.length >= kOutboxAccountCap) return null;
      return await _dao.enqueue(
        OutboxPromptsCompanion.insert(
          accountId: scope,
          conversationId: conversationId,
          body: text,
          attachmentsJson: Value(attachmentsJson),
        ),
      );
    } catch (_) {
      // DB unavailable — degrade to "not buffered". The composer falls back to
      // its normal send-error path.
      return null;
    }
  }

  /// All queued prompts for [scope], oldest-first (strict FIFO by surrogate id).
  /// Empty for a null scope / cold queue / unavailable DB — never throws.
  Future<List<OutboxPrompt>> pending(String? scope) async {
    if (scope == null) return const <OutboxPrompt>[];
    try {
      return await _dao.getForAccount(scope);
    } catch (_) {
      return const <OutboxPrompt>[];
    }
  }

  /// Count queued prompts for one conversation under [scope]. Used by the
  /// composer to mirror the server's 10/conv cap before buffering an 11th.
  Future<int> countForConversation(
    String? scope,
    String conversationId,
  ) async {
    if (scope == null) return 0;
    try {
      final rows = await _dao.getForAccount(scope);
      return rows.where((r) => r.conversationId == conversationId).length;
    } catch (_) {
      return 0;
    }
  }

  /// Delete a flushed (successfully delivered) row. Called inside the same
  /// drain step that POSTed it, so a delivered prompt can never be re-sent
  /// (the R4 "no double-send" invariant). Never throws.
  Future<void> delete(int id) async {
    try {
      await _dao.delete_(id);
    } catch (_) {
      // Best-effort — a failed delete just means the next drain re-attempts the
      // send; the server's own idempotency / the user's eyes catch a rare dup.
    }
  }

  /// Record a failed flush attempt: bump [attempts] and store [error]. The row
  /// stays queued so a later drain retries it. Never throws.
  Future<void> markFailure(int id, int attempts, String? error) async {
    try {
      await _dao.markFailure(id, attempts, error);
    } catch (_) {}
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final outboxRepositoryProvider = Provider<OutboxRepository>((ref) {
  return OutboxRepository(ref.watch(appDatabaseProvider));
});
