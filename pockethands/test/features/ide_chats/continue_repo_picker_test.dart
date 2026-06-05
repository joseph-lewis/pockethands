// Regression guard for the "Continue in GoCode" repo picker.
//
// BUG (found 2026-06-05, iter-039 device E2E): the picker built its repo
// search query as `GitRepositoriesQuery(baseUrl, query)` — i.e. with
// `provider: null`. The OpenHands V1 `/git/repositories/search` endpoint
// declares `provider` as a REQUIRED query param, so omitting it returns
// **422 Unprocessable Entity** → a non-`GitRepositoriesOk` result → the sheet
// showed "Could not load repositories. Check your sign-in and linked
// providers." even though the Projects tab (which always pins `provider`)
// loaded the same repos fine.
//
// These tests pin the fix: the picker MUST always scope the search to a
// concrete provider (never null), mirroring ProjectListScreen — `github` when
// only GitHub is linked, and a github+gitlab fan-out when GitLab is also linked.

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

/// Fake IDE chats service returning a fixed transcript (so the "Continue in
/// GoCode" button renders) without any network.
class _FakeIdeChatsService extends IdeChatsService {
  _FakeIdeChatsService() : super(dio: Dio());

  @override
  Future<IdeChatDetailResult> getChat({
    required String baseUrl,
    required String externalChatId,
    CancelToken? cancelToken,
  }) async {
    return const IdeChatDetailOk(
      IdeChatDetail(
        externalChatId: 'abc123',
        source: 'claude_code',
        status: 'finished',
        messages: [
          IdeChatMessage(role: 'user', content: 'hello'),
          IdeChatMessage(role: 'assistant', content: 'hi there'),
        ],
        title: 'Synced chat',
      ),
    );
  }
}

/// Fake repositories service that RECORDS every `provider` arg `search()` is
/// called with, and returns one repo per call. `searchAllLinkedProviders` is a
/// concrete method that routes through `search()`, so this also captures the
/// fan-out path.
class _RecordingReposService extends GitRepositoriesService {
  _RecordingReposService() : super(dio: Dio());

  final List<String?> providerArgs = <String?>[];

  @override
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async {
    providerArgs.add(provider);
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
      // Stub the new-chat route so any post-pick navigation resolves.
      GoRoute(
        path: '/new-chat',
        name: NewChatScreen.routeName,
        builder: (c, s) => const Scaffold(body: Text('new-chat-stub')),
      ),
    ],
  );
}

Future<_RecordingReposService> _openPicker(
  WidgetTester tester, {
  required List<LinkedProvider> linked,
}) async {
  final repos = _RecordingReposService();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ideChatsServiceProvider.overrideWithValue(_FakeIdeChatsService()),
        gitRepositoriesServiceProvider.overrideWithValue(repos),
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
  return repos;
}

void main() {
  testWidgets(
    'repo picker (GitHub-only) searches with provider=github, never null',
    (tester) async {
      final repos = await _openPicker(tester, linked: const <LinkedProvider>[]);

      // The sheet must load repos — NOT the 422 "could not load" message.
      expect(find.textContaining('Could not load repositories'), findsNothing);
      expect(find.byKey(const Key('ide_chat_continue_repo_list')),
          findsOneWidget);

      // REGRESSION: provider must always be sent, and be 'github' here.
      expect(repos.providerArgs, isNotEmpty);
      expect(repos.providerArgs, everyElement(isNotNull),
          reason: 'picker must never call search() with provider:null (422)');
      expect(repos.providerArgs, contains('github'));
    },
  );

  testWidgets(
    'repo picker (GitHub+GitLab linked) fans out across both providers',
    (tester) async {
      final repos = await _openPicker(
        tester,
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
          LinkedProvider(kind: 'gitlab', username: 'octo'),
        ],
      );

      expect(find.textContaining('Could not load repositories'), findsNothing);
      expect(repos.providerArgs, everyElement(isNotNull));
      expect(repos.providerArgs, contains('github'));
      expect(repos.providerArgs, contains('gitlab'));
    },
  );
}
