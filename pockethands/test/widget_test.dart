// Widget + unit tests for the onboarding wizard
// (M2 / M8 / PRD §7.8 — 4-step first-run wizard).
//
// We mock the OAuth service via a Riverpod override so tests don't
// reach out to `flutter_web_auth_2` (which needs a real platform
// session). The reachability probe is similarly stubbed. The
// onboarding-completion flag is mocked through an in-memory store
// so the prefs platform channel doesn't need to be bootstrapped.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/onboarding/onboarding_completion_store.dart';
import 'package:pockethands/features/onboarding/onboarding_controller.dart';

/// Builds a minimal JWT (`header.payload.sig`) with the provided
/// claims as the payload. Signature segment is unsigned — we never
/// verify it client-side (PRD §5.3: server is the source of truth).
String _fakeJwt(Map<String, Object?> claims) {
  String b64(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  final header = b64(jsonEncode({'alg': 'HS256', 'typ': 'JWT'}));
  final payload = b64(jsonEncode(claims));
  return '$header.$payload.signature';
}

class _StubApiClient extends ApiClient {
  _StubApiClient(this._result);
  final PingResult _result;
  @override
  Future<PingResult> pingServer(String baseUrl) async => _result;
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  _StubGitHubOAuthService(this._outcome);
  final GitHubOAuthOutcome _outcome;
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async =>
      _outcome;
}

Widget _harness({
  required PingResult pingResult,
  required GitHubOAuthOutcome oauthOutcome,
  AccountStore? accountStore,
  OnboardingCompletionStore? completionStore,
}) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(_StubApiClient(pingResult)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService(oauthOutcome)),
      accountStoreProvider
          .overrideWithValue(accountStore ?? InMemoryAccountStore()),
      // PRD §7.8 wizard — first-run path. Default is the in-memory
      // completion store seeded `false` (the wizard hasn't been
      // finished yet) so the freshly-signed-in user stays on
      // `/onboarding` to render the final default-model step.
      // Tests that exercise the returning-user path override with
      // `initial: true`. (The wizard was a 4-step before 2026-05-27,
      // now 3-step after the Server-URL page was dropped.)
      onboardingCompletionStoreProvider.overrideWithValue(
        completionStore ?? InMemoryOnboardingCompletionStore(),
      ),
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('Onboarding wizard', () {
    testWidgets('step 1 (welcome) shows pitch and Get Started button',
        (tester) async {
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.cancelled,
        ),
      ));
      await tester.pumpAndSettle();
      // The brand wordmark image (semanticLabel 'GoCode') is the hero;
      // the textual heading is now just 'Welcome'.
      expect(find.bySemanticsLabel('GoCode'), findsWidgets);
      expect(find.text('Welcome'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);
    });

    testWidgets(
        'tapping Get Started jumps straight to the GitHub sign-in step '
        '(Server-URL page is dormant since 2026-05-27)',
        (tester) async {
      // Regression guard for the 2026-05-27 single-tenant simplification:
      // GoCode now hosts the OpenHands server for everyone, so
      // asking the user "Where's your OpenHands server?" was useless
      // friction. Welcome (step 0) → GitHub sign-in (step 1) directly;
      // no Test-connection page in between. The dormant Server-URL
      // page logic is kept in tree for re-add if we ever ship
      // self-hosting (see onboarding_screen.dart header).
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.cancelled,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();

      // GitHub sign-in step is visible …
      expect(
        find.text('Sign in with GitHub'),
        findsWidgets,
        reason: 'Get Started must lead straight to GitHub sign-in.',
      );
      // … and the old Server-URL page is NOT.
      expect(
        find.text("Where's your GoCode server?"),
        findsNothing,
        reason:
            'The Server-URL page is dormant — see onboarding_screen.dart '
            'header. If you intentionally re-enabled it, also re-add the '
            'Server-URL-flow test cases.',
      );
      expect(
        find.text('Test connection'),
        findsNothing,
        reason: 'No Test-connection control should be visible.',
      );
      // Default URL still pre-seeded under the hood (the controller's
      // initial state uses kDefaultServerBaseUrl — the GitHub OAuth
      // round-trip reads it). It's just no longer surfaced as a step.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      expect(
        container.read(onboardingControllerProvider).baseUrl,
        kDefaultServerBaseUrl,
      );
    });

    testWidgets(
        'successful GitHub sign-in advances to the final '
        '"Almost done — pick a default model" step',
        (tester) async {
      final store = InMemoryAccountStore();
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.success,
          jwt: _fakeJwt({'sub': 'github:1234567', 'login': 'octocat'}),
          githubLogin: 'octocat',
        ),
        accountStore: store,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      // No Server-URL step anymore (dormant since 2026-05-27) — tap
      // straight into Sign-in from Welcome.
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in with GitHub'));
      await tester.pumpAndSettle();

      // Post-sign-in lands on the final step ("Almost done — pick a
      // default model") because the completion flag hasn't been
      // flipped yet. The user is greeted by GitHub handle.
      expect(
        find.text('Almost done'),
        findsOneWidget,
      );
      expect(find.textContaining('@octocat'), findsOneWidget);
      // HomeScreen has NOT loaded.
      expect(find.text('No chats yet'), findsNothing);

      // Account persistence: the JWT must have landed in the store
      // with the JWT-derived userId AND become the active account.
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(1));
      expect(snap.activeUserId, 'github:1234567');
      expect(snap.activeAccount?.login, 'octocat');
    });

    testWidgets(
        'tapping Finish setup on the final step flips the completion '
        'flag and routes to HomeScreen',
        (tester) async {
      final store = InMemoryAccountStore();
      final completionStore = InMemoryOnboardingCompletionStore();
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.success,
          jwt: _fakeJwt({'sub': 'github:1234567', 'login': 'octocat'}),
          githubLogin: 'octocat',
        ),
        accountStore: store,
        completionStore: completionStore,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in with GitHub'));
      await tester.pumpAndSettle();

      // Final step visible. This signed-in user has no LLM profiles, so the
      // finish path is the explicit skip button ("Skip for now — just use
      // notifications"); the primary FilledButton is "Add a model" (UX
      // 2026-06-04 — LLM is optional for notify-only users). Tapping skip
      // flips the completion flag → router redirects to /.
      expect(
        find.text('Almost done'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('onboarding-skip-model')));
      await tester.pumpAndSettle();

      // Persisted flag flipped + HomeScreen rendered. The app-bar brand
      // is now the GoCode wordmark image (semanticLabel 'GoCode').
      expect(completionStore.completedForTest, isTrue);
      expect(find.bySemanticsLabel('GoCode'), findsWidgets);
      expect(find.text('No chats yet'), findsOneWidget);
    });

    testWidgets(
        'returning user with completed onboarding bypasses the wizard on cold start',
        (tester) async {
      // Seed both an active account AND the persisted completion
      // flag — this is the post-first-run cold-start scenario. The
      // router redirect must land them on HomeScreen, not the wizard.
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(
          userId: 'github:1234567',
          jwt: 'jwt.payload.sig',
          login: 'octocat',
        ),
      );
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.cancelled,
        ),
        accountStore: store,
        completionStore: InMemoryOnboardingCompletionStore(initial: true),
      ));
      await tester.pumpAndSettle();

      // HomeScreen, not the wizard.
      expect(find.text('No chats yet'), findsOneWidget);
      expect(find.text('Welcome'), findsNothing);
    });

    testWidgets(
        'allow-list rejection surfaces the specific error message with the handle',
        (tester) async {
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.notAllowed,
          githubLogin: 'random-stranger',
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in with GitHub'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('random-stranger'),
        findsOneWidget,
      );
      // Reworded (T-1) to drop the leaked env-var name; the message now
      // frames access as a workspace grant without exposing internals.
      expect(
        find.textContaining('grant you access'),
        findsOneWidget,
      );
      expect(
        find.textContaining('OPENHANDS_ALLOWED_GITHUB_LOGINS'),
        findsNothing,
        reason: 'The allow-list error must not leak the env-var name.',
      );
    });
  });

  group('GitHubOAuthService.parseCallback', () {
    test('captures the token on success', () {
      final outcome = GitHubOAuthService.parseCallback(
        'oh://auth/callback?token=abc.def.ghi&login=octocat',
      );
      expect(outcome.kind, GitHubOAuthOutcomeKind.success);
      expect(outcome.jwt, 'abc.def.ghi');
      expect(outcome.githubLogin, 'octocat');
    });

    test('maps error=not_allowed and the rejected login', () {
      final outcome = GitHubOAuthService.parseCallback(
        'oh://auth/callback?error=not_allowed&login=stranger',
      );
      expect(outcome.kind, GitHubOAuthOutcomeKind.notAllowed);
      expect(outcome.githubLogin, 'stranger');
      expect(outcome.jwt, isNull);
    });

    test('falls back to serverError for unknown error codes', () {
      final outcome = GitHubOAuthService.parseCallback(
        'oh://auth/callback?error=mystery',
      );
      expect(outcome.kind, GitHubOAuthOutcomeKind.serverError);
      expect(outcome.message, 'mystery');
    });

    test('builds the server-side login URL with an encoded redirect', () {
      final url = GitHubOAuthService.buildLoginUrl(
        'https://oh.jeltechsolutions.com',
      );
      expect(
        url,
        contains('/auth/github/login?redirect='),
      );
      expect(url, contains(Uri.encodeQueryComponent('oh://auth/callback')));
    });
  });

  group('ApiClient.normalizeBaseUrl', () {
    test('strips trailing slash', () {
      expect(
        ApiClient.normalizeBaseUrl('https://oh.example.com/'),
        'https://oh.example.com',
      );
    });

    test('rejects non-http(s) schemes', () {
      expect(ApiClient.normalizeBaseUrl('ftp://oh.example.com'), isNull);
      expect(ApiClient.normalizeBaseUrl('not a url'), isNull);
      expect(ApiClient.normalizeBaseUrl(''), isNull);
    });
  });

  group('JwtClaims.tryDecode', () {
    test('reads sub + login from a well-formed payload', () {
      final jwt = _fakeJwt({'sub': 'github:42', 'login': 'octocat'});
      final claims = JwtClaims.tryDecode(jwt);
      expect(claims, isNotNull);
      expect(claims!.sub, 'github:42');
      expect(claims.login, 'octocat');
    });

    test('returns null when the sub claim is missing', () {
      final jwt = _fakeJwt({'login': 'octocat'});
      expect(JwtClaims.tryDecode(jwt), isNull);
    });

    test('returns null for malformed tokens', () {
      expect(JwtClaims.tryDecode(''), isNull);
      expect(JwtClaims.tryDecode('not-a-jwt'), isNull);
      expect(JwtClaims.tryDecode('***.***.***'), isNull);
    });

    test('tolerates unpadded base64url payloads', () {
      // Some JWT minters strip `=` padding; we must still decode.
      final claims = JwtClaims.tryDecode(_fakeJwt({'sub': 'github:7'}));
      expect(claims?.sub, 'github:7');
    });
  });

  group('Account', () {
    test('round-trips through encode/decode', () {
      const a = Account(userId: 'github:42', jwt: 'jwt.string', login: 'oc');
      final back = Account.decode(a.encode());
      expect(back, equals(a));
    });

    test('decode rejects missing or empty userId/jwt', () {
      expect(Account.decode('{}'), isNull);
      expect(Account.decode('{"userId":"github:1"}'), isNull);
      expect(Account.decode('{"userId":"","jwt":"j"}'), isNull);
      expect(Account.decode('not json'), isNull);
    });
  });

  group('InMemoryAccountStore', () {
    test('upsert sets the new account as active by default', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j1', login: 'me'),
      );
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(1));
      expect(snap.activeUserId, 'github:1');
      expect(snap.activeAccount?.login, 'me');
    });

    test('upsert with setActive:false leaves the active pointer alone',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j1', login: 'me'),
      );
      await store.upsert(
        const Account(userId: 'github:2', jwt: 'j2', login: 'bro'),
        setActive: false,
      );
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(2));
      expect(snap.activeUserId, 'github:1');
    });

    test('setActive switches the pointer; remove of active clears it',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j1', login: 'me'),
      );
      await store.upsert(
        const Account(userId: 'github:2', jwt: 'j2', login: 'bro'),
        setActive: false,
      );
      await store.setActive('github:2');
      expect((await store.snapshot()).activeUserId, 'github:2');
      await store.remove('github:2');
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(1));
      expect(snap.activeUserId, isNull);
    });

    test('setActive throws for an unknown userId', () async {
      final store = InMemoryAccountStore();
      expect(
        () => store.setActive('github:does-not-exist'),
        throwsStateError,
      );
    });

    test('clearActive drops the pointer but keeps account rows', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j1', login: 'me'),
      );
      await store.clearActive();
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(1));
      expect(snap.activeUserId, isNull);
    });

    test('upsert with existing userId overwrites JWT (re-auth flow)',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'stale', login: 'me'),
      );
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'fresh', login: 'me'),
      );
      final snap = await store.snapshot();
      expect(snap.accounts, hasLength(1));
      expect(snap.activeAccount?.jwt, 'fresh');
    });
  });
}
