// Widget test for `ProjectListScreen` provider-filter chips (T-GL-F14).
//
// Acceptance criteria from `.ralph/tracker.md` T-GL-F14:
//
//   1. Initial render shows chips + GitHub repos (when only GitHub
//      linked) or BOTH chips' repos (when GitHub + GitLab linked).
//   2. Tapping the GitLab chip filters to GitLab-only repos.
//   3. The provider badge per `ListTile` is rendered.
//
// Strategy: drive the real `ProjectListScreen` widget under a
// `ProviderScope` that overrides:
//
//   * `linkedProvidersControllerProvider`  → fake AsyncNotifier whose
//     `build()` synchronously returns either `[github]` or
//     `[github, gitlab]`, so the screen takes the right
//     "gitlabLinked"-aware branch in `_resolveTarget()`.
//
//   * `authenticatedDioProvider`           → Dio backed by a recording
//     `HttpClientAdapter` that returns provider-specific repo rows
//     keyed on the `?provider=` query param. Lets us assert what URLs
//     the screen fans out to AND render the resulting list.
//
//   * `projectSearchDebounceProvider`      → `Duration.zero` so we
//     never need to advance fake timers.
//
//   * `projectProviderFilterProvider`      → reset to `.all` per test
//     so a previous test's tap doesn't bleed into the current run
//     (the StateProvider is module-scoped).
//
// We render `ProjectListScreen` inside a bare `MaterialApp(home: …)`
// (NOT the full `PocketHandsApp` + go_router) so the screen mounts
// without the auth-redirect dance. Row taps inside the screen call
// `context.goNamed(ProjectDetailScreen.routeName)`, which would throw
// without a router — but this test never taps a row, only chips, so
// the lack of a router never bites.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/projects/project_list_screen.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';

/// Records every outgoing request and returns provider-specific rows so
/// the rendered `ListTile`s carry the right `gitProvider` field.
class _ProviderAwareAdapter implements HttpClientAdapter {
  _ProviderAwareAdapter({this.statusCode = 200});

  final int statusCode;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final provider = options.uri.queryParameters['provider'];
    final rows = _rowsFor(provider);
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(rows)),
      statusCode,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}

  /// Returns the canned response shape. When the screen omits
  /// `?provider=` (single-GitHub linked + "All" filter), the server
  /// applies its current default → GitHub rows. The fan-out path
  /// (`searchAllLinkedProviders`) always passes an explicit
  /// `?provider=`, so the `null` branch only fires on the single-link
  /// happy path.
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
      case null:
        return const [
          <String, Object>{
            'full_name': 'octocat/Hello-World',
            'git_provider': 'github',
            'is_private': false,
          },
        ];
      default:
        return const <Map<String, Object>>[];
    }
  }
}

/// Fake `LinkedProvidersController` whose `build()` returns a fixed
/// list immediately. Lets each test simulate "only GitHub linked" vs
/// "GitHub + GitLab linked" without going through `LinkedProvidersService`.
class _FakeLinkedProvidersController extends LinkedProvidersController {
  _FakeLinkedProvidersController(this._providers);
  final List<LinkedProvider> _providers;

  @override
  Future<List<LinkedProvider>> build() async => _providers;
}

const _githubProvider = LinkedProvider(kind: 'github', username: 'octocat');
const _gitlabProvider = LinkedProvider(kind: 'gitlab', username: 'gl-user');

