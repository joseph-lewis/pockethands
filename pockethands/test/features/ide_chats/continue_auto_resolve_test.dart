// UX 2026-06-17: "Continue in GoCode" AUTO-PROCEEDS. The synced chat captured
// the git repo it ran against (repo_label + git_provider), so we resolve that
// to one of the user's GoCode-visible repos and jump STRAIGHT into the live
// ChatScreen (no "which project?" picker, no middle-man launcher page). The
// transcript is pre-filled in the chat's composer (editable).
//
// Paths pinned here:
//  (a) synced chat with an EXACT owner/repo match -> no picker; navigates to
//      the (stubbed) ChatScreen.
//  (b) synced chat whose owner differs but the repo NAME uniquely matches one
//      of the user's repos -> still auto-resolves (smart match), no picker.
//  (c) synced chat whose repo can't be matched at all -> the picker STILL shows
//      (graceful last-resort) with a "From <repo>" provenance hint.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/composer_draft_store.dart';
import 'package:pockethands/features/conversations/new_chat/new_app_conversation_service.dart';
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

/// Repos service returning a configurable repo list per provider so we can pin
/// the smart-match tiers (exact / case-insensitive / name-only).
class _ReposService extends GitRepositoriesService {
  _ReposService(this._byProvider) : super(dio: Dio());

  final Map<String, List<Repository>> _byProvider;

  @override
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async {
    return GitRepositoriesOk(_byProvider[provider] ?? const <Repository>[]);
  }
}

/// Warmup hits this service — make it fail fast (non-retryable) so the
/// fire-and-forget background warmup settles immediately and leaves no pending
/// timers for `pumpAndSettle`.
class _NoNetworkStartService extends NewAppConversationService {
  _NoNetworkStartService() : super(dio: Dio());

  @override
  Future<StartConversationResult> start({
    required String baseUrl,
    required StartConversationRequest request,
    CancelToken? cancelToken,
  }) async {
    return const StartConversationError('test: no network', retryable: false);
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
      // Stub ChatScreen so the direct-to-chat navigation resolves without
      // building the real (network-dependent) chat screen.
      GoRoute(
        path: '/conversations/:id',
        name: ChatScreen.routeName,
        builder: (c, s) => const Scaffold(body: Text('chat-stub')),
      ),
    ],
  );
}

Future<void> _pumpAndTapContinue(
  WidgetTester tester, {
  required _FakeIdeChatsService ideChats,
  required Map<String, List<Repository>> reposByProvider,
  required List<LinkedProvider> linked,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ideChatsServiceProvider.overrideWithValue(ideChats),
        gitRepositoriesServiceProvider
            .overrideWithValue(_ReposService(reposByProvider)),
        newAppConversationServiceProvider
            .overrideWithValue(_NoNetworkStartService()),
        // In-memory draft store so seeding the composer doesn't hit the
        // shared_preferences platform channel (which has no handler in tests).
        composerDraftStoreProvider
            .overrideWithValue(InMemoryComposerDraftStore()),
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
    'exact owner/repo match -> Continue skips picker, goes straight to chat',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          repoLabel: 'octo/github-repo',
          gitProvider: 'github',
          synced: true,
          branch: 'main',
        ),
        reposByProvider: {
          'github': [
            Repository(fullName: 'octo/github-repo', gitProvider: 'github'),
          ],
        },
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // The picker must NOT appear -- we auto-resolved.
      expect(find.byKey(const Key('ide_chat_continue_repo_list')), findsNothing);
      expect(find.text('Continue in which project?'), findsNothing);
      // We navigated straight to the live chat.
      expect(find.text('chat-stub'), findsOneWidget);
    },
  );

  testWidgets(
    'owner differs but repo NAME uniquely matches -> still auto-resolves',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          // The synced chat ran against a different owner (org/SSO alias) but
          // the repo name "pockethands" is unique among the user's repos.
          repoLabel: 'some-org/pockethands',
          gitProvider: 'github',
          synced: true,
          branch: 'main',
        ),
        reposByProvider: {
          'github': [
            Repository(fullName: 'joseph-lewis/pockethands', gitProvider: 'github'),
            Repository(fullName: 'joseph-lewis/other-thing', gitProvider: 'github'),
          ],
        },
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'joseph-lewis'),
        ],
      );

      expect(find.byKey(const Key('ide_chat_continue_repo_list')), findsNothing);
      expect(find.text('chat-stub'), findsOneWidget);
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
        reposByProvider: {
          'github': [
            Repository(fullName: 'octo/github-repo', gitProvider: 'github'),
          ],
        },
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // Picker shows (graceful last resort) with the provenance hint.
      expect(
          find.byKey(const Key('ide_chat_continue_repo_list')), findsOneWidget);
      expect(find.textContaining('From ghost/missing'), findsOneWidget);
    },
  );

  testWidgets(
    'name match is AMBIGUOUS (two repos same name) -> falls back to picker',
    (tester) async {
      await _pumpAndTapContinue(
        tester,
        ideChats: _FakeIdeChatsService(
          repoLabel: 'some-org/app', // name "app" is NOT unique below
          gitProvider: 'github',
          synced: true,
        ),
        reposByProvider: {
          'github': [
            Repository(fullName: 'owner-a/app', gitProvider: 'github'),
            Repository(fullName: 'owner-b/app', gitProvider: 'github'),
          ],
        },
        linked: const <LinkedProvider>[
          LinkedProvider(kind: 'github', username: 'octo'),
        ],
      );

      // Ambiguous -> we must NOT silently pick the wrong one; show the picker.
      expect(
          find.byKey(const Key('ide_chat_continue_repo_list')), findsOneWidget);
    },
  );
}
