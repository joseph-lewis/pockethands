// Tests for T-AP2-FL6 — the first-sign-in banner (PRD §6.1).
//
// Covers:
//   - FirstSignInBannerState.visibleAt — the pure visibility predicate
//     across all three hide-triggers (dismiss / opt-in / 3-day decay).
//   - The widget renders a MaterialBanner for a brand-new user and
//     collapses to nothing once any hide-trigger has fired.
//   - Dismiss + reload: the dismissal persists, so a fresh controller
//     hydrating from the same store keeps the banner gone (PRD:
//     "persists dismissal").
//   - The 3-day decay, driven by a mocked clock.
//   - markMcpOptedIn hides the banner and persists the flag.
//   - A store failure (no shared_preferences) silently hides the
//     banner instead of throwing.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/onboarding/first_sign_in_banner.dart';

// ─── Helpers ─────────────────────────────────────────────────────────

/// A fixed anchor instant used across the clock-sensitive tests.
final DateTime _t0 = DateTime(2026, 5, 22, 12);

Widget _harness({
  required FirstSignInBannerStore store,
  required DateTime now,
}) {
  return ProviderScope(
    overrides: [
      firstSignInBannerStoreProvider.overrideWithValue(store),
      firstSignInBannerClockProvider.overrideWithValue(() => now),
    ],
    child: const MaterialApp(
      home: Scaffold(body: FirstSignInBanner()),
    ),
  );
}

/// A [FirstSignInBannerStore] that throws on every call — simulates
/// `shared_preferences` being unavailable.
class _ThrowingFirstSignInBannerStore implements FirstSignInBannerStore {
  @override
  Future<FirstSignInBannerPersisted> load() async =>
      throw Exception('shared_preferences unavailable');

  @override
  Future<void> setDismissed() async =>
      throw Exception('shared_preferences unavailable');

  @override
  Future<void> setMcpOptedIn() async =>
      throw Exception('shared_preferences unavailable');

  @override
  Future<void> setFirstSeen(DateTime when) async =>
      throw Exception('shared_preferences unavailable');
}

