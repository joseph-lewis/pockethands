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

import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_screen.dart';

/// Resolves `build()` to a fixed list immediately — no `serverConfigProvider`
/// read, no `linkedProvidersServiceProvider` call, no network. Keeps the
/// widget test deterministic and hang-free.
class _FakeLinkedProvidersController extends LinkedProvidersController {
  @override
  Future<List<LinkedProvider>> build() async =>
      const <LinkedProvider>[LinkedProvider(kind: 'github', username: 'octocat')];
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
}
