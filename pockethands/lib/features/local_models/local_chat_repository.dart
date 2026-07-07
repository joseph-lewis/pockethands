// Offline-Ask PRD §4.7 / G4 / T-L6 — local-chat persistence FOUNDATION.
//
// Local chats "look server-backed, but never sync". This repository is the
// pure-Dart/drift persistence core that makes a local chat:
//   - persist on-device (account-namespaced `local_conversations`/`local_events`
//     tables that PARALLEL the server cache tables), and
//   - hydrate on reopen (the transcript is read back ordered by `seq`), so a
//     local chat "resumes exactly like a cached server chat" (PRD §4.7).
//
// STRUCTURAL "NEVER SYNC" GUARANTEE (PRD §3 N3 / §6.5 rule 5). This repository
// depends ONLY on the two local-chat DAOs (drift). It holds NO `Dio`, NO
// `GitOpsApi`, NO outbox — there is, by construction, no code path from a local
// chat to the server. Local conversations live in their OWN tables and never
// touch [CacheConversations]/[OutboxPrompts], so they can never be POSTed or
// flushed. A unit test asserts a local conversation is invisible to the
// server-cache `ConversationsDao`.
//
// ACCOUNT ISOLATION (PRD §6.4 / G8). Every operation is account-scoped; the
// DAOs bake `WHERE account_id = ?` into every read/delete so two accounts on one
// device never see each other's local chats. A red-on-leak test guards it.
//
// SCOPE: this is the persistence FOUNDATION only. The chat-list UI union + the
// "On-device" chip rendering + opening a `local:` conversation into the local
// lane are wired in a follow-up slice (they touch the shared chat-list surface);
// the on-device inference that PRODUCES local turns is the native engine
// (T-L5b). This file is additive and does not touch the server flow.

import 'dart:math' show max;

import 'package:drift/drift.dart' show Value;

import '../../core/cache/app_database.dart';

