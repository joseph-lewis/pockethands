// T-N3 — the home greeting shows the TRUE TOTAL project count across linked
// providers (no flicker, no paint block).
//
// Background (PRD §0C): the original report was "the greeting shows '60
// projects' (first-page size) instead of the true total (~135)". The
// pagination fix (commit 8d229ae9) routed the home surfaces — INCLUDING the
// greeting's project count — through `gitRepositoriesAllProvidersSearchProvider`,
// which fans out across every linked provider and walks EVERY page via
// `searchAllLinkedProviders` → `searchAllPages` (following the server's
// `next_page_id` cursor). The greeting reads `repos.length` off that SAME
// shared provider, so it now reflects the full paginated total rather than a
// single server page.
//
// These tests LOCK that contract from two complementary angles, exactly as the
// T-N3 "Verify" criteria require:
//
//   1. PROVIDER (real service) — drive the live `GitRepositoriesService`
//      through a paginated fake transport and assert
//      `gitRepositoriesAllProvidersSearchProvider` returns the SUM of both
//      pages (135), not the first page (60), and that it actually followed the
//      cursor (≥2 repo-search requests). A single, terminal page returns that
//      page's exact count (guards an off-by-one / phantom page).
//
//   2. GREETING (widget) — with the count provider stubbed to a known total,
//      the greeting subline renders "<n> projects" inline, with NO blocking
//      spinner, so a slow project count never blocks first paint (guardrail 6).

import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/home/home_greeting_card.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';

const _baseUrl = 'https://oh.jeltechsolutions.com';

/// Forces the connectivity tri-state to ONLINE so the account-scoped repo read
/// takes the network path rather than the confirmed-offline short-circuit
/// (which would serve an empty cache without ever paginating — T-C8c). The
/// real plugin reports offline / throws under flutter_test.
class _OnlineConnectivitySource implements ConnectivitySource {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream<List<ConnectivityResult>>.empty();
}

/// Fake `LinkedProvidersController` resolving to a fixed list immediately, so
/// `homeLinkedProviderKinds` is deterministic (no real network round-trip).
class _FakeLinkedProvidersController extends LinkedProvidersController {
  _FakeLinkedProvidersController(this._providers);
  final List<LinkedProvider> _providers;

  @override
  Future<List<LinkedProvider>> build() async => _providers;
}

const _githubProvider = LinkedProvider(kind: 'github', username: 'octocat');

/// Serves a paginated `/git/repositories/search` response keyed on the
/// `page_id` cursor: page 1 carries `next_page_id` (only when a second page
/// exists), page 2 terminates with a null cursor. Every other endpoint settles
/// to a benign empty array. This drives the REAL `searchAllPages` walk so the
/// merged count reflects the summed total across pages, not a single page.
class _PaginatedAdapter implements HttpClientAdapter {
  _PaginatedAdapter({required this.page1Count, this.page2Count});

  /// Number of repos on the first page.
  final int page1Count;

  /// Number of repos on the second page; `null` ⇒ page 1 is terminal (the
  /// single-page / older-build control case — no `next_page_id`).
  final int? page2Count;

