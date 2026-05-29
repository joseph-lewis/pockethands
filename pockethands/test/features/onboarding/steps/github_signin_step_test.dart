// Widget tests for GitHubSignInStep — the onboarding "provider sign-in"
// surface (PRD "Login With Either" §5.4 / AC-F1 + AC-F3, tracker T-LE-F3).
//
// The step keeps its legacy `github_signin_step.dart` name (the lower-touch
// path §5.2 authorises) even though it now hosts BOTH providers, so this
// test file mirrors that name rather than §5.2's `provider_signin_step_test`.
//
// Covers T-LE-F3's acceptance: with both providers advertised by the server
//   1. both "Sign in with GitHub" and "Sign in with GitLab" buttons render,
//   2. the §5.4 "ⓘ" hint paragraph is present, and
//   3. the AC-F3 sign-in subtitle copy is shown.
//
// `webClientConfigProvider` is overridden so the step sees both providers as
// configured (the un-overridden default degrades to GitHub-only).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/onboarding/steps/github_signin_step.dart';
import 'package:pockethands/services/web_client_config_service.dart';

Widget _host({List<String> providers = const ['github', 'gitlab']}) {
  return ProviderScope(
    overrides: [
      webClientConfigProvider.overrideWith(
        (ref) => WebClientConfig(availableProviders: providers),
      ),
    ],
    child: const MaterialApp(
      home: Scaffold(body: GitHubSignInStep()),
    ),
  );
}

void main() {
  group('GitHubSignInStep (provider sign-in surface, T-LE-F3)', () {
    testWidgets('renders both provider buttons and the §5.4 hint paragraph',
        (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in with GitHub'),
          findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in with GitLab'),
          findsOneWidget);

      expect(find.byKey(const ValueKey('onboarding-signin-hint')),
          findsOneWidget);
      expect(find.textContaining('the provider you used the first time'),
          findsOneWidget);
      expect(find.textContaining('Settings → Linked Providers'),
          findsOneWidget);

      expect(tester.takeException(), isNull);
    });

    testWidgets('GitLab button is live (enabled), not the old disabled stub '
        '(T-5)', (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      final gitlabButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Sign in with GitLab'),
      );
      expect(gitlabButton.onPressed, isNotNull,
          reason: 'GitLab sign-in is now wired to signInWithGitLab');

      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the AC-F3 sign-in subtitle copy', (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Sign in with the provider you used originally — or link a '
          'second provider later from Settings.',
        ),
        findsOneWidget,
      );

      expect(tester.takeException(), isNull);
    });
  });
}
