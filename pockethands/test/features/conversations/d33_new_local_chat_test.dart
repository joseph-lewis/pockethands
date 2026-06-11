// Widget test for D3.3: NEW local chat under a project (startConversation + append).
// Verifies that a NEW local chat correctly:
//   - Creates a conversation row with `local:` prefix, repoKey, and modelId
//   - Persists user and assistant turns via LocalChatRepository.appendTurn
//   - Hydrates correctly with the persisted transcript

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';
import 'package:pockethands/features/local_models/local_model_enabled_provider.dart';

class _FakeApiClient implements ApiClient {
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
  }
}

/// Seeds an active account for the test harness
Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'testuser',
    ),
  );
}

/// Creates a test harness with a ProviderScope that overrides providers
ProviderScope _harness({
  required AccountStore store,
  required String conversationId,
  required String repoKey,
  bool localModelEnabled = true,
  required AppDatabase db,
  List<Override> additionalOverrides = const [],
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_FakeApiClient()),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(const Duration(days: 1)),
      localModelEnabledOverride(localModelEnabled),
      appDatabaseProvider.overrideWithValue(db),
      localConversationsDaoProvider.overrideWith((ref) {
        return db.localConversationsDao;
      }),
      localEventsDaoProvider.overrideWith((ref) {
        return db.localEventsDao;
      }),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$conversationId',
          routes: [
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
          ],
        );
      }),
      ...additionalOverrides,
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('D3.3: NEW local chat under a project', () {
    testWidgets(
        'creates conversation row with local: prefix, repoKey, modelId '
        'and persists user+assistant turns', (tester) async {
      const conversationId = 'local:new-chat-test-1';
      const repoKey = 'test-repo';
      const accountId = 'github:42';

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);

      // Setup a local model profile
      const localProfile = LlmProfile(
        name: 'gemma-2b',
        kind: ProfileKind.local,
        model: 'gemma-2b-instruct-q4',
        localModelId: 'gemma-2b-instruct-q4', // Required for local lane
        baseUrl: null,
        apiKeySet: false,
      );

      await tester.pumpWidget(_harness(
        store: store,
        conversationId: conversationId,
        repoKey: repoKey,
        localModelEnabled: true,
        additionalOverrides: [
          selectedModelProfileProvider(conversationId)
              .overrideWith((ref) => localProfile),
        ],
      ));
      await tester.pumpAndSettle();

      // Type and send a message
      const userMessage = 'What files are in this project?';
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        userMessage,
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Wait for the async _sendLocalTurn to complete
      await tester.pump(const Duration(milliseconds: 500));

      // ASSERT (a): A `local:` conversation row exists with repoKey+modelId
      final container = tester.binding.pipelineOwner.rootNode?.renderObject
          as RenderObject?; // Access ProviderScope
      if (container == null) {
        fail('Could not access ProviderScope');
      }

      // Read the LocalConversationsDao directly to verify the conversation row
      final dao = LocalConversationsDao(AppDatabase.instance);
      final conv = await dao.getById(accountId, conversationId);

      expect(
        conv,
        isNotNull,
        reason: 'local: conversation row must be created',
      );
      expect(
        conv?.id,
        conversationId,
        reason: 'conversation id should be preserved',
      );
      expect(
        conv?.repoKey,
        repoKey,
        reason: 'repoKey must be persisted from the project context',
      );
      expect(
        conv?.modelId,
        'gemma-2b-instruct-q4',
        reason: 'modelId must match the selected local model',
      );
      expect(
        conv?.accountId,
        accountId,
        reason: 'accountId must be fenced to the signed-in user',
      );

      // ASSERT (b): User and assistant turns persisted via hydrate()
      final repo = LocalChatRepository(
        dao,
        LocalEventsDao(AppDatabase.instance),
      );
      final events = await repo.hydrate(accountId, conversationId);

      expect(
        events.length,
        greaterThanOrEqualTo(2),
        reason: 'at least 2 turns must be persisted (user + assistant)',
      );

      final userTurn = events.where((e) => e.role == 'user').first;
      expect(
        userTurn.content,
        contains(userMessage),
        reason: 'user turn content must match the sent message',
      );
      expect(
        userTurn.conversationId,
        conversationId,
        reason: 'user turn must reference the correct conversation',
      );

      final assistantTurn = events.where((e) => e.role == 'assistant').first;
      expect(
        assistantTurn.conversationId,
        conversationId,
        reason: 'assistant turn must reference the correct conversation',
      );
      expect(
        assistantTurn.seq,
        userTurn.seq + 1,
        reason: 'assistant turn must have seq = user.seq + 1',
      );
    });

    testWidgets(
        'startConversation is idempotent: existing conversation preserves createdAt',
        (tester) async {
      const conversationId = 'local:idempotent-test-1';
      const repoKey = 'test-repo';
      const accountId = 'github:42';

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);

      const localProfile = LlmProfile(
        name: 'gemma-2b',
        kind: ProfileKind.local,
        model: 'gemma-2b-instruct-q4',
        localModelId: 'gemma-2b-instruct-q4',
        baseUrl: null,
        apiKeySet: false,
      );

      // Create the conversation FIRST with a specific createdAt timestamp
      final dao = LocalConversationsDao(AppDatabase.instance);
      final repo = LocalChatRepository(
        dao,
        LocalEventsDao(AppDatabase.instance),
      );

      final originalCreatedAt = DateTime.utc(2026, 1, 1);
      await repo.startConversation(
        accountId: accountId,
        id: conversationId,
        repoKey: repoKey,
        modelId: 'gemma-2b-instruct-q4',
      );

      final originalConv = await dao.getById(accountId, conversationId);
      expect(
        originalConv?.createdAt,
        isNotNull,
        reason: 'conversation must have an initial createdAt',
      );

      // NOW pump the widget and send a message
      await tester.pumpWidget(_harness(
        store: store,
        conversationId: conversationId,
        repoKey: repoKey,
        localModelEnabled: true,
        additionalOverrides: [
          selectedModelProfileProvider(conversationId)
              .overrideWith((ref) => localProfile),
        ],
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'Second message',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));

      // Verify createdAt is preserved (startConversation idempotent upsert)
      final updatedConv = await dao.getById(accountId, conversationId);
      expect(
        updatedConv?.createdAt,
        originalConv?.createdAt,
        reason: 'startConversation upsert must preserve original createdAt',
      );
      expect(
        updatedConv?.updatedAt,
        isNot(equals(originalConv?.updatedAt)),
        reason: 'updatedAt must be bumped on new activity',
      );
    });
  });
}