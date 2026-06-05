// Riverpod wiring for on-device ("local") chats (Offline-Ask PRD §4.7 / T-L6b1).
//
// These providers expose the pure-drift [LocalChatRepository] (T-L6a) to the
// widget layer, and adapt the active account's local conversations into the
// SAME [AppConversation] shape the home "Recent chats" list already renders —
// so a local chat "appears seamlessly in the chat list" (PRD §4.7) right next
// to server chats, distinguished only by its `local:` id prefix (which drives
// the "On-device" chip). Account isolation is inherited from
// [cacheScopeProvider]: when nobody is signed in the local list is empty (we
// never fall back to an unscoped read that could leak across accounts).
//
// SCOPE (T-L6b1): the chat-list UNION + providers + the row adapter. Opening a
// `local:` conversation into the local lane (ChatScreen hydrate-on-reopen,
// reading the transcript back via [LocalChatRepository.hydrate]) is the
// follow-up T-L6b2 — it touches the fragile live-chat poll loop. This file is
// strictly additive: the server chat flow is byte-for-byte unchanged, and when
// there are no local chats the home recents list is identical to before.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import '../projects/app_conversation.dart';
import 'local_chat_repository.dart';

/// The account-scoped DAO for local conversations, sourced from the shared
/// [appDatabaseProvider] (T-L6a defined the table + DAO).
final localConversationsDaoProvider = Provider<LocalConversationsDao>((ref) {
  return ref.watch(appDatabaseProvider).localConversationsDao;
});

/// The account-scoped DAO for local-chat transcript events.
final localEventsDaoProvider = Provider<LocalEventsDao>((ref) {
  return ref.watch(appDatabaseProvider).localEventsDao;
});

/// The pure-drift local-chat persistence repository (T-L6a). Holds NO Dio /
/// GitOps / outbox by construction — there is no code path from a local chat
/// to the server.
final localChatRepositoryProvider = Provider<LocalChatRepository>((ref) {
  return LocalChatRepository(
    ref.watch(localConversationsDaoProvider),
    ref.watch(localEventsDaoProvider),
  );
});

/// Title shown for a local chat row whose stored title is null/blank.
const String kLocalChatFallbackTitle = 'On-device chat';

/// Adapt a stored [LocalConversation] into the [AppConversation] shape the home
/// recent-chats list renders. The `local:` id prefix is preserved VERBATIM so
/// the row can be badged "On-device" (T-L6b1) and later routed into the local
/// lane (T-L6b2). A local chat has no live server status, so it surfaces as
/// [AppConversationStatus.idle].
AppConversation localConversationToAppConversation(LocalConversation c) {
  final rawTitle = c.title?.trim();
  return AppConversation(
    id: c.id,
    title: (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : kLocalChatFallbackTitle,
    status: AppConversationStatus.idle,
    model: c.modelId,
    selectedRepository: c.repoKey,
    lastUpdatedAt: c.updatedAt,
  );
}

/// The signed-in account's local chats, adapted for the home recent-chats
/// union and ordered most-recently-updated first (the DAO sort). Empty when
/// nobody is signed in — account isolation, never an unscoped read.
///
/// Reactive: backed by the DAO's account-scoped `watch`, so a newly created or
/// touched local chat appears without a manual refresh. Widget tests override
/// this provider with a static stream so no real drift watch runs during pump
/// (the project's drift-in-widget-tests guardrail).
final localHomeConversationsProvider =
    StreamProvider.autoDispose<List<AppConversation>>((ref) {
  final scope = ref.watch(cacheScopeProvider);
  if (scope == null) {
    return Stream<List<AppConversation>>.value(const <AppConversation>[]);
  }
  final dao = ref.watch(localConversationsDaoProvider);
  return dao.watchForAccount(scope).map(
        (rows) => rows.map(localConversationToAppConversation).toList(),
      );
});
