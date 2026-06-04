// Widget tests for the home-screen GoCode Notify affordances
// (GOCODE_NOTIFY_ENHANCEMENT §5.1 / T-A6).
//
// Covers the count-gated discoverability behaviour:
//   • 0 connected agents → the setup CARD shows; the chip hides.
//   • ≥1 connected agent → the "Notify" CHIP shows; the card hides.
//   • loading / errored count → BOTH hide (no nag before the count is known).
//   • tapping the card deep-links to the Connect screen; tapping the chip
//     deep-links to the Notify settings screen.
//
// Both widgets watch [connectedAgentCountProvider], which is overridden here so
// no network is touched.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/home/notify_home_affordance.dart';
import 'package:pockethands/features/settings/connect_agent/connect_agent_screen.dart';
import 'package:pockethands/features/settings/notify/notify_settings_screen.dart';

/// Pumps both affordances under a [ProviderScope] whose count provider is
/// pinned to [count] (a `FutureOr<int>` create fn), inside a MaterialApp. Used
/// for the pure gating tests (no navigation).
Future<void> _pumpAffordances(
  WidgetTester tester,
  FutureOr<int> Function() count, {
  int dismissCount = 0,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectedAgentCountProvider.overrideWith((ref) => count()),
        // Use an in-memory dismiss store so the controller never touches
        // the SharedPreferences platform channel under test.
        notifyHomeSetupDismissStoreProvider.overrideWithValue(
          InMemoryNotifyHomeSetupDismissStore(count: dismissCount),
        ),
      ],
      child: MaterialApp(
        // NoSplash avoids loading the `ink_sparkle.frag` shader, which trips
        // an unrelated SDK asset-version mismatch under FakeAsync when an
        // InkWell paints its ripple on tap.
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(
          body: Column(
            children: [
              NotifyHomeChip(),
              NotifyHomeSetupCard(),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('NotifyHome affordances — count gating (T-A6)', () {
    testWidgets('0 agents → setup card shown, chip hidden', (tester) async {
      await _pumpAffordances(tester, () => 0);

      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsOneWidget);
      expect(find.byKey(NotifyHomeChip.chipKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('≥1 agent → chip shown, setup card hidden', (tester) async {
      await _pumpAffordances(tester, () => 3);

      expect(find.byKey(NotifyHomeChip.chipKey), findsOneWidget);
      expect(find.text('Notify'), findsOneWidget);
      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsNothing);
    });

    testWidgets('loading count → both affordances hidden', (tester) async {
      // A future that never completes keeps the provider in AsyncLoading.
      await _pumpAffordances(tester, () => Completer<int>().future);

      expect(find.byKey(NotifyHomeChip.chipKey), findsNothing);
      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsNothing);
    });

    testWidgets('errored count → both affordances hidden', (tester) async {
      await _pumpAffordances(
        tester,
        () => Future<int>.error(StateError('unauthorized')),
      );

      expect(find.byKey(NotifyHomeChip.chipKey), findsNothing);
      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsNothing);
    });

    testWidgets('tapping × dismisses the setup card for the session',
        (tester) async {
      await _pumpAffordances(tester, () => 0);

      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsOneWidget);

      await tester.tap(find.byKey(NotifyHomeSetupCard.dismissKey));
      await tester.pumpAndSettle();

      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsNothing);
    });

    testWidgets(
        'card stays hidden once dismissed ${kNotifyHomeSetupMaxDismissals}× '
        'across sessions', (tester) async {
      // Simulate a returning user who has already dismissed the card the
      // max number of times: the persisted count starts at the cap, so the
      // card must never render even on a fresh session with 0 agents.
      await _pumpAffordances(
        tester,
        () => 0,
        dismissCount: kNotifyHomeSetupMaxDismissals,
      );

      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsNothing);
    });

    testWidgets('card still shows after fewer than the cap dismissals',
        (tester) async {
      // A user who dismissed it once or twice before still sees it on a new
      // session (only the cap retires it permanently).
      await _pumpAffordances(
        tester,
        () => 0,
        dismissCount: kNotifyHomeSetupMaxDismissals - 1,
      );

      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsOneWidget);
    });
  });

  group('NotifyHome affordances — deep links (T-A6)', () {
    testWidgets('tapping the setup card opens the Connect screen',
        (tester) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: NotifyHomeSetupCard()),
          ),
          GoRoute(
            path: ConnectAgentScreen.routePath,
            name: ConnectAgentScreen.routeName,
            builder: (_, _) =>
                const Scaffold(body: Text('connect-screen-marker')),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectedAgentCountProvider.overrideWith((ref) => 0),
            notifyHomeSetupDismissStoreProvider.overrideWithValue(
              InMemoryNotifyHomeSetupDismissStore(),
            ),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(splashFactory: NoSplash.splashFactory),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('notify-home-setup-card-cta')));
      await tester.pumpAndSettle();

      expect(find.text('connect-screen-marker'), findsOneWidget);
    });

    testWidgets('tapping the chip opens the Notify settings screen',
        (tester) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: NotifyHomeChip()),
          ),
          GoRoute(
            path: NotifySettingsScreen.routePath,
            name: NotifySettingsScreen.routeName,
            builder: (_, _) =>
                const Scaffold(body: Text('notify-settings-marker')),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectedAgentCountProvider.overrideWith((ref) => 2),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(splashFactory: NoSplash.splashFactory),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(NotifyHomeChip.chipKey));
      await tester.pumpAndSettle();

      expect(find.text('notify-settings-marker'), findsOneWidget);
    });
  });
}
