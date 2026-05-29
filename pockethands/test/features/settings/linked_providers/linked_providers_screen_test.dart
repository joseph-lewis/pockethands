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
import 'package:pockethands/features/settings/linked_providers/gitlab_link_service.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_screen.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_service.dart';
import 'package:pockethands/features/settings/linked_providers/widgets/merge_dialog.dart';
import 'package:pockethands/services/auth/whoami_service.dart';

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

/// Resolves `build()` to a fixed [Account] without touching
/// `accountStoreProvider` / secure storage. The screen reads the
/// account's `userId` (the JWT `sub`) to decide which provider is the
/// canonical primary (T-LE-F4), so every harness must supply one.
class _StubAuthController extends AuthController {
  _StubAuthController(this._account);

  final Account? _account;

  @override
  Future<Account?> build() async => _account;
}

/// Returns a fixed provider list immediately — no network, no
/// serverConfig read. Used to drive the symmetric-row rendering cases.
class _FixedListController extends LinkedProvidersController {
  _FixedListController(this._list);

  final List<LinkedProvider> _list;

  @override
  Future<List<LinkedProvider>> build() async => _list;
}

/// Drives the orphan-conflict link path (T-LE-F6): `build()` resolves to
/// a GitHub-only list (so the GitLab "Link GitLab" affordance renders) and
/// `linkGitlab()` returns a [LinkResultConflict] directly — no
/// `flutter_web_auth_2`, no network — so the screen shows the merge dialog.
class _ConflictLinkController extends LinkedProvidersController {
  @override
  Future<List<LinkedProvider>> build() async =>
      const <LinkedProvider>[_githubRow];

  @override
  Future<LinkResult> linkGitlab() async =>
      const LinkResult.conflict('gitlab:7891011', 3);
}

const _githubAccount = Account(
  userId: 'github:111',
  jwt: 'jwt.alpha.beta',
  login: 'octocat',
);
const _gitlabAccount = Account(
  userId: 'gitlab:222',
  jwt: 'jwt.gamma.delta',
  login: 'jlewis-gl',
);
const _githubRow = LinkedProvider(kind: 'github', username: 'octocat');
const _gitlabRow = LinkedProvider(kind: 'gitlab', username: 'jlewis-gl');

/// Overrides [whoamiProvider] so widget tests never hit the network.
///
/// With no argument it errors, which drives the screen onto its JWT-`sub`
/// fallback for the primary marker — the behaviour every harness below was
/// originally written against (the account's `userId` prefix decides the
/// primary). Pass a [WhoamiState] to exercise the whoami-drives-primary
/// path (T-LE-F7 / AC-F7).
Override _whoamiOverride([WhoamiState? state]) {
  return whoamiProvider.overrideWith(
    (ref) async =>
        state ??
        (throw const WhoamiException(reason: WhoamiException.reasonNetwork)),
  );
}

/// Builds a [WhoamiState] whose [WhoamiState.primaryProvider] is
/// [primaryProvider] — the only field the Linked-Providers screen reads.
WhoamiState _whoami(String primaryProvider) => WhoamiState(
      canonicalUserId: '$primaryProvider:999',
      primaryProvider: primaryProvider,
      authProvider: primaryProvider,
      authProviderId: '$primaryProvider:999',
    );

