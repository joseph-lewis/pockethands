// Tests for auto-navigate-on-confident-AI-match (GOCODE_HOME_UX §3.3).
//
// Tracker line under test:
//   "On confident AI match: auto-navigates after 1.2s with a cancel toast."
//
// Covers: a confident chat match (confidence >= 0.5) shows a "Cancel" toast
// and auto-navigates after the 1.2s delay; a confident repo match navigates
// to the project; tapping "Cancel" aborts the jump; a low-confidence match
// (0.3–0.5) shows the row but never auto-navigates or shows the toast.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_search_bar.dart';
import 'package:pockethands/features/home/home_search_service_provider.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/project_detail_screen.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/services/home_search_service.dart';

import 'support/fake_linked_providers.dart';

/// A fake [HomeSearchService] returning canned AI results, never touching
/// the network.
class _FakeHomeSearchService implements HomeSearchService {
  _FakeHomeSearchService({
    this.chatResult = HomeAiSearchResult.none,
    this.repoResult = HomeAiSearchResult.none,
  });

  final HomeAiSearchResult chatResult;
  final HomeAiSearchResult repoResult;

  @override
  Future<HomeAiSearchResult> aiSearchChats({
    required String baseUrl,
    required String query,
    cancelToken,
  }) async =>
      chatResult;

  @override
  Future<HomeAiSearchResult> aiSearchRepos({
    required String baseUrl,
    required String query,
    cancelToken,
  }) async =>
      repoResult;
}

const Key _chatRouteSentinel = ValueKey('test-chat-route');
const Key _projectRouteSentinel = ValueKey('test-project-route');

void main() {
  Widget harness({
    required AppConversationsResult chats,
    required GitRepositoriesResult repos,
    required _FakeHomeSearchService ai,
  }) {
    final router = GoRouter(
      initialLocation: '/',
      routes: <RouteBase>[
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: Column(
              children: [
                HomeSearchBar(),
                Expanded(child: HomeBody()),
              ],
            ),
          ),
        ),
        GoRoute(
          path: ChatScreen.routePath,
          name: ChatScreen.routeName,
          builder: (context, state) => Scaffold(
            body: Center(
              key: _chatRouteSentinel,
              child: Text('chat:${state.pathParameters['id']}'),
            ),
          ),
        ),
        GoRoute(
          path: ProjectDetailScreen.routePath,
          name: ProjectDetailScreen.routeName,
          builder: (context, state) => Scaffold(
            body: Center(
              key: _projectRouteSentinel,
              child: Text('repo:${state.uri.queryParameters['repo']}'),
            ),
          ),
        ),
      ],
    );

    return ProviderScope(
      overrides: [
        fakeLinkedProvidersOverride(),
        appConversationsSearchProvider.overrideWith((ref, q) async => chats),
        gitRepositoriesAllProvidersSearchProvider
            .overrideWith((ref, q) async => repos),
        homeSearchServiceProvider.overrideWithValue(ai),
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  /// Drive the search bar to a no-local-match query and let the 600ms
  /// debounce elapse so the AI fallback resolves.
  Future<void> searchAndResolve(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), query);
    await tester.pump();
    // 650ms clears the 600ms debounce so the (synchronous fake) AI result
    // lands; +300ms lets any cancel toast finish animating in so it's
    // hit-testable. Total 950ms < the 1200ms auto-nav delay, so navigation
    // has NOT fired yet when this returns.
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('confident chat match shows a cancel toast then auto-navigates',
      (tester) async {
    final ai = _FakeHomeSearchService(
      chatResult: const HomeAiSearchResult(id: 'c1', confidence: 0.9),
    );
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([Repository(fullName: 'acme/site')]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    await searchAndResolve(tester, 'zzzquux');

    // Cancel toast is up; we have NOT navigated yet.
    expect(
      find.byKey(const ValueKey('home-search-autonav-toast')),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.byKey(_chatRouteSentinel), findsNothing);

    // After the 1.2s delay the auto-navigate fires.
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(find.byKey(_chatRouteSentinel), findsOneWidget);
    expect(find.text('chat:c1'), findsOneWidget);
  });

  testWidgets('tapping Cancel aborts the auto-navigate', (tester) async {
    final ai = _FakeHomeSearchService(
      chatResult: const HomeAiSearchResult(id: 'c1', confidence: 0.9),
    );
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([Repository(fullName: 'acme/site')]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    await searchAndResolve(tester, 'zzzquux');
    expect(
      find.byKey(const ValueKey('home-search-autonav-toast')),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Past the full delay: no navigation happened.
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(find.byKey(_chatRouteSentinel), findsNothing);
    // The "AI suggested" row remains for a manual tap.
    expect(find.text('Fix the login bug'), findsOneWidget);
  });

  testWidgets('confident repo match auto-navigates to the project',
      (tester) async {
    final ai = _FakeHomeSearchService(
      repoResult:
          const HomeAiSearchResult(id: 'acme/widgets', confidence: 0.8),
    );
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([Repository(fullName: 'acme/widgets')]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    await searchAndResolve(tester, 'zzzquux');
    expect(
      find.byKey(const ValueKey('home-search-autonav-toast')),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(find.byKey(_projectRouteSentinel), findsOneWidget);
    expect(find.text('repo:acme/widgets'), findsOneWidget);
  });

  testWidgets('low-confidence match shows the row but never auto-navigates',
      (tester) async {
    final ai = _FakeHomeSearchService(
      chatResult: const HomeAiSearchResult(id: 'c1', confidence: 0.4),
    );
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([Repository(fullName: 'acme/site')]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    await searchAndResolve(tester, 'zzzquux');

    // No toast, and waiting past the delay still does not navigate.
    expect(
      find.byKey(const ValueKey('home-search-autonav-toast')),
      findsNothing,
    );
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(find.byKey(_chatRouteSentinel), findsNothing);
    // The low-confidence match is still offered as a tappable row.
    expect(find.text('AI suggested'), findsOneWidget);
    expect(find.text('Fix the login bug'), findsOneWidget);
  });
}
