// Tests for the no-results red snackbar (GOCODE_HOME_UX §3.5).
//
// Tracker line under test:
//   "On no match (local + AI both fail): red snackbar with the query text."
//
// Covers: when the local fuzzy filter finds nothing AND the AI fallback
// returns no chat or repo match, a red (`colorScheme.error`) snackbar
// carrying the query text is shown. A match (local or AI) must NOT show it,
// and a too-short query (AI never fires) must NOT show it either.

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

/// A fake [HomeSearchService] returning canned AI results, never touching
/// the network.
class _FakeHomeSearchService implements HomeSearchService {
  _FakeHomeSearchService({
    this.chatResult = HomeAiSearchResult.none,
  });

  final HomeAiSearchResult chatResult;
  final HomeAiSearchResult repoResult = HomeAiSearchResult.none;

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

const Key _snackKey = ValueKey('home-search-no-results-snackbar');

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

  /// Type a query and let the 600ms debounce elapse so the (synchronous fake)
  /// AI result lands; +300ms lets any snackbar finish animating in.
  Future<void> searchAndResolve(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(HomeSearchBar.fieldKey), query);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('no local + no AI match shows a red snackbar with the query',
      (tester) async {
    final ai = _FakeHomeSearchService(); // chat + repo both = none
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

    await searchAndResolve(tester, 'zzzquux');

    // Red snackbar with the query text is shown.
    expect(find.byKey(_snackKey), findsOneWidget);
    expect(find.text('No results found for "zzzquux"'), findsOneWidget);

    // It is the error colour (red), not a default snackbar.
    final ctx = tester.element(find.byKey(HomeSearchBar.fieldKey));
    final errorColor = Theme.of(ctx).colorScheme.error;
    final snack = tester.widget<SnackBar>(find.byKey(_snackKey));
    expect(snack.backgroundColor, errorColor);

    // The inline "No matches" placeholder is still present too.
    expect(find.byKey(const ValueKey('home-search-no-match')), findsOneWidget);
  });

  testWidgets('a confident AI match does NOT show the no-results snackbar',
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

    await searchAndResolve(tester, 'zzzquux');

    expect(find.byKey(_snackKey), findsNothing);
    // The match is offered as an "AI suggested" row instead.
    expect(find.text('AI suggested'), findsOneWidget);
  });

  testWidgets('a low-confidence AI match does NOT show the no-results snackbar',
      (tester) async {
    // A match (id present) below the confident threshold is still a match —
    // shown as a tappable row, so no "both failed" snackbar.
    final ai = _FakeHomeSearchService(
      chatResult: const HomeAiSearchResult(id: 'c1', confidence: 0.4),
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

    await searchAndResolve(tester, 'zzzquux');

    expect(find.byKey(_snackKey), findsNothing);
    expect(find.byKey(const ValueKey('home-search-no-match')), findsNothing);
  });

  testWidgets('a query under 3 chars (AI never fires) shows no snackbar',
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

    // 2-char no-local-match query: too short to trigger the AI fallback, so
    // it is not the "AI failed" case → no snackbar.
    await searchAndResolve(tester, 'zq');

    expect(find.byKey(_snackKey), findsNothing);
  });
}
