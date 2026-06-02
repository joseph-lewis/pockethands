// Tests for the collapsible "Recent chats" home section (GOCODE_HOME_UX
// §2.5; tracker: "Recent chats section shows 5 items by default; 'Show N
// more' expands to all. Collapsed/expanded state persists across app
// restarts.").
//
// Covers:
//   - The persistence layer: default collapsed (false), toggle persists,
//     bootstrap reflects a previously-persisted expanded state (the
//     "across app restarts" requirement).
//   - The widget: collapsed shows exactly the 5 most-recent chats plus a
//     "Show N more" affordance; expanding reveals all of them and flips the
//     button to "Show less"; the toggle is written through to the store.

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

/// Build [n] chats, newest-first by `lastUpdatedAt` (chat-0 newest).
List<AppConversation> _chats(int n) => [
      for (var i = 0; i < n; i++)
        AppConversation(
          id: 'chat-$i',
          title: 'chat $i',
          lastUpdatedAt: DateTime.utc(2026, 6, 2, 12).subtract(Duration(hours: i)),
        ),
    ];

Future<void> _pumpHome(
  WidgetTester tester, {
  required List<AppConversation> chats,
  required HomeRecentsExpandedStore store,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        homeRecentsExpandedStoreProvider.overrideWithValue(store),
        appConversationsSearchProvider
            .overrideWith((ref, q) async => AppConversationsOk(chats)),
        gitRepositoriesAllProvidersSearchProvider
            .overrideWith((ref, q) async => GitRepositoriesOk(const [])),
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
  group('HomeRecentsExpandedController persistence (§2.5)', () {
    test('defaults to collapsed (false) when nothing is stored', () async {
      final container = ProviderContainer(
        overrides: [
          homeRecentsExpandedStoreProvider
              .overrideWithValue(InMemoryHomeRecentsExpandedStore()),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(homeRecentsExpandedControllerProvider), isFalse);
    });

    test('setExpanded flips state and persists through the store', () async {
      final store = InMemoryHomeRecentsExpandedStore();
      final container = ProviderContainer(
        overrides: [
          homeRecentsExpandedStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(homeRecentsExpandedControllerProvider.notifier)
          .setExpanded(true);

      expect(container.read(homeRecentsExpandedControllerProvider), isTrue);
      expect(store.expandedForTest, isTrue,
          reason: 'toggle must be written through to the store');
    });

    test('bootstrap adopts a previously-persisted expanded state '
        '(persists across app restarts)', () async {
      // Simulate a returning user who expanded the section last session.
      final store = InMemoryHomeRecentsExpandedStore(initial: true);
      final container = ProviderContainer(
        overrides: [
          homeRecentsExpandedStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      // First read is the safe default (false) before the async load resolves.
      expect(container.read(homeRecentsExpandedControllerProvider), isFalse);
      // Let the fire-and-forget bootstrap microtask run.
      await Future<void>.delayed(Duration.zero);
      expect(container.read(homeRecentsExpandedControllerProvider), isTrue,
          reason: 'persisted expanded state must be restored on next launch');
    });

    test('prefs key matches the PRD §2.5 spelling', () {
      expect(homeRecentsExpandedPrefsKeyForTest(), 'home.recents_expanded');
    });
  });

  group('Recent chats collapsible widget (§2.5)', () {
    testWidgets('collapsed: shows 5 chats + "Show N more"', (tester) async {
      await _pumpHome(
        tester,
        chats: _chats(7),
        store: InMemoryHomeRecentsExpandedStore(),
      );

      // 5 most-recent chats render; the 6th/7th do not.
      for (final i in const [0, 1, 2, 3, 4]) {
        expect(find.byKey(ValueKey('home-chat-chat-$i')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-chat-chat-5')), findsNothing);
      expect(find.byKey(const ValueKey('home-chat-chat-6')), findsNothing);

      // The header shows the total count, and the "Show 2 more" affordance.
      expect(find.text('Recent chats (7)'), findsOneWidget);
      expect(find.text('Show 2 more'), findsOneWidget);
    });

    testWidgets('tapping "Show N more" expands to all chats + persists',
        (tester) async {
      final store = InMemoryHomeRecentsExpandedStore();
      await _pumpHome(tester, chats: _chats(7), store: store);

      await tester.tap(find.byKey(const ValueKey('home-recents-show-more')));
      await tester.pumpAndSettle();

      // All 7 chats now render.
      for (var i = 0; i < 7; i++) {
        expect(find.byKey(ValueKey('home-chat-chat-$i')), findsOneWidget);
      }
      // Button flips to "Show less" and the choice is persisted.
      expect(find.text('Show less'), findsOneWidget);
      expect(store.expandedForTest, isTrue);
    });

    testWidgets('5 or fewer chats: no toggle affordance', (tester) async {
      await _pumpHome(
        tester,
        chats: _chats(4),
        store: InMemoryHomeRecentsExpandedStore(),
      );

      for (var i = 0; i < 4; i++) {
        expect(find.byKey(ValueKey('home-chat-chat-$i')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('home-recents-show-more')), findsNothing);
      expect(find.byKey(const ValueKey('home-recents-toggle')), findsNothing);
      expect(find.text('Recent chats (4)'), findsOneWidget);
    });

    testWidgets('persisted-expanded store opens the section pre-expanded',
        (tester) async {
      await _pumpHome(
        tester,
        chats: _chats(7),
        store: InMemoryHomeRecentsExpandedStore(initial: true),
      );

      // Bootstrap restored the expanded state → all 7 visible, "Show less".
      for (var i = 0; i < 7; i++) {
        expect(find.byKey(ValueKey('home-chat-chat-$i')), findsOneWidget);
      }
      expect(find.text('Show less'), findsOneWidget);
    });
  });
}
