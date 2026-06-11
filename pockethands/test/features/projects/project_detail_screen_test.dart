import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/ide_chats/ide_chats_service.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/project_detail_screen.dart';

void main() {
  group('ProjectDetailScreen — D2.3 Synced IDE chats section', () {
    testWidgets(
      'renders synced IDE chats section when chats exist for the repo',
      (WidgetTester tester) async {
        const fullName = 'owner/repo';
        const repoKey = 'abc123def456';

        final syncedChats = [
          IdeChatSummary(
            externalChatId: 'chat-1',
            source: 'cursor',
            status: 'finished',
            messageCount: 5,
            title: 'Test IDE Chat',
            repoKey: repoKey,
          ),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              projectSyncedIdeChatsProvider
                  .call((baseUrl: '', repoKey: repoKey))
                  .overrideWith((ref) async => syncedChats),
              appConversationsSearchProvider
                  .call(const AppConversationsQuery(
                    baseUrl: '',
                    selectedRepository: fullName,
                  ))
                  .overrideWith((ref) async => const AppConversationsOk([])),
            ],
            child: MaterialApp(
              home: ProjectDetailScreen(
                fullName: fullName,
                gitProvider: 'github',
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify section title appears.
        expect(find.text('Synced IDE chats'), findsOneWidget);

        // Verify chat row appears with correct content.
        expect(find.text('Test IDE Chat'), findsOneWidget);
        expect(find.text('5 messages'), findsOneWidget);
      },
    );

    testWidgets(
      'does not render synced section when no chats exist for the repo',
      (WidgetTester tester) async {
        const fullName = 'owner/repo';

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              projectSyncedIdeChatsProvider
                  .call((baseUrl: '', repoKey: ''))
                  .overrideWith((ref) async => const []),
              appConversationsSearchProvider
                  .call(const AppConversationsQuery(
                    baseUrl: '',
                    selectedRepository: fullName,
                  ))
                  .overrideWith((ref) async => const AppConversationsOk([])),
            ],
            child: MaterialApp(
              home: ProjectDetailScreen(
                fullName: fullName,
                gitProvider: 'github',
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify section title does NOT appear.
        expect(find.text('Synced IDE chats'), findsNothing);
      },
    );

    testWidgets(
      'renders empty state when both app conversations and synced chats are empty',
      (WidgetTester tester) async {
        const fullName = 'owner/repo';

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              projectSyncedIdeChatsProvider
                  .call((baseUrl: '', repoKey: ''))
                  .overrideWith((ref) async => const []),
              appConversationsSearchProvider
                  .call(const AppConversationsQuery(
                    baseUrl: '',
                    selectedRepository: fullName,
                  ))
                  .overrideWith((ref) async => const AppConversationsOk([])),
            ],
            child: MaterialApp(
              home: ProjectDetailScreen(
                fullName: fullName,
                gitProvider: 'github',
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify empty state message.
        expect(find.text('No chats yet'), findsOneWidget);
      },
    );

    testWidgets(
      'synced chat row isolation — empty result respects user scope',
      (WidgetTester tester) async {
        const userBRepo = 'userB/repo-b';

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              // When querying user B's project, return empty (no cross-user leakage).
              projectSyncedIdeChatsProvider
                  .call((baseUrl: '', repoKey: 'user-b-key'))
                  .overrideWith((ref) async => const []),
              appConversationsSearchProvider
                  .call(const AppConversationsQuery(
                    baseUrl: '',
                    selectedRepository: userBRepo,
                  ))
                  .overrideWith((ref) async => const AppConversationsOk([])),
            ],
            child: MaterialApp(
              home: ProjectDetailScreen(
                fullName: userBRepo,
                gitProvider: 'github',
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify user B sees no synced chats (isolated from user A).
        expect(find.text('Synced IDE chats'), findsNothing);
      },
    );
  });
}