/// Pure-drift persistence for on-device ("local") chats. No network of any kind.
class LocalChatRepository {
  LocalChatRepository(
    this._conversations,
    this._events, {
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final LocalConversationsDao _conversations;
  final LocalEventsDao _events;
  final DateTime Function() _now;

  /// All local conversation ids carry this prefix so they can NEVER collide with
  /// a server conversation id (PRD §4.7 / §8 risk table).
  static const String localIdPrefix = 'local:';

  /// True iff [id] is a local-chat id (`local:`-prefixed).
  static bool isLocalId(String id) => id.startsWith(localIdPrefix);

  /// Normalize [rawId] to a local id: returns it unchanged if already prefixed,
  /// otherwise prepends [localIdPrefix]. Empty/whitespace ids are rejected.
  static String ensureLocalId(String rawId) {
    final trimmed = rawId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(rawId, 'rawId', 'local chat id must be non-empty');
    }
    return isLocalId(trimmed) ? trimmed : '$localIdPrefix$trimmed';
  }

  /// Create (or update the metadata of) a local conversation. [id] is normalized
  /// to a `local:` id. Returns the normalized id so callers can use it as the
  /// stable conversation key.
  Future<String> startConversation({
    required String accountId,
    required String id,
    String? repoKey,
    String? title,
    String? modelId,
    String? rawJson,
  }) async {
    final localId = ensureLocalId(id);
    final existing = await _conversations.getById(accountId, localId);
    final now = _now();
    await _conversations.upsert(
      LocalConversationsCompanion.insert(
        accountId: accountId,
        id: localId,
        repoKey: Value(repoKey),
        title: Value(title),
        modelId: Value(modelId),
        rawJson: Value(rawJson),
        // Preserve the original createdAt on metadata updates; only bump on first
        // insert. updatedAt always reflects the latest write.
        createdAt: Value(existing?.createdAt ?? now),
        updatedAt: Value(now),
      ),
    );
    return localId;
  }

  /// Append one transcript turn (user ask / model answer / tool trace) to a
  /// local conversation and bump the conversation's `updatedAt` so it sorts to
  /// the top of the list. [conversationId] is normalized to a `local:` id.
  Future<void> appendTurn({
    required String accountId,
    required String conversationId,
    required String eventId,
    required int seq,
    required String role,
    required String content,
  }) async {
    final localId = ensureLocalId(conversationId);
    final now = _now();
    await _events.upsert(
      LocalEventsCompanion.insert(
        accountId: accountId,
        conversationId: localId,
        eventId: eventId,
        seq: seq,
        role: role,
        content: content,
        createdAt: Value(now),
      ),
    );
    // Touch the conversation so the list reflects activity (hydrate-friendly).
    final conv = await _conversations.getById(accountId, localId);
    if (conv != null) {
      await _conversations.upsert(
        LocalConversationsCompanion.insert(
          accountId: accountId,
          id: localId,
          repoKey: Value(conv.repoKey),
          title: Value(conv.title),
          modelId: Value(conv.modelId),
          rawJson: Value(conv.rawJson),
          createdAt: Value(conv.createdAt),
          updatedAt: Value(now),
        ),
      );
    }
  }

  /// Append a user ask + model answer as ONE atomic unit (drift transaction), so
  /// a failure persisting the assistant turn can never leave the user turn
  /// half-written — which would let a UI retry append the same user message
  /// twice (Sentinel locm1412). Both events get sequential `seq`s starting at
  /// [userSeq]; the conversation `updatedAt` is bumped once. [conversationId] is
  /// normalized to a `local:` id.
  Future<void> appendUserAndAssistantTurn({
    required String accountId,
    required String conversationId,
    required String userContent,
    required String assistantContent,
  }) async {
    final localId = ensureLocalId(conversationId);
    final now = _now();
    // Compute the next seq from the CURRENT transcript inside the transaction —
    // monotonic and collision-free regardless of wall-clock resolution (two
    // rapid sends in the same millisecond would otherwise derive the same
    // wall-clock-based ids and overwrite each other; Sentinel hj6t3jkd). eventId
    // is part of the PK, so the two turns MUST differ — `u<seq>` / `a<seq>` are
    // distinct by construction, and a brand-new seq per turn means each send
    // appends rather than overwrites.
    await _events.attachedDatabase.transaction(() async {
      final existing = await _events.getForConversation(accountId, localId);
      final nextSeq =
          existing.isEmpty ? 1 : (existing.map((e) => e.seq).reduce(max) + 1);
      final userSeq = nextSeq;
      final assistantSeq = nextSeq + 1;
      await _events.upsert(
        LocalEventsCompanion.insert(
          accountId: accountId,
          conversationId: localId,
          eventId: 'u$userSeq',
          seq: userSeq,
          role: 'user',
          content: userContent,
          createdAt: Value(now),
        ),
      );
      await _events.upsert(
        LocalEventsCompanion.insert(
          accountId: accountId,
          conversationId: localId,
          eventId: 'a$assistantSeq',
          seq: assistantSeq,
          role: 'assistant',
          content: assistantContent,
          createdAt: Value(now),
        ),
      );
      final conv = await _conversations.getById(accountId, localId);
      if (conv != null) {
        await _conversations.upsert(
          LocalConversationsCompanion.insert(
            accountId: accountId,
            id: localId,
            repoKey: Value(conv.repoKey),
            title: Value(conv.title),
            modelId: Value(conv.modelId),
            rawJson: Value(conv.rawJson),
            createdAt: Value(conv.createdAt),
            updatedAt: Value(now),
          ),
        );
      }
    });
  }

  /// The local chat list for [accountId], most-recently-updated first.
  Future<List<LocalConversation>> listConversations(String accountId) =>
      _conversations.getForAccount(accountId);

  /// Reactive variant for the chat-list union.
  Stream<List<LocalConversation>> watchConversations(String accountId) =>
      _conversations.watchForAccount(accountId);

  /// Hydrate the transcript of a local conversation, ordered by `seq` — the
  /// "resumes exactly like a cached server chat" read (PRD §4.7).
  Future<List<LocalEvent>> hydrate(String accountId, String conversationId) =>
      _events.getForConversation(accountId, ensureLocalId(conversationId));

  /// Delete one local conversation and its transcript, account-fenced.
  Future<void> deleteConversation(String accountId, String conversationId) async {
    final localId = ensureLocalId(conversationId);
    await _events.deleteForConversation(accountId, localId);
    await _conversations.remove(accountId, localId);
  }

  /// Wipe ALL local chats for an account (e.g. sign-out / account removal).
  Future<void> deleteAllForAccount(String accountId) async {
    await _events.deleteForAccount(accountId);
    await _conversations.deleteForAccount(accountId);
  }
}
