// Tests for surfacing synced IDE chats on the home "Recent chats" list (T-N4,
// PRD §3 / FUTURE_PRD_IDE_CHAT_LINK):
//
//   "Synced IDE chats appear on the home Recent list (badged read-only) and the
//    external-IDE notification deep-links into the synced chat, not Home."
//
// Covers:
//   - The pure merge/ordering ([mergeHomeRecentItems]): synced transcripts are
//     interleaved with normal chats by recency (newest first); undated rows sink
//     to the bottom with a stable chats-before-synced tie-break.
//   - The widget: a synced transcript renders in the home recent list with a
//     "Synced" read-only badge and taps through to the read-only viewer
//     (ExternalIdeChatScreen); normal chats are unaffected; the collapse count
//     spans both sources; an empty synced list leaves the home exactly as today
//     (no regression / per-account isolation — only the signed-in user's synced
//     chats, which the fake supplies).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_recents_expanded.dart';
import 'package:pockethands/features/ide_chats/external_ide_chat_screen.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';

/// Returns `[]` for every request so any incidental REST fan-out settles to a
/// benign empty list instead of throwing flutter_test's default HTTP 400.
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

AppConversation _chat(String id, DateTime ts) =>
    AppConversation(id: id, title: 'chat $id', lastUpdatedAt: ts);

IdeChatSummary _synced(String id, {DateTime? ts, String source = 'cursor'}) =>
    IdeChatSummary(
      externalChatId: id,
      source: source,
      status: 'finished',
      messageCount: 3,
      project: 'my-project',
      title: 'synced $id',
      updatedAt: ts,
    );

Future<void> _pumpHome(
  WidgetTester tester, {
  required List<AppConversation> chats,
  required List<IdeChatSummary> synced,
  HomeRecentsExpandedStore? store,
  List<String>? routedIdeChatIds,
}) async {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        name: 'home',
        builder: (c, s) => const Scaffold(body: HomeBody()),
      ),
      GoRoute(
        path: '/ide-chat/:id',
        name: ExternalIdeChatScreen.routeName,
        builder: (c, s) {
          routedIdeChatIds?.add(s.pathParameters['id'] ?? '');
          return const Scaffold(body: Text('ide-chat-screen'));
        },
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        homeRecentsExpandedStoreProvider
            .overrideWithValue(store ?? InMemoryHomeRecentsExpandedStore()),
        appConversationsSearchProvider
            .overrideWith((ref, q) async => AppConversationsOk(chats)),
        gitRepositoriesAllProvidersSearchProvider
            .overrideWith((ref, q) async => GitRepositoriesOk(const [])),
        homeSyncedIdeChatsProvider.overrideWith((ref, baseUrl) async => synced),
        authenticatedDioProvider
            .overrideWithValue(Dio()..httpClientAdapter = _EmptyJsonAdapter()),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('mergeHomeRecentItems ordering (T-N4)', () {
    test('interleaves synced transcripts with chats by recency (newest first)',
        () {
      final chats = [
        _chat('a', DateTime.utc(2026, 6, 5, 10)), // oldest
        _chat('b', DateTime.utc(2026, 6, 5, 14)), // newest overall
      ];
      final synced = [
        _synced('s1', ts: DateTime.utc(2026, 6, 5, 12)), // middle
      ];

      final merged = mergeHomeRecentItems(chats, synced);

      expect(merged.map(_idOf), ['b', 's1', 'a']);
      expect(merged[1], isA<HomeRecentSyncedChat>());
    });

    test('undated rows sink to the bottom, chats before synced (stable)', () {
      final datedChat = _chat('a', DateTime.utc(2026, 6, 5, 10));
      final undatedChat = const AppConversation(id: 'uc', title: 'uc');
      final datedSynced = _synced('s', ts: DateTime.utc(2026, 6, 5, 12));
      final undatedSynced = _synced('us'); // no timestamp

      final merged = mergeHomeRecentItems(
        [datedChat, undatedChat],
        [datedSynced, undatedSynced],
      );

      // Dated rows first (s @12 then a @10), then the undated tail with the
      // chat ahead of the synced (insertion-order tie-break).
      expect(merged.map(_idOf), ['s', 'a', 'uc', 'us']);
    });

    test('empty synced → chats only; empty chats → synced only', () {
      final chats = [_chat('a', DateTime.utc(2026, 6, 5, 10))];
      final synced = [_synced('s', ts: DateTime.utc(2026, 6, 5, 12))];

      expect(
        mergeHomeRecentItems(chats, const []).map(_idOf),
        ['a'],
      );
      expect(
        mergeHomeRecentItems(const [], synced).map(_idOf),
        ['s'],
      );
    });
  });

  group('home synced surfacing widget (T-N4)', () {
    testWidgets('synced chat renders with a "Synced" badge, interleaved',
        (tester) async {
      await _pumpHome(
        tester,
        chats: [
          _chat('a', DateTime.utc(2026, 6, 5, 10)),
          _chat('b', DateTime.utc(2026, 6, 5, 14)),
        ],
        synced: [_synced('s1', ts: DateTime.utc(2026, 6, 5, 12))],
      );

      // The synced row + its read-only badge are present.
      expect(
        find.byKey(const ValueKey('home-synced-chat-s1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home-synced-badge')), findsOneWidget);
      expect(find.text('synced s1'), findsOneWidget);
      expect(find.text('Synced'), findsOneWidget);

      // Normal chats are unaffected and still rendered.
      expect(find.byKey(const ValueKey('home-chat-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-chat-b')), findsOneWidget);

      // The header count spans BOTH sources (2 chats + 1 synced = 3).
      expect(find.text('Recent chats (3)'), findsOneWidget);
    });

    testWidgets('tapping a synced row opens the read-only viewer',
        (tester) async {
      final routed = <String>[];
      await _pumpHome(
        tester,
        chats: [_chat('a', DateTime.utc(2026, 6, 5, 10))],
        synced: [_synced('s1', ts: DateTime.utc(2026, 6, 5, 12))],
        routedIdeChatIds: routed,
      );

      await tester.tap(find.byKey(const ValueKey('home-synced-chat-s1')));
      await tester.pumpAndSettle();

      expect(routed, contains('s1'));
      expect(find.text('ide-chat-screen'), findsOneWidget);
    });

    testWidgets('no synced chats → no synced rows/badge (home unchanged)',
        (tester) async {
      await _pumpHome(
        tester,
        chats: [_chat('a', DateTime.utc(2026, 6, 5, 10))],
        synced: const [],
      );

      expect(find.byKey(const ValueKey('home-synced-badge')), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.byKey(const ValueKey('home-chat-a')), findsOneWidget);
      expect(find.text('Recent chats (1)'), findsOneWidget);
    });

    testWidgets('synced chats surface even with zero in-app chats',
        (tester) async {
      await _pumpHome(
        tester,
        chats: const [],
        synced: [_synced('s1', ts: DateTime.utc(2026, 6, 5, 12))],
      );

      // Top "Recent chats" pane appears for a synced-only list.
      expect(find.byKey(const ValueKey('home-synced-chat-s1')), findsOneWidget);
      expect(find.text('Recent chats (1)'), findsOneWidget);
    });
  });
}

String _idOf(HomeRecentItem item) => switch (item) {
      HomeRecentChat(:final conv) => conv.id,
      HomeRecentSyncedChat(:final summary) => summary.externalChatId,
    };