void main() {
  group('LinkedProvidersScreen back navigation (T-NV-M3)', () {
    Widget harness() => ProviderScope(
          overrides: [
            linkedProvidersControllerProvider
                .overrideWith(_FakeLinkedProvidersController.new),
            authControllerProvider
                .overrideWith(() => _StubAuthController(_githubAccount)),
            _whoamiOverride(),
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
            authControllerProvider
                .overrideWith(() => _StubAuthController(_githubAccount)),
            _whoamiOverride(),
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
          _whoamiOverride(),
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

  group('LinkedProvidersScreen symmetric rows (T-LE-F4; AC-F4)', () {
    // Renders the screen with a fixed providers list + a fixed account
    // (the account's `userId` prefix decides the primary). No network,
    // no serverConfig read on the pure-render path.
    Widget harness({
      required Account account,
      required List<LinkedProvider> providers,
    }) {
      return ProviderScope(
        overrides: [
          linkedProvidersControllerProvider
              .overrideWith(() => _FixedListController(providers)),
          authControllerProvider
              .overrideWith(() => _StubAuthController(account)),
          // Drive the primary off the JWT-`sub` fallback so these
          // symmetric-row cases stay anchored to the account's `userId`
          // prefix; the whoami-drives-primary path has its own group.
          _whoamiOverride(),
        ],
        child: const MaterialApp(home: LinkedProvidersScreen()),
      );
    }

    /// Matches the disabled-primary-unlink Tooltip regardless of which
    /// provider name it names (the message is parameterised by kind).
    Finder primaryUnlinkTooltip(String providerName) =>
        find.byWidgetPredicate(
          (w) =>
              w is Tooltip &&
              (w.message?.contains('unlinking $providerName') ?? false),
          description: 'disabled-primary-unlink tooltip for $providerName',
        );

    testWidgets(
        'GitHub-primary, GitLab not linked: GitHub is Primary with a disabled '
        'Unlink + tooltip, GitLab offers Link', (tester) async {
      await tester.pumpWidget(
        harness(account: _githubAccount, providers: const [_githubRow]),
      );
      await tester.pumpAndSettle();

      // GitHub row is the primary.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'octocat'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
      );
      // GitLab is the not-linked secondary.
      expect(find.text('Not linked'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Link GitLab'), findsOneWidget);

      // The primary's Unlink is present but DISABLED (no other linked
      // provider yet) and wrapped in the explanatory tooltip.
      final unlink = find.widgetWithText(TextButton, 'Unlink');
      expect(unlink, findsOneWidget);
      expect(tester.widget<TextButton>(unlink).onPressed, isNull,
          reason: 'primary Unlink must be disabled when no other provider '
              'is linked (AC-9 / Scenario E)');
      expect(primaryUnlinkTooltip('GitHub'), findsOneWidget);
    });

    testWidgets(
        'GitHub-primary, GitLab linked: both rows show an enabled Unlink, no '
        'Link button', (tester) async {
      await tester.pumpWidget(
        harness(
          account: _githubAccount,
          providers: const [_githubRow, _gitlabRow],
        ),
      );
      await tester.pumpAndSettle();

      // GitHub is still the primary.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'octocat'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
      );
      // GitLab is now a linked secondary (not "Not linked").
      expect(find.text('Not linked'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Link GitLab'), findsNothing);

      // Two Unlink buttons (primary + secondary), both enabled now that a
      // second provider is linked.
      final unlinks = find.widgetWithText(TextButton, 'Unlink');
      expect(unlinks, findsNWidgets(2));
      for (final btn in tester.widgetList<TextButton>(unlinks)) {
        expect(btn.onPressed, isNotNull,
            reason: 'with a second provider linked the primary becomes '
                'removable and the secondary is always removable');
      }
      expect(primaryUnlinkTooltip('GitHub'), findsNothing);
    });

    testWidgets(
        'GitLab-primary, GitHub linked: GitLab is Primary, GitHub is the '
        'removable secondary', (tester) async {
      await tester.pumpWidget(
        harness(
          account: _gitlabAccount,
          providers: const [_githubRow, _gitlabRow],
        ),
      );
      await tester.pumpAndSettle();

      // GitLab (jlewis-gl) is the primary this time — symmetric.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'jlewis-gl'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
      );
      // GitHub (octocat) is a linked secondary.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'octocat'),
          matching: find.textContaining('Linked'),
        ),
        findsOneWidget,
      );

      final unlinks = find.widgetWithText(TextButton, 'Unlink');
      expect(unlinks, findsNWidgets(2));
      for (final btn in tester.widgetList<TextButton>(unlinks)) {
        expect(btn.onPressed, isNotNull);
      }
    });

    testWidgets(
        'GitLab-primary, GitHub not linked: GitLab Unlink disabled + tooltip, '
        'GitHub has no Link affordance (deferred)', (tester) async {
      await tester.pumpWidget(
        harness(account: _gitlabAccount, providers: const [_gitlabRow]),
      );
      await tester.pumpAndSettle();

      // GitLab is the primary.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'jlewis-gl'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
      );
      // GitHub is the not-linked secondary; no Link button exists yet for
      // GitHub (the GitHub-link Flutter flow is a documented follow-up).
      expect(find.text('Not linked'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Link GitLab'), findsNothing);
      expect(find.textContaining('Link GitHub'), findsNothing);

      // The primary GitLab Unlink is disabled with the orphan-prevention
      // tooltip (no other provider linked).
      final unlink = find.widgetWithText(TextButton, 'Unlink');
      expect(unlink, findsOneWidget);
      expect(tester.widget<TextButton>(unlink).onPressed, isNull);
      expect(primaryUnlinkTooltip('GitLab'), findsOneWidget);
    });
  });

  group('LinkedProvidersScreen all-digits username fallback (T-3a)', () {
    Widget harness({
      required Account account,
      required List<LinkedProvider> providers,
    }) {
      return ProviderScope(
        overrides: [
          linkedProvidersControllerProvider
              .overrideWith(() => _FixedListController(providers)),
          authControllerProvider
              .overrideWith(() => _StubAuthController(account)),
          _whoamiOverride(),
        ],
        child: const MaterialApp(home: LinkedProvidersScreen()),
      );
    }

    testWidgets(
        'an all-digits username renders the provider name, not the number',
        (tester) async {
      // Simulate a backend that still leaks the numeric JWT-`sub` id as the
      // GitHub "username" (the reported bug before the server fix deploys).
      // The row must show "GitHub", never the bare "42229769".
      await tester.pumpWidget(
        harness(
          account: _githubAccount,
          providers: const [
            LinkedProvider(kind: 'github', username: '42229769'),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('42229769'), findsNothing,
          reason: 'a bare numeric id must never be rendered as the title');
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'GitHub'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
        reason: 'the all-digits username falls back to the provider name',
      );
    });

    testWidgets(
        'a real handle that contains digits is still rendered verbatim',
        (tester) async {
      // Guard the fallback from over-firing: a login like "octocat2" is a real
      // handle (not all-digits) and must render as-is.
      await tester.pumpWidget(
        harness(
          account: _githubAccount,
          providers: const [
            LinkedProvider(kind: 'github', username: 'octocat2'),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('octocat2'), findsOneWidget);
    });
  });

  group('LinkedProvidersScreen orphan-conflict → merge dialog (T-LE-F6)', () {
    testWidgets(
        'a LinkResultConflict from linkGitlab() shows the merge dialog',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            linkedProvidersControllerProvider
                .overrideWith(_ConflictLinkController.new),
            authControllerProvider
                .overrideWith(() => _StubAuthController(_githubAccount)),
            _whoamiOverride(),
          ],
          child: const MaterialApp(home: LinkedProvidersScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // GitHub-primary, GitLab not linked → the "Link GitLab" affordance.
      await tester.tap(find.widgetWithText(FilledButton, 'Link GitLab'));
      await tester.pumpAndSettle();

      // The merge dialog (AC-F5) is shown with all three choices, and the
      // orphan-chat count from the conflict result surfaces in the copy.
      expect(find.byKey(MergeDialog.keepCurrentKey), findsOneWidget);
      expect(find.byKey(MergeDialog.migrateKey), findsOneWidget);
      expect(find.byKey(MergeDialog.cancelKey), findsOneWidget);
      expect(find.textContaining('3 chats'), findsOneWidget);
    });
  });

  group('LinkedProvidersScreen primary from whoami (T-LE-F7; AC-F7)', () {
    // Renders the screen with a fixed providers list, a fixed account
    // (its userId prefix is the JWT-sub fallback), and a whoami override.
    // Pass `whoami: null` to simulate a whoami failure (→ JWT fallback).
    Widget harness({
      required Account account,
      WhoamiState? whoami,
      required List<LinkedProvider> providers,
    }) {
      return ProviderScope(
        overrides: [
          linkedProvidersControllerProvider
              .overrideWith(() => _FixedListController(providers)),
          authControllerProvider
              .overrideWith(() => _StubAuthController(account)),
          _whoamiOverride(whoami),
        ],
        child: const MaterialApp(home: LinkedProvidersScreen()),
      );
    }

    testWidgets(
        "whoami's primary_provider wins over the JWT sub prefix",
        (tester) async {
      // The signed-in account's userId is github:111, but whoami reports
      // the canonical primary is GitLab (the user first signed up via
      // GitLab and is in this session via GitHub). The screen must mark
      // GitLab Primary — proving it reads whoami, not the JWT `sub`.
      await tester.pumpWidget(
        harness(
          account: _githubAccount,
          whoami: _whoami('gitlab'),
          providers: const [_githubRow, _gitlabRow],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'jlewis-gl'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
        reason: 'whoami primary_provider=gitlab must mark the GitLab row '
            'Primary even though the JWT sub prefix is github',
      );
      // The JWT-sub provider (GitHub / octocat) is the linked secondary,
      // not the primary.
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'octocat'),
          matching: find.text('Primary account'),
        ),
        findsNothing,
      );
    });

    testWidgets(
        'a whoami failure falls back to the JWT sub prefix for the primary',
        (tester) async {
      // whoami errors → the screen degrades to the account userId prefix.
      // The account is gitlab:222, so GitLab must still be marked Primary.
      await tester.pumpWidget(
        harness(
          account: _gitlabAccount,
          whoami: null,
          providers: const [_githubRow, _gitlabRow],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'jlewis-gl'),
          matching: find.text('Primary account'),
        ),
        findsOneWidget,
        reason: 'on a whoami failure the JWT sub prefix (gitlab) drives the '
            'primary marker',
      );
    });
  });
}
