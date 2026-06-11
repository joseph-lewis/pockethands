// D2.1 (PRD §3.1, §3.4): "Continue in GoCode" auto-resolves the repo and SKIPS
// the picker when the synced chat already knows its repo
// (canAutoResolveRepo == true AND repoLabel matches one of the user's repos).
//
// Two paths are pinned here:
//  (a) synced chat WITH a resolvable repo -> Continue does NOT show the picker;
//      it navigates straight to NewChatScreen (the seeded new-chat flow).
//  (b) synced chat whose repo can't be matched (label not among the user's
//      repos) -> the picker STILL shows (graceful degrade) WITH a "From <repo>"
//      hint so the user knows which repo it came from.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/features/conversations/new_chat/new_chat_screen.dart';
import 'package:pockethands/features/ide_chats/external_ide_chat_screen.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';

import '../../support/fake_linked_providers.dart';

/// Fake IDE chats service returning a transcript whose repo identity is
/// configurable, so we can exercise the resolvable / unmatched paths.
class _FakeIdeChatsService extends IdeChatsService {
  _FakeIdeChatsService({
    required this.repoLabel,
    required this.gitProvider,
    required this.synced,
    this.branch,
  }) : super(dio: Dio());

  final String? repoLabel;
  final String? gitProvider;
  final bool synced;
  final String? branch;

  @override
  Future<IdeChatDetailResult> getChat({
    required String baseUrl,
    required String externalChatId,
    CancelToken? cancelToken,
  }) async {
    return IdeChatDetailOk(
      IdeChatDetail(
        externalChatId: 'abc123',
        source: 'claude_code',
        status: 'finished',
        messages: const [
          IdeChatMessage(role: 'user', content: 'hello'),
          IdeChatMessage(role: 'assistant', content: 'hi there'),
        ],
        title: 'Synced chat',
        repoKey: synced ? 'deadbeefdeadbeef' : null,
        repoLabel: repoLabel,
        gitProvider: gitProvider,
        branch: branch,
        synced: synced,
      ),
    );
  }
}

/// Repos service returning one repo per provider: `octo/<provider>-repo`.
class _ReposService extends GitRepositoriesService {
  _ReposService() : super(dio: Dio());

  @override
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async {
    return GitRepositoriesOk(<Repository>[
      Repository(fullName: 'octo/$provider-repo', gitProvider: provider ?? ''),
    ]);
  }
}

GoRouter _router(Widget ideChatScreen) {
  return GoRouter(
    initialLocation: '/ide-chat/abc123',
    routes: [
      GoRoute(
        path: '/ide-chat/:id',
        name: ExternalIdeChatScreen.routeName,
        builder: (c, s) => ideChatScreen,
      ),
      GoRoute(
        path: '/new-chat',
        name: NewChatScreen.routeName,
        builder: (c, s) => const Scaffold(body: Text('new-chat-stub')),
      ),
    ],
  );
}

Future<void> _pumpAndTapContinue(
  WidgetTester tester, {
  required _FakeIdeChatsService ideChats,
  required List<LinkedProvider> linked,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ideChatsServiceProvider.overrideWithValue(ideChats),
        gitRepositoriesServiceProvider.overrideWithValue(_ReposService()),
        fakeLinkedProvidersOverride(linked),
      ],
      child: MaterialApp.router(
        routerConfig: _router(
          const ExternalIdeChatScreen(externalChatId: 'abc123'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('ide_chat_continue_in_gocode')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'resolvable synced chat -> Continue skips the picker, goes to new chat',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          repoLabel: 'octo/github-repo', // matches _ReposService output
          gitProvider: 'github',
          synced: true,
          branch: 'feature/x',
        ),
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // The picker must NOT appear -- we auto-resolved.
      expect(find.byKey(const Key('ide_chat_continue_repo_list')), findsNothing);
      expect(find.text('Continue in which project?'), findsNothing);
      // We navigated straight to the seeded new-chat flow.
      expect(find.text('new-chat-stub'), findsOneWidget);
    },
  );

  testWidgets(
    'unmatched synced chat -> picker STILL shows with a "From <repo>" hint',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          repoLabel: 'ghost/missing', // no match among the user's repos
          gitProvider: 'github',
          synced: true,
        ),
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // Picker shows (graceful degrade) with the provenance hint.
      expect(
          find.byKey(const Key('ide_chat_continue_repo_list')), findsOneWidget);
      expect(find.textContaining('From ghost/missing'), findsOneWidget);
    },
  );

  testWidgets(
    'synced=false chat -> picker shows, no auto-resolve attempted',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          repoLabel: 'octo/github-repo',
          gitProvider: 'github',
          synced: false, // canAutoResolveRepo == false
        ),
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // Picker shows; since canAutoResolveRepo is false we never tried to match,
      // so there is NO "From <repo>" hint.
      expect(
          find.byKey(const Key('ide_chat_continue_repo_list')), findsOneWidget);
      expect(find.textContaining('From '), findsNothing);
    },
  );
}
