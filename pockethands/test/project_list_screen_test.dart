// Tests for ProjectListScreen (PRD §7.2, tracker M3).
//
// Covers:
//   - The Repository decoder handles bare-array and `{items:[...]}`
//     payloads, ignores malformed rows, and tolerates missing optional
//     fields.
//   - GitRepositoriesService hits the correct URL with `provider=github`
//     and the user's search query, returns the right typed result for
//     2xx / 401 / 5xx.
//   - The screen renders an empty state, an error state, an
//     unauthorized state, and a populated list — and re-fires the
//     request after the search query is updated.
//   - The HomeScreen has a "Projects" entry point that goes to the
//     ProjectListScreen route.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/project_list_screen.dart';
import 'package:pockethands/features/projects/repository.dart';

/// Captures the URL + query parameters of every request and returns a
/// programmable response. Mirrors the helper used in
/// `auth_interceptor_test.dart`.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({
    this.statusCode = 200,
    this.body = const <Map<String, Object?>>[],
  });

  int statusCode;
  Object body;
  final List<RequestOptions> requests = <RequestOptions>[];

  void reply({required int statusCode, Object body = const <Object>[]}) {
    this.statusCode = statusCode;
    this.body = body;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    // The auth controller probes two boot-time gates to validate the stored
    // JWT: the original FIRST_RUN config endpoint (/api/v1/web-client/config,
    // T-FR-2) and the stronger identity probe added by the "Login With Either"
    // PRD (/api/v1/auth/whoami, T-LE-F8). These widget tests render the app as
    // a signed-in user, so always answer BOTH boot gates with 200 (valid).
    // The per-test [statusCode] is meant for the *feature* endpoint under
    // test, not the boot-time auth gate (a blanket 401 would otherwise sign
    // the user out — via whoami → JwtBootstrapResult.expired — before the
    // user could ever reach ProjectListScreen).
    if (options.uri.path == '/api/v1/web-client/config') {
      return ResponseBody.fromBytes(
        utf8.encode('{}'),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (options.uri.path == '/api/v1/auth/whoami') {
      // Minimal valid whoami body — `canonical_user_id` is the only
      // load-bearing field (WhoamiState.fromJson); matches the seeded
      // active account so the boot probe resolves to a valid session.
      return ResponseBody.fromBytes(
        utf8.encode('{"canonical_user_id":"github:42","login":"octocat"}'),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    final bytes = utf8.encode(jsonEncode(body));
    return ResponseBody.fromBytes(
      bytes,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StubApiClient extends ApiClient {
  _StubApiClient();
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
  }
}

/// Builds a `Dio` whose transport is the supplied [_FakeAdapter] and
/// wraps it in the same provider key (`authenticatedDioProvider`) the
/// service reads from. We deliberately skip the real `AuthInterceptor`
/// for these tests — the headers it adds are covered separately in
/// `auth_interceptor_test.dart`.
Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      // Synchronous debounce so widget tests don't need
      // `tester.pump(kProjectSearchDebounce)`.
      projectSearchDebounceProvider.overrideWithValue(Duration.zero),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('Repository.fromJson / listFromJson', () {
    test('decodes a well-formed row', () {
      final r = Repository.fromJson({
        'full_name': 'octocat/Hello-World',
        'git_provider': 'github',
        'is_private': true,
        'description': 'My first repository',
      });
      expect(r, isNotNull);
      expect(r!.fullName, 'octocat/Hello-World');
      expect(r.owner, 'octocat');
      expect(r.name, 'Hello-World');
      expect(r.gitProvider, 'github');
      expect(r.isPrivate, isTrue);
      expect(r.description, 'My first repository');
    });

    test('defaults git_provider to "github" and isPrivate to false', () {
      final r = Repository.fromJson({'full_name': 'a/b'});
      expect(r, isNotNull);
      expect(r!.gitProvider, 'github');
      expect(r.isPrivate, isFalse);
      expect(r.description, isNull);
    });

    test('rejects rows missing the canonical identifier', () {
      expect(Repository.fromJson({'full_name': ''}), isNull);
      expect(Repository.fromJson({'name': 'just-name'}), isNull);
      expect(Repository.fromJson('not-a-map'), isNull);
      expect(Repository.fromJson(null), isNull);
    });

    test('listFromJson handles bare arrays and {items:[...]} envelopes', () {
      final fromArray = Repository.listFromJson([
        {'full_name': 'a/x'},
        {'full_name': 'b/y'},
      ]);
      expect(fromArray.map((r) => r.fullName), ['a/x', 'b/y']);

      final fromEnvelope = Repository.listFromJson({
        'items': [
          {'full_name': 'a/x'},
        ],
      });
      expect(fromEnvelope.single.fullName, 'a/x');

      // Drops malformed rows instead of throwing.
      final mixed = Repository.listFromJson([
        {'full_name': 'a/x'},
        {'no_id_here': true},
        42,
      ]);
      expect(mixed.map((r) => r.fullName), ['a/x']);
    });

    test('listFromJson returns empty for unexpected shapes', () {
      expect(Repository.listFromJson(null), isEmpty);
      expect(Repository.listFromJson(42), isEmpty);
      expect(Repository.listFromJson({'other': 1}), isEmpty);
    });
  });

  group('GitRepositoriesService.search', () {
    test(
        'hits /api/v1/git/repositories/search and omits provider when '
        'unspecified (server defaults to GitHub)', () async {
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'full_name': 'octocat/Hello-World'},
        ],
      );
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      final result = await service.search(
        baseUrl: 'https://example.com',
        query: 'hello',
      );
      expect(result, isA<GitRepositoriesOk>());
      expect((result as GitRepositoriesOk).items.single.fullName,
          'octocat/Hello-World');
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.uri.path, '/api/v1/git/repositories/search');
      // `provider` is `String?` with no default: when the caller omits it the
      // param is dropped (`'provider': ?provider`) and the server applies its
      // own default (GitHub today) — see GitRepositoriesService.search doc.
      expect(req.uri.queryParameters.containsKey('provider'), isFalse);
      expect(req.uri.queryParameters['query'], 'hello');
    });

    test('forwards an explicit provider as the provider query param',
        () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        provider: 'gitlab',
      );
      expect(adapter.requests.single.uri.queryParameters['provider'], 'gitlab');
    });

    test('omits the query param when the search string is empty', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      await service.search(baseUrl: 'https://example.com');
      expect(adapter.requests.single.uri.queryParameters.containsKey('query'),
          isFalse);
    });

    test('maps 401 to Unauthorized (T-6: session expired)', () async {
      final adapter = _FakeAdapter(statusCode: 401, body: const {});
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      final r = await service.search(baseUrl: 'https://example.com');
      expect(r, isA<GitRepositoriesUnauthorized>());
    });

    test(
        'maps 403 to ProviderNotConnected carrying the provider '
        '(T-6: reconnect, not session-expired)', () async {
      final adapter = _FakeAdapter(statusCode: 403, body: const {});
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      final r = await service.search(
        baseUrl: 'https://example.com',
        provider: 'github',
      );
      expect(r, isA<GitRepositoriesProviderNotConnected>());
      expect((r as GitRepositoriesProviderNotConnected).provider, 'github');
    });

    test('maps non-2xx to an Error result', () async {
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      final r = await service.search(baseUrl: 'https://example.com');
      expect(r, isA<GitRepositoriesError>());
      expect((r as GitRepositoriesError).message, contains('500'));
    });

    test('returns an Error when the base URL is not a valid http(s) URL',
        () async {
      final adapter = _FakeAdapter();
      final service = GitRepositoriesService(dio: _fakeDio(adapter));
      final r = await service.search(baseUrl: 'not a url');
      expect(r, isA<GitRepositoriesError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ProjectListScreen widget', () {
    testWidgets('renders the list returned by the service',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'full_name': 'octocat/Hello-World',
            'is_private': true,
            'description': 'First repo',
          },
          {
            'full_name': 'octocat/Spoon-Knife',
            'description': 'Forking example',
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // Open the screen from the HomeScreen entry point.
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(find.text('First repo'), findsOneWidget);
      expect(find.text('octocat/Spoon-Knife'), findsOneWidget);
      // Lock icon for the private repo.
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      // Folder icon for the public one.
      expect(find.byIcon(Icons.folder_outlined),
          findsWidgets); // app bar entry + row leading
    });

    testWidgets('shows empty state when the server returns no repos',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: const <Object>[],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      expect(find.text('No repositories found'), findsOneWidget);
    });

    testWidgets('shows unauthorized state on a 401 response',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 401, body: const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
    });

    testWidgets('shows error state on a 500 response', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load repositories"), findsOneWidget);
    });

    testWidgets(
        'typing in the search bar re-fires the request with the new query',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'full_name': 'octocat/Hello-World'},
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      final initialRequests = adapter.requests.length;
      expect(initialRequests, greaterThanOrEqualTo(1));
      expect(adapter.requests.last.uri.queryParameters.containsKey('query'),
          isFalse);

      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();

      // The debounce override above is `Duration.zero`, so the new
      // request fires immediately.
      expect(adapter.requests.length, greaterThan(initialRequests));
      expect(adapter.requests.last.uri.queryParameters['query'], 'hello');
    });

    testWidgets('tapping a row navigates to the ProjectDetailScreen',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'full_name': 'octocat/Hello-World'},
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Projects'));
      await tester.pumpAndSettle();

      // Subsequent app-conversations/search calls hit the same fake
      // adapter; with `statusCode: 200` and a list body we get an
      // empty list back which is fine — the ProjectDetailScreen shows
      // its "No chats yet" empty state and that's what we assert on.
      adapter.reply(statusCode: 200, body: const <Object>[]);
      await tester.tap(find.text('octocat/Hello-World'));
      await tester.pumpAndSettle();
      // The AppBar of ProjectDetailScreen renders the repo full_name.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      expect(find.text('No chats yet'), findsOneWidget);
    });
  });
}
