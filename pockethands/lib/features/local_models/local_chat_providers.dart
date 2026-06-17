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

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import '../conversations/profiles_service.dart';
import '../projects/app_conversation.dart';
import 'llama_cpp_inference_engine.dart';
import 'local_chat_repository.dart';
import 'local_inference_engine.dart';
import 'model_catalog.dart' show ModelToolSupport;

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

/// Builds the on-device [LocalInferenceEngine] for a local-lane turn, given the
/// selected model's on-disk GGUF [modelPath] and its catalog tool-support tier.
///
/// Factory (not a singleton) because a fresh engine is bound per send to the
/// currently-selected model's path. Injected via [localInferenceEngineBuilderProvider]
/// so tests can override it with a scripted engine — production code never
/// constructs the engine inline (which would make the local lane untestable on
/// host/CI, where the native binding is absent and `generateReply` throws
/// [LocalEngineUnavailable]).
typedef LocalInferenceEngineBuilder = LocalInferenceEngine Function({
  required String modelPath,
  ModelToolSupport modelToolSupport,
});

/// Injectable builder for the local-lane inference engine. The default builds
/// the real native-backed [LlamaCppInferenceEngine] (host-safe: it reports
/// `isAvailable() == false` off-device). Widget/unit tests override this with a
/// scripted engine so the local send path is exercisable without native code.
final localInferenceEngineBuilderProvider =
    Provider<LocalInferenceEngineBuilder>((ref) {
  return ({
    required String modelPath,
    ModelToolSupport modelToolSupport = ModelToolSupport.weak,
  }) =>
      LlamaCppInferenceEngine(
        modelPath: modelPath,
        localModelEnabled: true,
        modelToolSupport: modelToolSupport,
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

// ── D2.2: per-conversation selected model ────────────────────────────────────

/// Per-conversation selected model (D2.2). Holds the [LlmProfile] the user has
/// chosen for THIS conversation in the current session — the single source of
/// truth that `_send()` (chat_screen.dart) consults via [resolveChatLane] to
/// pick the server vs. local lane.
///
/// `null` means "no explicit in-chat choice yet" — the chat falls back to its
/// server profile (the existing `switch_profile` / badge default), so the
/// server lane is byte-for-byte unchanged until the user actively picks a local
/// model. Family-keyed by conversationId so two open chats stay independent.
///
/// For LOCAL conversations the choice is ALSO persisted to
/// `local_conversations.modelId` via [persistLocalModelId] so the next session
/// reopens the same model. For SERVER conversations the choice is in-memory only
/// (v1 documented tradeoff: switching server models is cheap via
/// `switch_profile`, and the server already retains the active profile).
final selectedModelProfileProvider =
    StateProvider.family<LlmProfile?, String>((ref, conversationId) => null);

/// Build the [LlmProfile] that re-selects an on-device model from a persisted
/// `local_conversations.modelId`, or `null` when there's nothing to restore.
///
/// Used by the chat screen's local-chat hydrate-on-reopen path: a reopened
/// local chat must re-establish [selectedModelProfileProvider] from its stored
/// model id, otherwise the next send routes to the SERVER lane (the in-session
/// selection is gone). Pure so it's unit-testable without booting the screen.
/// Returns `null` for a null/blank id (a chat that never picked a local model
/// stays on the server lane, byte-for-byte unchanged).
LlmProfile? localProfileFromPersistedModelId(String? modelId) {
  final id = modelId?.trim();
  if (id == null || id.isEmpty) return null;
  return LlmProfile(
    name: id,
    model: id,
    kind: ProfileKind.local,
    localModelId: id,
  );
}

/// Persist the selected local model id to `local_conversations.modelId` for
/// [conversationId]. Idempotent — safe to call on every local-model switch.
///
/// No-ops gracefully when [accountId] is null (signed out), when the
/// conversation is NOT a `local:` id (the modelId column only lives on local
/// conversations — server selections are in-memory per the D2.2 doc above), or
/// when the local conversation row doesn't exist yet (a not-yet-created chat).
/// The DAO has no column-level update, so we read the row and re-[upsert] it
/// with the new modelId, preserving every other field + the original createdAt.
Future<void> persistLocalModelId(
  Ref ref,
  String? accountId,
  String conversationId,
  String modelId,
) async {
  if (accountId == null) return;
  if (!LocalChatRepository.isLocalId(conversationId)) return;
  final dao = ref.read(localConversationsDaoProvider);
  final existing = await dao.getById(accountId, conversationId);
  if (existing == null) return;
  await dao.upsert(
    LocalConversationsCompanion.insert(
      accountId: existing.accountId,
      id: existing.id,
      repoKey: Value(existing.repoKey),
      title: Value(existing.title),
      modelId: Value(modelId),
      rawJson: Value(existing.rawJson),
      createdAt: Value(existing.createdAt),
      updatedAt: Value(DateTime.now()),
    ),
  );
}
