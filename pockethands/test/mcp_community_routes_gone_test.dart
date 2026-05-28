// AC-1 / AC-10(a) verification (PRD POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED).
//
// Asserts the Community Catalog routes are GONE from the live GoRouter
// table and that the replacement MCP surfaces are still registered.
// We inspect `router.configuration.routes` directly rather than driving
// navigation so the test is auth-independent (no sign-in redirect, no
// network) and deterministic.
//
// Note: AC-1 is primarily a *compile-time* guarantee — the route-name
// constants (McpCommunityScreen.routeName, etc.) were deleted, so any
// surviving `pushNamed` call site is a `dart analyze` error. This test
// is the runtime backstop: even if someone re-added a raw-string
// `/settings/mcp-community` GoRoute, it would fail here.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/onboarding/onboarding_completion_store.dart';

class _StubApiClient extends ApiClient {
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async =>
      const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
}

/// Recursively flattens every `GoRoute.path` in the route tree.
List<String> _allPaths(List<RouteBase> routes) {
  final out = <String>[];
  for (final r in routes) {
    if (r is GoRoute) out.add(r.path);
    out.addAll(_allPaths(r.routes));
  }
  return out;
}

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(_StubApiClient()),
        githubOAuthServiceProvider
            .overrideWithValue(_StubGitHubOAuthService()),
        accountStoreProvider.overrideWithValue(InMemoryAccountStore()),
        onboardingCompletionStoreProvider
            .overrideWithValue(InMemoryOnboardingCompletionStore()),
      ],
    );
    addTearDown(container.dispose);
  });

  // Pump a bare ProviderScope (NOT PocketHandsApp) so the test binding
  // exists without running the app's `initState` side-effects (lifecycle
  // observer / refresh timer). Reading `goRouterProvider` only builds the
  // GoRouter + its route config and the redirect listenable's two
  // `ref.listen` subscriptions — no timers, no live network.
  Future<List<String>> routePaths(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SizedBox(),
      ),
    );
    final router = container.read(goRouterProvider);
    return _allPaths(router.configuration.routes);
  }

  testWidgets('AC-1: Community Catalog routes are gone from the router',
      (tester) async {
    final paths = await routePaths(tester);
    expect(
      paths.where((p) => p.contains('mcp-community')),
      isEmpty,
      reason:
          '/settings/mcp-community and its sub-routes must be fully removed '
          '(PRD AC-1). Found a surviving route.',
    );
  });

  testWidgets(
      'replacement MCP routes are registered '
      '(AC-4 /settings/mcp, AC-6 recommended, AC-8 catalog, T-RC-8 dbmcp)',
      (tester) async {
    final paths = await routePaths(tester);
    expect(paths, contains('/settings/mcp')); // My MCP servers (AC-4)
    expect(paths, contains('/settings/mcp/recommended')); // Recommended (AC-6)
    expect(paths, contains('/settings/mcp-catalog')); // Server resources (AC-8)
    expect(paths, contains('/settings/dbmcp-projects')); // DBMCP (T-RC-8)
  });
}
