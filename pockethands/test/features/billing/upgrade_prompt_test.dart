// Widget tests for the app-wide gating prompts (Commercial Launch PRD §4 T-C5:
// "Gating prompts reused app-wide").

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/billing/plans_screen.dart';
import 'package:pockethands/features/billing/upgrade_prompt.dart';

Widget _wrap(Widget child) => ProviderScope(
      child: MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  testWidgets('UpgradePromptBanner shows the gate-specific message + CTA',
      (tester) async {
    await tester.pumpWidget(_wrap(
      const UpgradePromptBanner(
        message: "You're on Free — upgrade to run 3 loops",
      ),
    ));

    expect(find.text("You're on Free — upgrade to run 3 loops"),
        findsOneWidget);
    expect(find.byKey(const ValueKey('upgrade_prompt_cta')), findsOneWidget);
    expect(find.text('See plans'), findsOneWidget);
  });

  testWidgets('banner CTA opens the Plans screen', (tester) async {
    await tester.pumpWidget(_wrap(
      const UpgradePromptBanner(message: 'limit reached'),
    ));

    await tester.tap(find.byKey(const ValueKey('upgrade_prompt_cta')));
    await tester.pumpAndSettle();

    expect(find.byType(PlansScreen), findsOneWidget);
  });

  testWidgets('custom onUpgrade overrides the default navigation',
      (tester) async {
    var tapped = 0;
    await tester.pumpWidget(_wrap(
      UpgradePromptBanner(
        message: 'limit reached',
        onUpgrade: () => tapped++,
      ),
    ));

    await tester.tap(find.byKey(const ValueKey('upgrade_prompt_cta')));
    await tester.pumpAndSettle();

    expect(tapped, 1);
    expect(find.byType(PlansScreen), findsNothing);
  });

  testWidgets('showUpgradePrompt sheet shows message and CTA opens Plans',
      (tester) async {
    await tester.pumpWidget(_wrap(
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => showUpgradePrompt(
            context,
            message: 'Upgrade to run more loops',
          ),
          child: const Text('open'),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Upgrade to run more loops'), findsOneWidget);
    expect(find.byKey(const ValueKey('upgrade_prompt_sheet_cta')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('upgrade_prompt_sheet_cta')));
    await tester.pumpAndSettle();

    expect(find.byType(PlansScreen), findsOneWidget);
  });

  testWidgets('showUpgradePrompt "Not now" dismisses without navigating',
      (tester) async {
    await tester.pumpWidget(_wrap(
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => showUpgradePrompt(context, message: 'limit'),
          child: const Text('open'),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();

    expect(find.byType(PlansScreen), findsNothing);
    expect(find.text('limit'), findsNothing);
  });
}
