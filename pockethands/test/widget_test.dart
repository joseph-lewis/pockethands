// Widget + unit tests for the onboarding wizard (M2 / PRD §7.8).
//
// We mock the OAuth service via a Riverpod override so tests don't
// reach out to `flutter_web_auth_2` (which needs a real platform
// session). The reachability probe is similarly stubbed.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/onboarding/onboarding_controller.dart';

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
}) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(_StubApiClient(pingResult)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService(oauthOutcome)),
    ],
    child: const PocketHandsApp(),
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
      expect(find.text('Welcome to PocketHands'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);
    });

    testWidgets('tapping Get Started advances to the server URL step',
        (tester) async {
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.cancelled,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text("Where's your OpenHands server?"), findsOneWidget);
      // Default URL pre-filled (PRD §7.8 step 2). Appears at least twice —
      // once in the EditableText (controller) and once as the hint label.
      expect(find.text(kDefaultServerBaseUrl), findsWidgets);
    });

    testWidgets(
        'Test connection success enables Next; tapping reveals the GitHub step',
        (tester) async {
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.success,
          jwt: 'fake.jwt.token',
          githubLogin: 'octocat',
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      // After successful probe Next should be enabled.
      final nextFinder = find.widgetWithText(FilledButton, 'Next');
      final nextButton = tester.widget<FilledButton>(nextFinder);
      expect(nextButton.onPressed, isNotNull);
      await tester.tap(nextFinder);
      await tester.pumpAndSettle();
      expect(find.text('Sign in with GitHub'), findsWidgets);
    });

    testWidgets('successful GitHub sign-in shows the signed-in confirmation',
        (tester) async {
      await tester.pumpWidget(_harness(
        pingResult: const PingResult(ok: true, statusCode: 200),
        oauthOutcome: const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.success,
          jwt: 'fake.jwt.token',
          githubLogin: 'octocat',
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in with GitHub'));
      await tester.pumpAndSettle();
      expect(find.textContaining('octocat'), findsOneWidget);
      // Done button becomes enabled once signed in.
      final doneButton =
          tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Done'));
      expect(doneButton.onPressed, isNotNull);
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
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in with GitHub'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('random-stranger'),
        findsOneWidget,
      );
      expect(
        find.textContaining('OPENHANDS_ALLOWED_GITHUB_LOGINS'),
        findsOneWidget,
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
}
