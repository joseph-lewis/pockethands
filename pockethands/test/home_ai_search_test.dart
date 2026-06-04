// Tests for the AI-search fallback TRIGGER (GOCODE_HOME_UX §3.3).
//
// Tracker line under test:
//   "AI search triggers after 600ms debounce when local results are 0."
//
// These cover the trigger contract only — the debounce window, the
// zero-local-results precondition, the min-length gate, and the in-flight
// "Searching with AI…" shimmer. The auto-navigate-on-confident-match
// (§3.3) and the no-results red snackbar (§3.5) are separate later tracker
// tasks and are intentionally NOT asserted here.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_search_bar.dart';
import 'package:pockethands/features/home/home_search_service_provider.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/services/home_search_service.dart';

import 'support/fake_linked_providers.dart';

/// A fake [HomeSearchService] that records each AI call and returns canned
/// results, so the widget tests never touch the network.
class _FakeHomeSearchService implements HomeSearchService {
  _FakeHomeSearchService({
    this.chatResult = HomeAiSearchResult.none,
  });

  final HomeAiSearchResult chatResult;
  final HomeAiSearchResult repoResult = HomeAiSearchResult.none;

  final List<String> chatQueries = [];
  final List<String> repoQueries = [];

  int get totalCalls => chatQueries.length + repoQueries.length;

  @override
  Future<HomeAiSearchResult> aiSearchChats({
    required String baseUrl,
    required String query,
    cancelToken,
  }) async {
    chatQueries.add(query);
    return chatResult;
  }

  @override
  Future<HomeAiSearchResult> aiSearchRepos({
    required String baseUrl,
    required String query,
    cancelToken,
  }) async {
    repoQueries.add(query);
    return repoResult;
  }
}

void main() {
  Widget harness({
    required AppConversationsResult chats,
    required GitRepositoriesResult repos,
    required _FakeHomeSearchService ai,
  }) {
    return ProviderScope(
      overrides: [
        fakeLinkedProvidersOverride(),
        appConversationsSearchProvider.overrideWith((ref, q) async => chats),
        gitRepositoriesAllProvidersSearchProvider
            .overrideWith((ref, q) async => repos),
        homeSearchServiceProvider.overrideWithValue(ai),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              HomeSearchBar(),
              Expanded(child: HomeBody()),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('AI search fires after the 600ms debounce when local is empty',
      (tester) async {
    final ai = _FakeHomeSearchService(
      chatResult: const HomeAiSearchResult(id: 'c1', confidence: 0.9),
    );
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([
          Repository(fullName: 'acme/website'),
        ]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    // A query that matches NOTHING locally (no chat title / repo overlap).
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'zzzquux');
    await tester.pump();

    // Before the debounce elapses: shimmer is up, AI not yet called.
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('home-search-ai-loading')), findsOneWidget);
    expect(ai.totalCalls, 0, reason: 'AI must not fire before 600ms');

    // After the full debounce window: the AI fallback fires exactly once.
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(ai.chatQueries, ['zzzquux']);
    expect(ai.repoQueries, ['zzzquux']);

    // The confident chat match renders in the "AI suggested" section.
    expect(find.text('AI suggested'), findsOneWidget);
    expect(find.text('Fix the login bug'), findsOneWidget);
  });

  testWidgets('AI search does NOT fire when there is a local match',
      (tester) async {
    final ai = _FakeHomeSearchService();
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([
          Repository(fullName: 'acme/website'),
        ]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    // "bug" matches the local chat → no fallback should ever fire.
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'bug');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(ai.totalCalls, 0);
    expect(find.byKey(const ValueKey('home-search-ai-loading')), findsNothing);
    expect(find.text('Fix the login bug'), findsOneWidget);
  });

  testWidgets('AI search does NOT fire for a query under 3 characters',
      (tester) async {
    final ai = _FakeHomeSearchService();
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([
          Repository(fullName: 'acme/website'),
        ]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    // 2-char query with no local match: too short to trigger the fallback.
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'zq');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(ai.totalCalls, 0);
    expect(find.byKey(const ValueKey('home-search-ai-loading')), findsNothing);
  });

  testWidgets('a keystroke before 600ms restarts the debounce',
      (tester) async {
    final ai = _FakeHomeSearchService();
    await tester.pumpWidget(
      harness(
        chats: const AppConversationsOk([
          AppConversation(id: 'c1', title: 'Fix the login bug'),
        ]),
        repos: const GitRepositoriesOk([
          Repository(fullName: 'acme/website'),
        ]),
        ai: ai,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'zzz');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // A second keystroke before the first window closes → restart.
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'zzzz');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 800ms total elapsed, but only 400ms since the last keystroke.
    expect(ai.totalCalls, 0, reason: 'debounce must restart on each keystroke');

    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(ai.chatQueries, ['zzzz']);
  });
}
