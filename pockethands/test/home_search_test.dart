// Tests for the home local fuzzy search (GOCODE_HOME_UX §3.1–§3.2).
//
// Tracker line under test:
//   "Typing in the search bar filters chats AND projects locally (fuzzy).
//    - 'busminder driver' returns a project named 'driver-busminder-flutter'.
//    - 'bug' returns chats with 'bug' in the title."
//
// Two layers:
//   1. Pure-function unit tests for `fuzzyScore` / `fuzzyFilterChats` /
//      `fuzzyFilterRepos` — the two acceptance examples are asserted
//      verbatim, plus the score threshold and non-match behaviour.
//   2. A widget test that types into the [HomeSearchBar] and asserts the
//      home body swaps to the locally-filtered results.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_search_bar.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/services/home_search_service.dart';

import 'support/fake_linked_providers.dart';

void main() {
  group('fuzzyScore (§3.2)', () {
    test('"busminder driver" token-overlaps "driver-busminder-flutter"', () {
      final score = fuzzyScore('busminder driver', 'driver-busminder-flutter');
      // 2 matched tokens / max(2,3) = 0.667 — comfortably over the 0.4 bar.
      expect(score, closeTo(0.667, 0.01));
      expect(score, greaterThanOrEqualTo(kHomeFuzzyMatchThreshold));
    });

    test('whole-query substring scores 1.0 ("bug" in a longer title)', () {
      expect(fuzzyScore('bug', 'Fix the login bug'), 1.0);
      expect(fuzzyScore('BUG', 'fix the login BUG'), 1.0);
    });

    test('is case- and delimiter-insensitive', () {
      expect(
        fuzzyScore('Busminder Driver', 'driver_busminder_flutter'),
        greaterThanOrEqualTo(kHomeFuzzyMatchThreshold),
      );
    });

    test('unrelated text scores below the threshold', () {
      expect(fuzzyScore('zebra', 'driver-busminder-flutter'),
          lessThan(kHomeFuzzyMatchThreshold));
      expect(fuzzyScore('', 'anything'), 0.0);
    });
  });

  group('fuzzyFilterRepos (§3.2)', () {
    test('"busminder driver" returns the driver-busminder-flutter project',
        () {
      final repos = const [
        Repository(fullName: 'acme/driver-busminder-flutter'),
        Repository(fullName: 'acme/website'),
        Repository(fullName: 'acme/payments-api'),
      ];
      final hits = fuzzyFilterRepos('busminder driver', repos);
      expect(hits, isNotEmpty);
      expect(hits.first.fullName, 'acme/driver-busminder-flutter');
      expect(
        hits.where((r) => r.fullName == 'acme/website'),
        isEmpty,
        reason: 'an unrelated repo must not match',
      );
    });

    test('a blank query returns no matches', () {
      final repos = const [Repository(fullName: 'acme/website')];
      expect(fuzzyFilterRepos('   ', repos), isEmpty);
    });
  });

  group('fuzzyFilterChats (§3.2)', () {
    test('"bug" returns chats with "bug" in the title', () {
      final chats = const [
        AppConversation(id: 'c1', title: 'Fix the login bug'),
        AppConversation(id: 'c2', title: 'Refactor auth flow'),
        AppConversation(id: 'c3', title: 'Bug triage backlog'),
      ];
      final hits = fuzzyFilterChats('bug', chats);
      final ids = hits.map((c) => c.id).toSet();
      expect(ids, containsAll(<String>['c1', 'c3']));
      expect(ids.contains('c2'), isFalse,
          reason: 'a chat without "bug" must not match');
    });

    test('also matches on the selected repository field', () {
      final chats = const [
        AppConversation(
          id: 'c1',
          title: 'Untitled chat',
          selectedRepository: 'acme/driver-busminder-flutter',
        ),
      ];
      final hits = fuzzyFilterChats('busminder', chats);
      expect(hits.map((c) => c.id), contains('c1'));
    });
  });

  group('HomeSearchBar integration', () {
    Widget harness({
      required AppConversationsResult chats,
      required GitRepositoriesResult repos,
    }) {
      return ProviderScope(
        overrides: [
          fakeLinkedProvidersOverride(),
          appConversationsSearchProvider.overrideWith((ref, q) async => chats),
          gitRepositoriesAllProvidersSearchProvider
              .overrideWith((ref, q) async => repos),
        ],
        child: const MaterialApp(
          // Mirror HomeScreen's chrome: the pinned search bar above the
          // scrollable HomeBody (which swaps to results on a non-empty query).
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

    testWidgets('typing a project query shows only the matching project',
        (tester) async {
      await tester.pumpWidget(
        harness(
          chats: const AppConversationsOk([
            AppConversation(id: 'c1', title: 'Fix the login bug'),
          ]),
          repos: const GitRepositoriesOk([
            Repository(fullName: 'acme/driver-busminder-flutter'),
            Repository(fullName: 'acme/website'),
          ]),
        ),
      );
      await tester.pumpAndSettle();

      // The search field is present and we start on the normal content.
      expect(find.byKey(HomeSearchBar.fieldKey), findsOneWidget);
      expect(find.byKey(const ValueKey('home-search-results')), findsNothing);

      await tester.enterText(
          find.byKey(HomeSearchBar.fieldKey), 'busminder driver');
      await tester.pumpAndSettle();

      // Swapped to the filtered results.
      expect(find.byKey(const ValueKey('home-search-results')), findsOneWidget);
      expect(find.text('acme/driver-busminder-flutter'), findsOneWidget);
      expect(find.text('acme/website'), findsNothing);
      // The chat does not token-overlap this query → no Chats section.
      expect(find.text('Fix the login bug'), findsNothing);
    });

    testWidgets('typing "bug" shows the matching chat', (tester) async {
      await tester.pumpWidget(
        harness(
          chats: const AppConversationsOk([
            AppConversation(id: 'c1', title: 'Fix the login bug'),
            AppConversation(id: 'c2', title: 'Refactor auth flow'),
          ]),
          repos: const GitRepositoriesOk([
            Repository(fullName: 'acme/website'),
          ]),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'bug');
      await tester.pumpAndSettle();

      expect(find.text('Fix the login bug'), findsOneWidget);
      expect(find.text('Refactor auth flow'), findsNothing);
    });

    testWidgets('clearing the query restores the normal home content',
        (tester) async {
      await tester.pumpWidget(
        harness(
          chats: const AppConversationsOk([
            AppConversation(id: 'c1', title: 'Fix the login bug'),
          ]),
          repos: const GitRepositoriesOk([
            Repository(fullName: 'acme/website'),
          ]),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'bug');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-search-results')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home-search-clear')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-search-results')), findsNothing);
    });
  });

  group('scope filter chips (§3.6)', () {
    const chatsChip = ValueKey('home-search-chip-chats');
    const projectsChip = ValueKey('home-search-chip-projects');

    Widget harness() {
      return ProviderScope(
        overrides: [
          fakeLinkedProvidersOverride(),
          appConversationsSearchProvider.overrideWith(
            (ref, q) async => const AppConversationsOk([
              // Title contains "driver" → matches the query below.
              AppConversation(id: 'c1', title: 'driver crash fix'),
            ]),
          ),
          gitRepositoriesAllProvidersSearchProvider.overrideWith(
            (ref, q) async => const GitRepositoriesOk([
              Repository(fullName: 'acme/driver-busminder-flutter'),
            ]),
          ),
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

    testWidgets('chips appear only once the bar has text', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      // No query yet → no chips.
      expect(find.byKey(chatsChip), findsNothing);
      expect(find.byKey(projectsChip), findsNothing);

      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      // Typing reveals both chips, both selected by default.
      expect(find.byKey(chatsChip), findsOneWidget);
      expect(find.byKey(projectsChip), findsOneWidget);
      // Both kinds shown.
      expect(find.text('driver crash fix'), findsOneWidget);
      expect(find.text('acme/driver-busminder-flutter'), findsOneWidget);
    });

    testWidgets('deselecting Projects narrows to chats only', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(projectsChip));
      await tester.pumpAndSettle();

      expect(find.text('driver crash fix'), findsOneWidget);
      expect(find.text('acme/driver-busminder-flutter'), findsNothing);
    });

    testWidgets('deselecting Chats narrows to projects only', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(chatsChip));
      await tester.pumpAndSettle();

      expect(find.text('acme/driver-busminder-flutter'), findsOneWidget);
      expect(find.text('driver crash fix'), findsNothing);
    });

    testWidgets('the last selected chip cannot be deselected', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      // Turn Projects off, then try to turn Chats off too — the guard keeps
      // at least one kind in scope, so chats stay visible.
      await tester.tap(find.byKey(projectsChip));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(chatsChip));
      await tester.pumpAndSettle();

      expect(find.text('driver crash fix'), findsOneWidget);

      final chatsWidget = tester.widget<FilterChip>(find.byKey(chatsChip));
      expect(chatsWidget.selected, isTrue);
    });

    testWidgets('scope resets to both when the bar is cleared and reopened',
        (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      // Narrow to chats-only, then clear the bar.
      await tester.tap(find.byKey(projectsChip));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-search-clear')));
      await tester.pumpAndSettle();

      // Re-open: both chips selected again (scope reset).
      await tester.enterText(find.byKey(HomeSearchBar.fieldKey), 'driver');
      await tester.pumpAndSettle();

      final projectsWidget =
          tester.widget<FilterChip>(find.byKey(projectsChip));
      expect(projectsWidget.selected, isTrue);
      expect(find.text('acme/driver-busminder-flutter'), findsOneWidget);
    });
  });
}
