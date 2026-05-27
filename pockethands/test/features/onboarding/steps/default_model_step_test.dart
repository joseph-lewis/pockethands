// Widget tests for DefaultModelStep (LLM Profiles overhaul, T-LP-13 /
// PRD §6 Phase G).
//
// Covers what the tracker line requires of the "optional expansion":
//   1. Render — the step shows the live "Add an LLM provider" card
//      (with chevron) alongside the "Finish setup" primary CTA.
//   2. Navigation intent — tapping the card invokes the entry point
//      into the Add-LLM-provider flow. The default handler pushes a
//      GoRoute, so the test injects `onAddProvider` to assert dispatch
//      without standing up the full router (mirrors
//      ProviderPickerScreen's `onProviderSelected` test seam).
//   3. Thin-entry-point guarantee — the step never references
//      auth_controller machinery; rendering it needs nothing more than
//      a bare ProviderScope (the onboarding controller builds its own
//      initial state).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/onboarding/steps/default_model_step.dart';

Widget _host({void Function(BuildContext context)? onAddProvider}) {
  return ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: DefaultModelStep(onAddProvider: onAddProvider),
      ),
    ),
  );
}

void main() {
  group('DefaultModelStep', () {
    testWidgets('renders the Add-LLM-provider card and Finish setup CTA',
        (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.text('Add an LLM provider'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-llm-provider-card')),
          findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Finish setup'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping the card dispatches the add-provider entry point',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(_host(onAddProvider: (_) => taps++));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('add-llm-provider-card')));
      await tester.pumpAndSettle();

      expect(taps, 1);
    });

    testWidgets('renders without any router or auth overrides', (tester) async {
      // The thin entry point must not depend on auth_controller wiring —
      // a bare ProviderScope is enough to build it.
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.byType(DefaultModelStep), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
