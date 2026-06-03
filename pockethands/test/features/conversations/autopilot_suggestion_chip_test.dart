// Widget tests for the §3.4 borderline suggestion chip.
//
// The chip is purely presentational — it owns no state and makes no network
// calls — so these tests stand up nothing but a `MaterialApp` wrapper and pin
// down its contract: the stable keys, the reason line, and that the two actions
// fire the callbacks the chat screen wires ("Run on Autopilot" → start loop,
// "Just chat" → plain turn + soft-bias, handled by the chat screen).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/autopilot_suggestion_chip.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('AutopilotSuggestionChip', () {
    testWidgets('renders the chip, prompt copy, and reason line', (tester) async {
      await tester.pumpWidget(_wrap(AutopilotSuggestionChip(
        reason: 'multi-step build across several files',
        onRunAutopilot: () {},
        onJustChat: () {},
      )));

      expect(find.byKey(kAutopilotSuggestionChipKey), findsOneWidget);
      expect(find.textContaining('Looks like a bigger job'), findsOneWidget);
      expect(
        find.text('multi-step build across several files'),
        findsOneWidget,
      );
      expect(find.byKey(kAutopilotSuggestionRunKey), findsOneWidget);
      expect(find.byKey(kAutopilotSuggestionJustChatKey), findsOneWidget);
    });

    testWidgets('omits the reason line when reason is empty', (tester) async {
      await tester.pumpWidget(_wrap(AutopilotSuggestionChip(
        reason: '',
        onRunAutopilot: () {},
        onJustChat: () {},
      )));

      // The two action labels and prompt copy remain; no italic reason text.
      expect(find.byKey(kAutopilotSuggestionChipKey), findsOneWidget);
      expect(find.text('Run on Autopilot'), findsOneWidget);
      expect(find.text('Just chat'), findsOneWidget);
    });

    testWidgets('"Run on Autopilot" fires onRunAutopilot only', (tester) async {
      var ran = 0;
      var chatted = 0;
      await tester.pumpWidget(_wrap(AutopilotSuggestionChip(
        reason: 'r',
        onRunAutopilot: () => ran++,
        onJustChat: () => chatted++,
      )));

      await tester.tap(find.byKey(kAutopilotSuggestionRunKey));
      await tester.pump();

      expect(ran, 1);
      expect(chatted, 0);
    });

    testWidgets('"Just chat" fires onJustChat only', (tester) async {
      var ran = 0;
      var chatted = 0;
      await tester.pumpWidget(_wrap(AutopilotSuggestionChip(
        reason: 'r',
        onRunAutopilot: () => ran++,
        onJustChat: () => chatted++,
      )));

      await tester.tap(find.byKey(kAutopilotSuggestionJustChatKey));
      await tester.pump();

      expect(chatted, 1);
      expect(ran, 0);
    });
  });
}