Dio _dioWith(_ProviderAwareAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

/// Wraps `ProjectListScreen` in a bare `MaterialApp` + `ProviderScope`
/// with the overrides every test needs. Returns the adapter so tests
/// can inspect the captured requests.
ProviderScope _harness({
  required List<LinkedProvider> linked,
  required _ProviderAwareAdapter adapter,
}) {
  return ProviderScope(
    overrides: [
      authenticatedDioProvider.overrideWithValue(_dioWith(adapter)),
      linkedProvidersControllerProvider
          .overrideWith(() => _FakeLinkedProvidersController(linked)),
      projectSearchDebounceProvider.overrideWithValue(Duration.zero),
      // Reset the screen-level state so a tap in a prior test doesn't
      // bleed into this one — `StateProvider` is module-scoped.
      projectProviderFilterProvider
          .overrideWith((_) => ProjectProviderFilter.all),
    ],
    child: const MaterialApp(home: ProjectListScreen()),
  );
}

void main() {
  group('ProjectListScreen provider-filter (T-GL-F14)', () {
    testWidgets(
        'only GitHub linked → All + GitHub chips, no GitLab chip, '
        'GitHub repos visible with provider badge',
        (tester) async {
      final adapter = _ProviderAwareAdapter();
      await tester
          .pumpWidget(_harness(linked: const [_githubProvider], adapter: adapter));
      await tester.pumpAndSettle();

      // Chip row: All + GitHub render, GitLab chip is suppressed.
      expect(find.byKey(const ValueKey('provider-filter-all')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('provider-filter-github')), findsOneWidget);
      expect(find.byKey(const ValueKey('provider-filter-gitlab')),
          findsNothing);

      // Default selection is "All". With only GitHub linked the screen
      // takes the single-provider branch and pins `?provider=github`
      // explicitly — the OpenHands V1 `/git/repositories/search` endpoint
      // declares `provider` as a REQUIRED query param and returns 422 if
      // it's omitted (regression fix: production was returning HTTP 422
      // here before we always-sent the provider). Confirm the row +
      // badge rendered.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('repo-provider-badge-github')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('repo-provider-badge-gitlab')),
        findsNothing,
      );

      // Wire-level sanity: at least one request fired, and the
      // single-link "All" path pins `?provider=github` (was a bug — the
      // server returns 422 for missing required query params).
      expect(adapter.requests, isNotEmpty);
      expect(
        adapter.requests.last.uri.queryParameters['provider'],
        'github',
        reason:
            'Single-link "All" filter must always send provider=github so '
            'the V1 endpoint does not 422 on a missing required param.',
      );
    });

    testWidgets(
        'GitHub + GitLab linked → All renders both chips and merged repos '
        'from both providers',
        (tester) async {
      final adapter = _ProviderAwareAdapter();
      await tester.pumpWidget(_harness(
        linked: const [_githubProvider, _gitlabProvider],
        adapter: adapter,
      ));
      await tester.pumpAndSettle();

      // All three chips present.
      expect(find.byKey(const ValueKey('provider-filter-all')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('provider-filter-github')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('provider-filter-gitlab')), findsOneWidget);

      // "All" with two linked providers → fan-out across both.
      final providers = adapter.requests
          .map((r) => r.uri.queryParameters['provider'])
          .toSet();
      expect(providers, containsAll(<String>{'github', 'gitlab'}),
          reason: 'All-filter must fan out a request per linked provider');

      // Merged list: both rows show with provider-specific badges.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(find.text('group/lab-proj'), findsOneWidget);
      expect(find.byKey(const ValueKey('repo-provider-badge-github')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('repo-provider-badge-gitlab')),
          findsOneWidget);
    });

    testWidgets(
        'tapping the GitLab chip filters to GitLab-only repos',
        (tester) async {
      final adapter = _ProviderAwareAdapter();
      await tester.pumpWidget(_harness(
        linked: const [_githubProvider, _gitlabProvider],
        adapter: adapter,
      ));
      await tester.pumpAndSettle();

      // Initial state: All → both repos render.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(find.text('group/lab-proj'), findsOneWidget);

      // Tap the GitLab chip.
      await tester.tap(find.byKey(const ValueKey('provider-filter-gitlab')));
      await tester.pumpAndSettle();

      // The GitLab-only repo remains; the GitHub repo is gone because
      // the screen now hits the single-provider `?provider=gitlab`
      // branch, which the fake adapter responds to with the lab rows
      // only.
      expect(find.text('group/lab-proj'), findsOneWidget);
      expect(find.text('octocat/Hello-World'), findsNothing);

      // Badge sanity — only the gitlab badge survives the filter.
      expect(find.byKey(const ValueKey('repo-provider-badge-gitlab')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('repo-provider-badge-github')),
          findsNothing);

      // The last fired request is the single-provider gitlab search.
      expect(
        adapter.requests.last.uri.queryParameters['provider'],
        'gitlab',
        reason: 'GitLab chip selection must pin the search to ?provider=gitlab',
      );
    });

    testWidgets(
        'a 403 from the repo search renders the non-alarming Reconnect '
        'state (T-6), not "session expired"', (tester) async {
      // Only GitHub linked + "All" filter → single-provider path pins
      // provider=github; a 403 there means the provider OAuth token is
      // missing → GitRepositoriesProviderNotConnected('github'). The
      // screen must show "Reconnect GitHub", NOT the misleading
      // "Sign-in required" of the 401/expired-session path.
      final adapter = _ProviderAwareAdapter(statusCode: 403);
      await tester.pumpWidget(
        _harness(linked: const [_githubProvider], adapter: adapter),
      );
      await tester.pumpAndSettle();

      expect(find.text("Couldn't read your repositories"), findsOneWidget);
      expect(find.text('Reconnect GitHub'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('projects-reconnect-provider')),
        findsOneWidget,
      );
      // The misleading session-expired copy must NOT appear on a 403.
      expect(find.text('Sign-in required'), findsNothing);
    });

    testWidgets(
        'GitLab chip falls back to "All" once GitLab is unlinked '
        '(no permanently-empty list)',
        (tester) async {
      // Pre-seed the screen-level filter to `.gitlab` to mimic the user
      // having selected the GitLab chip on a prior session. The current
      // session reports only GitHub linked — the `_resolveTarget`
      // fallback should swap them back onto the "All" path so they
      // don't stare at an empty list.
      final adapter = _ProviderAwareAdapter();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authenticatedDioProvider.overrideWithValue(_dioWith(adapter)),
            linkedProvidersControllerProvider.overrideWith(
                () => _FakeLinkedProvidersController(const [_githubProvider])),
            projectSearchDebounceProvider.overrideWithValue(Duration.zero),
            projectProviderFilterProvider
                .overrideWith((_) => ProjectProviderFilter.gitlab),
          ],
          child: const MaterialApp(home: ProjectListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // GitHub row renders (proves the screen ran the GitHub-default
      // single-link branch instead of the dead gitlab-only path).
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      // No gitlab badge because no gitlab repos came back.
      expect(find.byKey(const ValueKey('repo-provider-badge-gitlab')),
          findsNothing);
      // And the GitLab chip itself is hidden (gitlabLinked == false).
      expect(find.byKey(const ValueKey('provider-filter-gitlab')),
          findsNothing);
    });
  });
}
