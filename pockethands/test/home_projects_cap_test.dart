// Tests for the home body's Projects-section behaviour.
//
// GOCODE_CHAT_HOME_UX §2.7 (tracker: "The Projects section no longer appears
// in the home body.") REMOVED the Projects section from the has-recents home
// layout: when the user has recent chats, the body shows ONLY recent chats —
// no Projects header, no project rows, no "Browse all N projects" row.
// Projects now live in the Projects tab (bottom nav) and the new-chat picker.
//
// The no-recents fallback (`_ProjectsPane`, full-height projects-only) is
// retained for now and is replaced by the inviting empty state in a later
// §2.7 tracker task; its 8-item cap (GOCODE_HOME_UX §2.6) still applies.
//
// Covers:
//   - With chats present: NO project rows and NO "Browse all" row render in
//     the home body (the Projects section is gone).
//   - With no chats (the full-height projects-only fallback): the
//     [kHomeProjectsCap] cap + "Browse all N projects" row still apply.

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
  group('Home body Projects section removed when chats exist (§2.7)', () {
    testWidgets(
        'with chats: NO project rows and NO "Browse all" row render',
        (tester) async {
      await _pumpHome(tester, chats: _chats(3), repos: _repos(10));

      // Recent chats DO render (the section that stays).
      expect(find.text('chat 0'), findsOneWidget);

      // The Projects section is GONE from the home body: no project rows…
      for (var i = 0; i < 10; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsNothing);
      }
      // …no "Browse all N projects" row…
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsNothing);
      // …and no "Projects" section header.
      expect(find.text('Projects'), findsNothing);
    });

    testWidgets(
        'with chats: even under the old 8-item cap, no projects render',
        (tester) async {
      await _pumpHome(tester, chats: _chats(3), repos: _repos(8));

      for (var i = 0; i < 8; i++) {
        expect(find.byKey(ValueKey('home-project-owner/repo-$i')),
            findsNothing);
      }
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsNothing);
      expect(find.text('Projects'), findsNothing);
    });
  });

  group('Home projects-only fallback 8-item cap (no chats, §2.6)', () {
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