  /// How many times `/git/repositories/search` was requested — proves the walk
  /// actually followed the cursor onto page 2.
  int repoSearchCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!options.uri.path.contains('/git/repositories/search')) {
      return _json('[]');
    }
    repoSearchCalls++;
    final pageId = options.uri.queryParameters['page_id'];
    if (pageId == null || pageId.isEmpty) {
      return _json(jsonEncode(<String, Object?>{
        'items': _rows(0, page1Count),
        'next_page_id': page2Count == null ? null : 'PAGE2',
      }));
    }
    if (pageId == 'PAGE2' && page2Count != null) {
      // Indices continue past page 1 so every `full_name` is unique and the
      // merge keeps all rows.
      return _json(jsonEncode(<String, Object?>{
        'items': _rows(page1Count, page2Count!),
        'next_page_id': null,
      }));
    }
    return _json(jsonEncode(<String, Object?>{
      'items': <dynamic>[],
      'next_page_id': null,
    }));
  }

  @override
  void close({bool force = false}) {}

  static List<Map<String, Object>> _rows(int start, int count) => [
        for (var i = start; i < start + count; i++)
          <String, Object>{
            'full_name': 'octocat/repo-$i',
            'git_provider': 'github',
            'is_private': false,
          },
      ];

  ResponseBody _json(String body) => ResponseBody.fromBytes(
        utf8.encode(body),
        200,
        headers: const {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
}

Future<InMemoryAccountStore> _seededStore() async {
  final store = InMemoryAccountStore();
  await store.upsert(
    const Account(
      userId: 'github:1234567',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
  return store;
}

/// Resolve `gitRepositoriesAllProvidersSearchProvider` to a known total via the
/// REAL service + paginated transport, in an isolated container. Returns the
/// resolved result plus the adapter so the caller can assert the page walk.
Future<({GitRepositoriesResult result, int calls})> _resolveCount(
  _PaginatedAdapter adapter,
) async {
  final store = await _seededStore();
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      appDatabaseProvider.overrideWithValue(db),
      connectivitySourceProvider.overrideWithValue(_OnlineConnectivitySource()),
      authenticatedDioProvider
          .overrideWithValue(Dio()..httpClientAdapter = adapter),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(db.close);

  const query = GitRepositoriesAllProvidersQuery(
    baseUrl: _baseUrl,
    providers: ['github'],
  );
  final provider = gitRepositoriesAllProvidersSearchProvider(query);
  // Keep the autoDispose provider alive while its first read resolves.
  final sub = container.listen(provider, (_, _) {});
  addTearDown(sub.close);
  final result = await container.read(provider.future);
  return (result: result, calls: adapter.repoSearchCalls);
}

/// Pump just the (decorative) greeting with the project-count provider stubbed
/// to a fixed merged list, so the rendered subline is deterministic and free of
/// any cross-isolate cache/network timing.
Future<void> _pumpGreetingWith(
  WidgetTester tester, {
  required int projectCount,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final store = await _seededStore();
  final repos = [
    for (var i = 0; i < projectCount; i++)
      Repository(fullName: 'octocat/repo-$i', gitProvider: 'github'),
  ];

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountStoreProvider.overrideWithValue(store),
        linkedProvidersControllerProvider.overrideWith(
          () => _FakeLinkedProvidersController(const [_githubProvider]),
        ),
        // No active chats — isolate the project count from the chat count.
        appConversationsSearchProvider
            .overrideWith((ref, q) async => const AppConversationsOk([])),
        // The greeting's project count comes from this shared provider; stub it
        // to a known merged total (what the paginated walk in `_resolveCount`
        // proves is correct) so this widget test stays deterministic.
        gitRepositoriesAllProvidersSearchProvider.overrideWith(
          (ref, q) async => GitRepositoriesOk(repos),
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(body: HomeGreetingCard()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('T-N3 — provider returns the true total across pages', () {
    test('sums both pages (not the first-page size) and walks the cursor',
        () async {
      // 60 on page 1 + 75 on page 2 == 135 — the exact shape of the original
      // "shows 60, should show 135" bug.
      final adapter = _PaginatedAdapter(page1Count: 60, page2Count: 75);
      final r = await _resolveCount(adapter);

      expect(r.result, isA<GitRepositoriesOk>());
      expect(
        (r.result as GitRepositoriesOk).items.length,
        135,
        reason: 'the count must be the summed total across all pages (135), '
            'never the first server page (60).',
      );
      expect(
        r.calls,
        greaterThanOrEqualTo(2),
        reason: 'searchAllPages must follow next_page_id onto page 2.',
      );
    });

    test('a single terminal page yields that page\'s exact count', () async {
      // No `next_page_id` (older build / fits in one page) → exactly that page.
      final adapter = _PaginatedAdapter(page1Count: 7);
      final r = await _resolveCount(adapter);

      expect(r.result, isA<GitRepositoriesOk>());
      expect((r.result as GitRepositoriesOk).items.length, 7);
    });
  });

  group('T-N3 — greeting renders the true total (no paint block)', () {
    testWidgets('shows "<true total> projects" inline with no blocking spinner',
        (tester) async {
      await _pumpGreetingWith(tester, projectCount: 135);

      final card = find.byKey(const ValueKey('home-greeting-card'));
      expect(card, findsOneWidget);
      expect(
        find.text('0 chats active  ·  135 projects'),
        findsOneWidget,
        reason: 'greeting must surface the full total, not a capped page size.',
      );
      // The greeting reads `repos.length` off `valueOrNull` and never gates on
      // a spinner, so a slow project count can never block first paint.
      expect(
        find.descendant(
          of: card,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
        reason: 'the greeting is decorative — it never shows a spinner.',
      );
    });

    testWidgets('pluralizes a single project correctly', (tester) async {
      await _pumpGreetingWith(tester, projectCount: 1);
      expect(find.text('0 chats active  ·  1 project'), findsOneWidget);
    });
  });
}
