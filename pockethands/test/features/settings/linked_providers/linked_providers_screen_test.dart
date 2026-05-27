// Widget test for LinkedProvidersScreen back-button behaviour
// (POCKETHANDS_NAV_OVERHAUL §4 T-NV-M3).
//
// T-NV-M2 converted the Server Settings → "Linked Providers" tile from
// `goNamed` (replace-stack, no back arrow) to `pushNamed`. T-NV-M3 verifies
// every push-reached screen still relies on the default
// `automaticallyImplyLeading: true` so the platform back arrow renders. This
// test locks that in for LinkedProvidersScreen — the screen M2 touched — so a
// future regression (someone adding `automaticallyImplyLeading: false` or a
// `leading:` override on its AppBar) is caught.
//
// It mirrors the proven hang-free harness from
// settings_hub_screen_test.dart (T-NV-F3): a bare Navigator.push of a
// MaterialPageRoute, no GoRouter. The screen is a ConsumerWidget that watches
// `linkedProvidersControllerProvider`; we override it with a fake controller
// whose build() resolves synchronously to a single GitHub row, so no real
// network / serverConfig plumbing runs and pumpAndSettle settles immediately.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart' show kSignInRoute;
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/auth_controller.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_screen.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_service.dart';

/// Resolves `build()` to a fixed list immediately — no `serverConfigProvider`
/// read, no `linkedProvidersServiceProvider` call, no network. Keeps the
/// widget test deterministic and hang-free.
class _FakeLinkedProvidersController extends LinkedProvidersController {
  @override
  Future<List<LinkedProvider>> build() async =>
      const <LinkedProvider>[LinkedProvider(kind: 'github', username: 'octocat')];
}

/// Resolves `build()` to a thrown [LinkedProvidersException] with the
/// supplied [reason], driving the screen straight into its `error` branch
/// without any network. Used by the T-FR-4 unauthorized-CTA tests.
class _ThrowingLinkedProvidersController extends LinkedProvidersController {
  _ThrowingLinkedProvidersController(this.reason, {this.message});

  final String reason;
  final String? message;

  @override
  Future<List<LinkedProvider>> build() async =>
      throw LinkedProvidersException(reason: reason, message: message);
}

/// Records whether `markSignedOut()` was invoked so the test can assert
/// the "Sign in again" CTA triggers the sign-out. `build()` resolves to
/// `null` immediately — the screen never reads it (only the button tap
/// does), so no real store / Dio plumbing runs.
class _RecordingAuthController extends AuthController {
  bool signedOutCalled = false;

  @override
  Future<Account?> build() async => null;

  @override
  void markSignedOut() {
    signedOutCalled = true;
    super.markSignedOut();
  }
}

void main() {
  group('LinkedProvidersScreen back navigation (T-NV-M3)', () {
    Widget harness() => ProviderScope(
          overrides: [
            linkedProvidersControllerProvider
                .overrideWith(_FakeLinkedProvidersController.new),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const LinkedProvidersScreen(),
                      ),
                    ),
                    child: const Text('open linked providers'),
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets('renders an AppBar titled "Linked Providers" with no overflow',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            linkedProvidersControllerProvider
                .overrideWith(_FakeLinkedProvidersController.new),
          ],
          child: const MaterialApp(home: LinkedProvidersScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'Linked Providers'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'shows a back button when pushed, and tapping it pops back',
        (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      await tester.tap(find.text('open linked providers'));
      await tester.pumpAndSettle();

      // Reached via push → automaticallyImplyLeading (default true, never
      // overridden on this AppBar) renders the platform back arrow.
      expect(find.widgetWithText(AppBar, 'Linked Providers'), findsOneWidget);
      final backButton = find.byType(BackButton);
      expect(backButton, findsOneWidget,
          reason: 'a push-reached screen must expose a back arrow via '
              'the default automaticallyImplyLeading');

      // BackButton.onPressed defaults to Navigator.maybePop (AC-14).
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(find.text('open linked providers'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Linked Providers'), findsNothing,
          reason: 'back button must pop LinkedProvidersScreen off the stack');
    });
  });

  group('LinkedProvidersScreen unauthorized error state (T-FR-4; AC-3)', () {
    // A GoRouter is required so the CTA's `context.go(kSignInRoute)` has a
    // router to drive. Sign-in target is a bare scaffold we can assert on.
    late _RecordingAuthController authCtrl;

    Widget unauthorizedHarness({String? message}) {
      final router = GoRouter(
        initialLocation: LinkedProvidersScreen.routePath,
        routes: [
          GoRoute(
            path: LinkedProvidersScreen.routePath,
            builder: (context, state) => const LinkedProvidersScreen(),
          ),
          GoRoute(
            path: kSignInRoute,
            builder: (context, state) =>
                const Scaffold(body: Center(child: Text('SIGN IN SCREEN'))),
          ),
        ],
      );
      return ProviderScope(
        overrides: [
          linkedProvidersControllerProvider.overrideWith(
            () => _ThrowingLinkedProvidersController(
              LinkedProvidersException.reasonUnauthorized,
              message: message,
            ),
          ),
          authControllerProvider.overrideWith(() {
            authCtrl = _RecordingAuthController();
            return authCtrl;
          }),
        ],
        child: MaterialApp.router(routerConfig: router),
      );
    }

    testWidgets(
        'renders the lock CTA (not the generic error) on reasonUnauthorized',
        (tester) async {
      await tester.pumpWidget(unauthorizedHarness());
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNothing,
          reason: 'unauthorized state must NOT use the generic error icon');
      expect(find.text('Your session has expired.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in again'), findsOneWidget);
      // Retry is kept for parity but de-emphasised (a TextButton).
      expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    });

    testWidgets('falls back to the default subtitle when message is null',
        (tester) async {
      await tester.pumpWidget(unauthorizedHarness());
      await tester.pumpAndSettle();

      expect(
        find.text('Sign in again to load your linked providers.'),
        findsOneWidget,
      );
    });

    testWidgets(
        'tapping "Sign in again" signs the user out and routes to sign-in',
        (tester) async {
      await tester.pumpWidget(unauthorizedHarness(message: 'JWT rejected.'));
      await tester.pumpAndSettle();

      // The server-supplied message is surfaced as the subtitle.
      expect(find.text('JWT rejected.'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Sign in again'));
      await tester.pumpAndSettle();

      expect(authCtrl.signedOutCalled, isTrue,
          reason: 'CTA must call markSignedOut() on the auth controller');
      expect(find.text('SIGN IN SCREEN'), findsOneWidget,
          reason: 'CTA must route to kSignInRoute');
    });
  });
}
