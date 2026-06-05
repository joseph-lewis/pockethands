// Chat transcript (events) cache repository — the THIRD vertical cache slice
// (PRD §4.2 / §5 T-C6, Issue #14). It lets a previously-viewed chat open
// OFFLINE with its full last-known transcript (prompts + AI responses) and
// gives an online open an instant first paint while the 2s poll revalidates.
//
// WHY THIS ONE DIVERGES FROM T-C4/T-C5 (which sit behind a FutureProvider):
//   The chat transcript is push-based, not pull-based. [ChatEventsController]
//   already polls `events/search` every 2s and merges batches into its own
//   StateNotifier. So this repository is NOT a read()-through wrapper that the
//   UI awaits — it's a pair of best-effort side helpers the controller calls:
//     - [cached]   → seed the transcript from drift on screen open (the offline
//                    + perf win), fired in parallel with the first poll so
//                    whichever returns first paints, and the poll's fresh
//                    events take precedence by id on merge.
//     - [persist]  → after every successful poll, write the full chronological
//                    transcript back to `cache_events` for next time.
//
//   Because the controller never BLOCKS on the cache (the poll runs
//   independently), these helpers are deliberately Timer-free: a slow or
//   unavailable SQLite open just means "no cache head-start this open", never a
//   stalled chat. (Contrast [ConversationsRepository], whose read() IS awaited
//   in a provider build and therefore time-bounds every cache op.)
//
// SAFETY INVARIANTS (identical to T-C4/T-C5):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the EventsDao bakes in `WHERE account_id = ?`). A
//     null scope (signed out) is a pure no-op — NEVER an unscoped query.
//   - NEVER WIPE A GOOD CACHE: [persist] ignores an empty event list, so a poll
//     that returned nothing (or an offline failure that surfaced no events)
//     can't erase a previously-cached transcript.
//   - GRACEFUL DEGRADATION: every drift call is wrapped so a wedged/unavailable
//     cache silently degrades to "no cache" — the cache is best-effort, never a
//     hard dependency of the chat screen.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import 'event.dart';

class EventsRepository {
  EventsRepository(this._db);

  final AppDatabase _db;

  EventsDao get _dao => _db.eventsDao;

  /// Read the cached transcript for [conversationId], ordered by `seq`
  /// (chronological). Returns an empty list when nobody is signed in
  /// ([scope] == null), the cache is cold, or the DB is unavailable — it never
  /// throws, so the caller can `unawaited` it without a guard.
  Future<List<ConversationEvent>> cached({
    required String? scope,
    required String conversationId,
  }) async {
    if (scope == null) return const <ConversationEvent>[];
    try {
      final rows = await _dao.getForConversation(scope, conversationId);
      final out = <ConversationEvent>[];
      for (final row in rows) {
        final e = _decode(row);
        if (e != null) out.add(e);
      }
      return out;
    } catch (_) {
      // Cache unavailable (DB couldn't open / query failed) → behave as cold.
      return const <ConversationEvent>[];
    }
  }

  /// Persist the FULL chronological server-event transcript for
  /// [conversationId]. Rows are written with `seq = list index` so [cached]
  /// returns them in the same order. Pass ONLY canonical server events — never
  /// optimistic/pending bubbles (those are transient + not server-authoritative
  /// and must not leak into the offline transcript). An empty list is a no-op
  /// (never wipes a good cache; see class doc).
  Future<void> persist({
    required String? scope,
    required String conversationId,
    required List<ConversationEvent> events,
  }) async {
    if (scope == null || events.isEmpty) return;
    final companions = <CacheEventsCompanion>[];
    for (var i = 0; i < events.length; i++) {
      final e = events[i];
      companions.add(
        CacheEventsCompanion.insert(
          accountId: scope,
          conversationId: conversationId,
          eventId: e.id,
          seq: i,
          rawJson: jsonEncode(e.toJson()),
        ),
      );
    }
    try {
      await _dao.upsertAll(companions);
    } catch (_) {
      // Cache write failed (DB unavailable) — ignore; the live transcript is
      // already in the controller's state.
    }
  }

  ConversationEvent? _decode(CacheEvent row) {
    try {
      return ConversationEvent.fromJson(jsonDecode(row.rawJson));
    } catch (_) {
      // Corrupt raw_json → drop the row rather than crash the transcript.
      return null;
    }
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final eventsRepositoryProvider = Provider<EventsRepository>((ref) {
  return EventsRepository(ref.watch(appDatabaseProvider));
});
