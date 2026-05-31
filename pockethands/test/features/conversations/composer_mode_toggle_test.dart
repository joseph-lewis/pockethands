// Widget tests for the Agent ⇄ Ralph composer toggle (PRD §3.1, tracker T02).
//
// Verifies the segmented control renders both modes, defaults to Agent, flips
// + persists when tapped, and reflects a persisted Ralph value after the
// controller's async bootstrap. Uses the in-memory store (same injection point
// as the T01 unit tests) so no shared_preferences mock channel is needed.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/composer_mode.dart';
import 'package:pockethands/features/conversations/composer_mode_toggle.dart';

Widget _wrap(InMemoryComposerModeStore store) {
  return ProviderScope(
    overrides: [composerModeStoreProvider.overrideWithValue(store)],
    child: const MaterialApp(
      home: Scaffold(body: ComposerModeToggle(conversationId: 'conv-1')),
    ),
  );
}

void main() {
  testWidgets('renders both segments and defaults to Agent', (tester) async {
    final store = InMemoryComposerModeStore();
    await tester.pumpWidget(_wrap(store));
    await tester.pumpAndSettle();

    expect(find.byKey(kComposerModeToggleKey), findsOneWidget);
    expect(find.text('Agent'), findsOneWidget);
    expect(find.text('Ralph'), findsOneWidget);

    final control = tester.widget<SegmentedButton<ComposerMode>>(
      find.byKey(kComposerModeToggleKey),
    );
    expect(control.selected, {ComposerMode.agent});
  });

  testWidgets('tapping Ralph flips state and persists', (tester) async {
    final store = InMemoryComposerModeStore();
    await tester.pumpWidget(_wrap(store));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ralph'));
    await tester.pumpAndSettle();

    final control = tester.widget<SegmentedButton<ComposerMode>>(
      find.byKey(kComposerModeToggleKey),
    );
    expect(control.selected, {ComposerMode.ralph});
    expect(store.peek('mode:conv-1'), ComposerMode.ralph);
  });

  testWidgets('reflects a persisted Ralph value after bootstrap', (
    tester,
  ) async {
    final store = InMemoryComposerModeStore({
      'mode:conv-1': ComposerMode.ralph,
    });
    await tester.pumpWidget(_wrap(store));
    await tester.pumpAndSettle();

    final control = tester.widget<SegmentedButton<ComposerMode>>(
      find.byKey(kComposerModeToggleKey),
    );
    expect(control.selected, {ComposerMode.ralph});
  });

  testWidgets('disabled toggle is not interactive', (tester) async {
    final store = InMemoryComposerModeStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [composerModeStoreProvider.overrideWithValue(store)],
        child: const MaterialApp(
          home: Scaffold(
            body: ComposerModeToggle(conversationId: 'conv-1', enabled: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ralph'));
    await tester.pumpAndSettle();

    final control = tester.widget<SegmentedButton<ComposerMode>>(
      find.byKey(kComposerModeToggleKey),
    );
    expect(control.selected, {ComposerMode.agent});
    expect(store.peek('mode:conv-1'), isNull);
  });
}
