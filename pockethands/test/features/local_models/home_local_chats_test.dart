// Tests for the home "Recent chats" UNION of on-device (local) chats
// (Offline-Ask PRD §4.7 / tracker T-L6b1).
//
// Covers:
//   - A `local:`-prefixed chat renders in the SAME recents list as server
//     chats, carrying the "On-device" badge.
//   - Server chats are NOT badged (the badge is local-only; non-local rows
//     stay byte-for-byte unchanged).
//   - When there are no local chats, the list is exactly the server list and
//     no "On-device" badge appears.
//   - Local + server chats interleave by recency (newest first), driven by the
//     shared [mergeHomeRecentItems] sort.
//
// The local-chat provider is OVERRIDDEN with a static stream so NO real drift
// watch runs during pump (the project's drift-in-widget-tests guardrail).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_recents_expanded.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';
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

Future<void> _pumpHome(
  WidgetTester tester, {
  required List<AppConversation> serverChats,
  required List<AppConversation> localChats,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        homeRecentsExpandedStoreProvider
            .overrideWithValue(InMemoryHomeRecentsExpandedStore()),
        appConversationsSearchProvider
            .overrideWith((ref, q) async => AppConversationsOk(serverChats)),
        // Static stream → no real drift watch runs during pump.
        localHomeConversationsProvider
            .overrideWith((ref) => Stream.value(localChats)),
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

AppConversation _serverChat(String id, {DateTime? at}) => AppConversation(
      id: id,
      title: 'server $id',
      lastUpdatedAt: at ?? DateTime.utc(2026, 6, 2, 12),
    );

/// Build a local-chat row exactly as [localHomeConversationsProvider] would
/// (a `local:`-prefixed id) so the row gets badged "On-device".
AppConversation _localChat(String rawId, {String? title, DateTime? at}) =>
    AppConversation(
      id: LocalChatRepository.ensureLocalId(rawId),
      title: title ?? 'local $rawId',
      status: AppConversationStatus.idle,
      lastUpdatedAt: at ?? DateTime.utc(2026, 6, 2, 12),
    );

void main() {
  group('Home recents union of on-device chats (T-L6b1)', () {
    testWidgets('a local chat renders in the recents list with an '
        '"On-device" badge', (tester) async {
      await _pumpHome(
        tester,
        serverChats: [_serverChat('s1')],
        localChats: [_localChat('abc', title: 'my local chat')],
      );

      // Both rows render.
      expect(find.byKey(const ValueKey('home-chat-s1')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('home-chat-local:abc')),
        findsOneWidget,
      );
      expect(find.text('my local chat'), findsOneWidget);

      // Exactly one "On-device" badge — on the local row, not the server row.
      expect(
        find.byKey(const ValueKey('home-ondevice-badge')),
        findsOneWidget,
      );
      expect(find.text('On-device'), findsOneWidget);
    });

    testWidgets('no local chats → no badge, server rows unchanged',
        (tester) async {
      await _pumpHome(
        tester,
        serverChats: [_serverChat('s1'), _serverChat('s2')],
        localChats: const [],
      );

      expect(find.byKey(const ValueKey('home-chat-s1')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-chat-s2')), findsOneWidget);
      // No on-device badge anywhere when there are no local chats.
      expect(
        find.byKey(const ValueKey('home-ondevice-badge')),
        findsNothing,
      );
    });

    testWidgets('local + server chats interleave by recency (newest first)',
        (tester) async {
      // Local chat is the NEWEST → it must sort above the older server chat.
      await _pumpHome(
        tester,
        serverChats: [
          _serverChat('s1', at: DateTime.utc(2026, 6, 2, 10)),
        ],
        localChats: [
          _localChat('newest', at: DateTime.utc(2026, 6, 2, 14)),
        ],
      );

      final localPos = tester
          .getTopLeft(find.byKey(const ValueKey('home-chat-local:newest')))
          .dy;
      final serverPos =
          tester.getTopLeft(find.byKey(const ValueKey('home-chat-s1'))).dy;
      expect(localPos, lessThan(serverPos),
          reason: 'the newer on-device chat must render above the older '
              'server chat');
    });
  });
}