void main() {
  // ─── Pure predicate ───────────────────────────────────────────────

  group('FirstSignInBannerState.visibleAt', () {
    test('hidden until hydration completes', () {
      const state = FirstSignInBannerState();
      expect(state.visibleAt(_t0), isFalse);
    });

    test('visible for a fresh, hydrated user inside the 3-day window', () {
      final state = FirstSignInBannerState(
        hydrated: true,
        firstSeen: _t0,
      );
      expect(state.visibleAt(_t0), isTrue);
      expect(state.visibleAt(_t0.add(const Duration(days: 2))), isTrue);
    });

    test('hidden once dismissed', () {
      final state = FirstSignInBannerState(
        hydrated: true,
        dismissed: true,
        firstSeen: _t0,
      );
      expect(state.visibleAt(_t0), isFalse);
    });

    test('hidden once an MCP has been opted into', () {
      final state = FirstSignInBannerState(
        hydrated: true,
        mcpOptedIn: true,
        firstSeen: _t0,
      );
      expect(state.visibleAt(_t0), isFalse);
    });

    test('hidden after the 3-day lifetime elapses', () {
      final state = FirstSignInBannerState(
        hydrated: true,
        firstSeen: _t0,
      );
      // Exactly 3 days → boundary is exclusive, so hidden.
      expect(
        state.visibleAt(_t0.add(kFirstSignInBannerLifetime)),
        isFalse,
      );
      expect(
        state.visibleAt(_t0.add(const Duration(days: 4))),
        isFalse,
      );
    });
  });

  // ─── Widget ───────────────────────────────────────────────────────

  group('FirstSignInBanner widget', () {
    testWidgets('renders for a brand-new user', (tester) async {
      final store = InMemoryFirstSignInBannerStore();
      await tester.pumpWidget(_harness(store: store, now: _t0));
      await tester.pumpAndSettle();

      expect(find.byKey(FirstSignInBanner.bannerKey), findsOneWidget);
      expect(find.text(kFirstSignInBannerText), findsOneWidget);
      // First-seen was stamped so the 3-day decay has an anchor.
      expect(store.firstSeenForTest, _t0);
    });

    testWidgets('dismiss then reload keeps the banner gone',
        (tester) async {
      // A single store instance is shared across the two pumps so it
      // behaves like `shared_preferences` surviving an app restart.
      final store = InMemoryFirstSignInBannerStore();
      await tester.pumpWidget(_harness(store: store, now: _t0));
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsOneWidget);

      await tester.tap(find.byKey(FirstSignInBanner.dismissKey));
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsNothing);
      expect(store.dismissedForTest, isTrue);

      // "Reload" — a fresh ProviderScope/controller hydrating from the
      // same store. The banner must stay gone.
      await tester.pumpWidget(_harness(store: store, now: _t0));
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsNothing);
    });

    testWidgets('3-day decay hides the banner (mocked clock)',
        (tester) async {
      // Day 2 — still inside the window.
      await tester.pumpWidget(
        _harness(
          store: InMemoryFirstSignInBannerStore(firstSeen: _t0),
          now: _t0.add(const Duration(days: 2)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsOneWidget);

      // Day 4 — past the 3-day lifetime.
      await tester.pumpWidget(
        _harness(
          store: InMemoryFirstSignInBannerStore(firstSeen: _t0),
          now: _t0.add(const Duration(days: 4)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsNothing);
    });

    testWidgets('hidden when the user has already opted into an MCP',
        (tester) async {
      await tester.pumpWidget(
        _harness(
          store: InMemoryFirstSignInBannerStore(
            mcpOptedIn: true,
            firstSeen: _t0,
          ),
          now: _t0,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(FirstSignInBanner.bannerKey), findsNothing);
    });

    testWidgets('silently hidden when the store is unavailable',
        (tester) async {
      await tester.pumpWidget(
        _harness(store: _ThrowingFirstSignInBannerStore(), now: _t0),
      );
      await tester.pumpAndSettle();
      // No exception, and the banner simply never renders.
      expect(find.byKey(FirstSignInBanner.bannerKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  // ─── Controller ───────────────────────────────────────────────────

  group('FirstSignInBannerController', () {
    ProviderContainer makeContainer(FirstSignInBannerStore store) {
      final container = ProviderContainer(
        overrides: [
          firstSignInBannerStoreProvider.overrideWithValue(store),
          firstSignInBannerClockProvider.overrideWithValue(() => _t0),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('stamps first-seen for a brand-new install', () async {
      final store = InMemoryFirstSignInBannerStore();
      final container = makeContainer(store);
      container.read(firstSignInBannerControllerProvider);
      await pumpEventQueue();

      expect(store.firstSeenForTest, _t0);
      final state = container.read(firstSignInBannerControllerProvider);
      expect(state.hydrated, isTrue);
      expect(state.visibleAt(_t0), isTrue);
    });

    test('does not re-stamp first-seen for a returning user', () async {
      final earlier = _t0.subtract(const Duration(days: 1));
      final store =
          InMemoryFirstSignInBannerStore(firstSeen: earlier);
      final container = makeContainer(store);
      container.read(firstSignInBannerControllerProvider);
      await pumpEventQueue();

      expect(store.firstSeenForTest, earlier);
    });

    test('markMcpOptedIn hides the banner and persists the flag',
        () async {
      final store = InMemoryFirstSignInBannerStore();
      final container = makeContainer(store);
      container.read(firstSignInBannerControllerProvider);
      await pumpEventQueue();
      expect(
        container
            .read(firstSignInBannerControllerProvider)
            .visibleAt(_t0),
        isTrue,
      );

      await container
          .read(firstSignInBannerControllerProvider.notifier)
          .markMcpOptedIn();

      expect(
        container
            .read(firstSignInBannerControllerProvider)
            .visibleAt(_t0),
        isFalse,
      );
      expect(store.mcpOptedInForTest, isTrue);
    });

    test('dismiss persists the flag', () async {
      final store = InMemoryFirstSignInBannerStore();
      final container = makeContainer(store);
      container.read(firstSignInBannerControllerProvider);
      await pumpEventQueue();

      await container
          .read(firstSignInBannerControllerProvider.notifier)
          .dismiss();

      expect(store.dismissedForTest, isTrue);
      expect(
        container
            .read(firstSignInBannerControllerProvider)
            .visibleAt(_t0),
        isFalse,
      );
    });
  });
}
