// Tests for the post-onboarding HomeScreen (PRD §7.1).
//
// Covers:
//   - The app bar renders the "PocketHands" title, server status pill,
//     and an avatar built from the active account's GitHub numeric id.
//   - The body shows the "no chats yet" empty state.
//   - The pill flips between Online / Offline based on the
//     reachability probe result.
//   - Signed-out users can never see the home — the router redirects
//     them to `/onboarding`.
//   - The avatar helper rejects non-GitHub user ids.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/home/home_screen.dart';

class _StubApiClient extends ApiClient {
  _StubApiClient(this._result);
  PingResult _result;
  int callCount = 0;

  void reply(PingResult r) {
    _result = r;
  }

  @override
  Future<PingResult> pingServer(String baseUrl) async {
    callCount += 1;
    return _result;
  }
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(
      kind: GitHubOAuthOutcomeKind.cancelled,
    );
  }
}

ProviderScope _harness({
  required AccountStore store,
  required _StubApiClient apiClient,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(apiClient),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
    ],
    child: const PocketHandsApp(),
  );
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:1234567',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

void main() {
  group('HomeScreen rendering', () {
    testWidgets(
        'shows title, status pill, avatar initials, and empty state when signed in',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      // App bar title.
      expect(find.text('PocketHands'), findsOneWidget);
      // The pill renders an "Online" label once the probe returns ok.
      expect(find.text('Online'), findsOneWidget);
      // Avatar initial: capital first letter of `login`.
      expect(find.text('O'), findsOneWidget);
      // Empty state body.
      expect(find.text('No chats yet'), findsOneWidget);
      // The pill actually ran the probe.
      expect(api.callCount, greaterThanOrEqualTo(1));
    });

    testWidgets('pill renders "Offline" when the probe fails',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: false, message: 'Could not reach'),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      expect(find.text('Offline'), findsOneWidget);
    });

    testWidgets(
        'signed-out users are redirected away from / to /onboarding',
        (tester) async {
      final store = InMemoryAccountStore();
      // Deliberately no upsert: no active account.
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      // Wizard step 1 shows; HomeScreen does not.
      expect(find.text('Welcome to PocketHands'), findsOneWidget);
      expect(find.text('No chats yet'), findsNothing);
    });
  });

  group('githubAvatarUrl / githubNumericIdFromUserId', () {
    test('extracts the numeric id from a github:<id> user id', () {
      expect(githubNumericIdFromUserId('github:1234567'), '1234567');
    });

    test('returns null for non-github prefixes', () {
      expect(githubNumericIdFromUserId('gitlab:1234567'), isNull);
      expect(githubNumericIdFromUserId('1234567'), isNull);
    });

    test('returns null for non-numeric suffixes', () {
      // Defends against a future auth provider minting `github:<handle>`.
      expect(githubNumericIdFromUserId('github:not-a-number'), isNull);
      expect(githubNumericIdFromUserId('github:'), isNull);
    });

    test('builds the avatars.githubusercontent.com URL with the size hint',
        () {
      final url = githubAvatarUrl('github:42', size: 120);
      expect(url, 'https://avatars.githubusercontent.com/u/42?s=120');
    });

    test('returns null when the user id is not a GitHub numeric id', () {
      expect(githubAvatarUrl('gitlab:42'), isNull);
    });
  });
}
