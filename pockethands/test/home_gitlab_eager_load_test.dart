// Tests for T14a — GitLab projects eager-load on home.
//
// The concrete bug: GitLab projects sometimes didn't show on Home until a
// manual Projects→GitLab visit. `homeLinkedProviderKinds` returned
// `['github']` while `linkedProvidersControllerProvider` was still loading,
// and the repo family provider is `autoDispose` (re-fetch on every
// provider-set change, no cache) — so the GitHub-only result rendered first
// and the swap to the combined query was racy.
//
// The fix gates the projects repo fetch on the linked-providers list having
// resolved, then fans out across EVERY linked kind in one query.
//
// Covered here:
//   1. provider-kinds: `homeLinkedProviderKinds` includes 'gitlab' when a
//      GitLab link exists (and stays GitHub-only when only GitHub is linked).
//   2. projects section: once linked providers resolve to GitHub + GitLab,
//      HomeBody fans the repo search out to BOTH kinds (the wire-level
//      requests carry both `?provider=github` and `?provider=gitlab`), and
//      both repos render.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_recents_expanded.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';

/// Fake `LinkedProvidersController` whose `build()` returns a fixed list
/// immediately — simulates "only GitHub linked" vs "GitHub + GitLab linked"
/// without going through the real `LinkedProvidersService`.
class _FakeLinkedProvidersController extends LinkedProvidersController {
  _FakeLinkedProvidersController(this._providers);
  final List<LinkedProvider> _providers;

  @override
  Future<List<LinkedProvider>> build() async => _providers;
}

const _githubProvider = LinkedProvider(kind: 'github', username: 'octocat');
const _gitlabProvider = LinkedProvider(kind: 'gitlab', username: 'gl-user');

/// Records every outgoing request and returns provider-specific repo rows
/// keyed on the `?provider=` query param, so the projects fan-out can be
/// asserted at the wire level AND the resulting rows render.
class _ProviderAwareAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final provider = options.uri.queryParameters['provider'];
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(_rowsFor(provider))),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}

  /// Provider kinds the projects section fanned out to (deduped).
  Set<String?> get repoProviders => requests
      .where((r) => r.uri.path.contains('/git/repositories/search'))
      .map((r) => r.uri.queryParameters['provider'])
      .toSet();

  static List<Map<String, Object>> _rowsFor(String? provider) {
    switch (provider) {
      case 'gitlab':
        return const [
          <String, Object>{
            'full_name': 'group/lab-proj',
            'git_provider': 'gitlab',
            'is_private': false,
          },
        ];
      case 'github':
        return const [
          <String, Object>{
            'full_name': 'octocat/Hello-World',
            'git_provider': 'github',
            'is_private': false,
          },
        ];
      default:
        // Anything else (linked-providers GET, conversations search, …)
        // settles to a benign empty JSON array.
        return const <Map<String, Object>>[];
    }
  }
}

Dio _dioWith(_ProviderAwareAdapter adapter) =>
    Dio()..httpClientAdapter = adapter;

/// Captures a [WidgetRef] so the pure `homeLinkedProviderKinds(ref)` helper
/// can be evaluated inside a `ProviderScope` and surfaced for assertion.
class _KindsProbe extends ConsumerWidget {
  const _KindsProbe();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kinds = homeLinkedProviderKinds(ref);
    return Text(kinds.join(','), textDirection: TextDirection.ltr);
  }
}

Future<void> _pumpKindsProbe(
  WidgetTester tester, {
  required List<LinkedProvider> linked,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        linkedProvidersControllerProvider
            .overrideWith(() => _FakeLinkedProvidersController(linked)),
      ],
      child: const _KindsProbe(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpHome(
  WidgetTester tester, {
  required List<LinkedProvider> linked,
  required _ProviderAwareAdapter adapter,
}) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        homeRecentsExpandedStoreProvider
            .overrideWithValue(InMemoryHomeRecentsExpandedStore()),
        // No chats — the projects-only full-height layout — so we focus on
        // the repo fan-out without seeding chat rows.
        appConversationsSearchProvider
            .overrideWith((ref, q) async => const AppConversationsOk([])),
        linkedProvidersControllerProvider
            .overrideWith(() => _FakeLinkedProvidersController(linked)),
        authenticatedDioProvider.overrideWithValue(_dioWith(adapter)),
      ],
      child: const MaterialApp(
        home: Scaffold(body: HomeBody()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('T14a — home provider-kinds', () {
    testWidgets('includes gitlab when a GitLab link exists', (tester) async {
      await _pumpKindsProbe(
        tester,
        linked: const [_githubProvider, _gitlabProvider],
      );
      expect(find.text('github,gitlab'), findsOneWidget);
    });

    testWidgets('stays GitHub-only when only GitHub is linked',
        (tester) async {
      await _pumpKindsProbe(tester, linked: const [_githubProvider]);
      expect(find.text('github'), findsOneWidget);
    });
  });

  group('T14a — home projects fan-out', () {
    testWidgets(
        'requests BOTH kinds once linked providers resolve to GitHub + GitLab',
        (tester) async {
      final adapter = _ProviderAwareAdapter();
      await _pumpHome(
        tester,
        linked: const [_githubProvider, _gitlabProvider],
        adapter: adapter,
      );

      // The projects section fanned a repo search out to BOTH linked kinds
      // (the gated combined query), not GitHub-only.
      expect(
        adapter.repoProviders,
        containsAll(<String>{'github', 'gitlab'}),
        reason: 'Projects section must request both linked provider kinds '
            'so GitLab repos eager-load on home (T14a).',
      );

      // Both providers' repos render in the merged projects list.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(find.text('group/lab-proj'), findsOneWidget);
    });
  });
}
