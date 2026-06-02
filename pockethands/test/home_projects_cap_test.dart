// Tests for the home "Projects" section 8-item cap (GOCODE_HOME_UX §2.6;
// tracker: "Projects section is a full scrollable list (not
// height-constrained to 50%); shows 8 items with a 'Browse all' button if
// more exist.").
//
// Covers:
//   - With chats present (the collapsible single-scroll layout): at most
//     [kHomeProjectsCap] project rows render, and a "Browse all N projects"
//     row appears when there are more than the cap.
//   - With no chats (the full-height projects-only layout): the same cap +
//     "Browse all N projects" row applies.
//   - At/under the cap: no "Browse all" row is shown.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_recents_expanded.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';

/// Returns `[]` for every request so any incidental REST fan-out (linked
/// providers, etc.) settles to a benign empty list instead of throwing
/// flutter_test's default HTTP 400.
class _EmptyJsonAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      utf8.encode('[]'),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Build [n] repos named `owner/repo-i`.
List<Repository> _repos(int n) => [
      for (var i = 0; i < n; i++) Repository(fullName: 'owner/repo-$i'),
    ];

/// Build [n] chats, newest-first by `lastUpdatedAt`. Their
/// `selectedRepository` is left null so the home projects order matches the
/// server order (no recency re-sort).
List<AppConversation> _chats(int n) => [
      for (var i = 0; i < n; i++)
        AppConversation(
          id: 'chat-$i',
          title: 'chat $i',
          lastUpdatedAt:
              DateTime.utc(2026, 6, 2, 12).subtract(Duration(hours: i)),
        ),
    ];

Future<void> _pumpHome(
  WidgetTester tester, {
  required List<AppConversation> chats,
  required List<Repository> repos,
}) async {
  // The home body is a single lazy ListView; give it a tall viewport so
  // every chat + project row is laid out (and thus findable) rather than
  // virtualised off-screen below the fold.
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        homeRecentsExpandedStoreProvider
            .overrideWithValue(InMemoryHomeRecentsExpandedStore()),
        appConversationsSearchProvider
            .overrideWith((ref, q) async => AppConversationsOk(chats)),
        gitRepositoriesAllProvidersSearchProvider
            .overrideWith((ref, q) async => GitRepositoriesOk(repos)),
        authenticatedDioProvider
            .overrideWithValue(Dio()..httpClientAdapter = _EmptyJsonAdapter()),
      ],
      child: const MaterialApp(
        home: Scaffold(body: HomeBody()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Home projects 8-item cap (§2.6)', () {
    testWidgets(
        'with chats: caps at 8 rows + shows "Browse all N projects" when more',
        (tester) async {
      await _pumpHome(tester, chats: _chats(3), repos: _repos(10));

      // Exactly the first 8 repos render; the 9th and 10th do not.
      for (var i = 0; i < kHomeProjectsCap; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-project-owner/repo-8')),
          findsNothing);
      expect(find.byKey(const ValueKey('home-project-owner/repo-9')),
          findsNothing);

      // The "Browse all N projects" row reports the FULL count (10).
      final browseAll = find.byKey(const ValueKey('home-projects-browse-all'));
      expect(browseAll, findsOneWidget);
      expect(find.text('Browse all 10 projects'), findsOneWidget);
    });

    testWidgets('with chats: exactly 8 projects → no "Browse all" row',
        (tester) async {
      await _pumpHome(tester, chats: _chats(3), repos: _repos(8));

      for (var i = 0; i < 8; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsNothing);
    });

    testWidgets('no chats: same cap + "Browse all N projects" row applies',
        (tester) async {
      await _pumpHome(tester, chats: const [], repos: _repos(12));

      for (var i = 0; i < kHomeProjectsCap; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-project-owner/repo-8')),
          findsNothing);
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsOneWidget);
      expect(find.text('Browse all 12 projects'), findsOneWidget);
    });

    testWidgets('no chats: 5 projects → all render, no "Browse all" row',
        (tester) async {
      await _pumpHome(tester, chats: const [], repos: _repos(5));

      for (var i = 0; i < 5; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsNothing);
    });
  });
}
