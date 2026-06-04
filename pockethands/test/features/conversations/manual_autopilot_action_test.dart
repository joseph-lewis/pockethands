// Widget tests for the always-on manual "Run on Autopilot" override (PRD §3.5).
//
// The two affordances are purely presentational — they own no state and make no
// network calls — so these tests stand up nothing but a `MaterialApp` wrapper
// and pin down the contract the chat screen relies on: each affordance fires the
// `onRunAutopilot` callback (which chat_screen.dart wires to `_startAutopilot`,
// bypassing the classifier), and a normal tap on the wrapped send button still
// reaches the button's own onTap (the classifier-routed send) — long-press and
// tap stay distinct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/manual_autopilot_action.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('SendButtonAutopilotLongPress', () {
    testWidgets('long-press fires onRunAutopilot (the _startAutopilot wiring)',
        (tester) async {
      var ran = 0;
      var tapped = 0;
      await tester.pumpWidget(_wrap(SendButtonAutopilotLongPress(
        onRunAutopilot: () => ran++,
        child: IconButton(
          key: const ValueKey('composer-send-button'),
          icon: const Icon(Icons.send),
          onPressed: () => tapped++,
        ),
      )));

      await tester.longPress(find.byKey(kSendButtonAutopilotLongPressKey));
      await tester.pump();

      // Long-press → manual override only; the classifier-routed tap is NOT run.
      expect(ran, 1);
      expect(tapped, 0);
    });

    testWidgets('a normal tap still reaches the send button (not the override)',
        (tester) async {
      var ran = 0;
      var tapped = 0;
      await tester.pumpWidget(_wrap(SendButtonAutopilotLongPress(
        onRunAutopilot: () => ran++,
        child: IconButton(
          key: const ValueKey('composer-send-button'),
          icon: const Icon(Icons.send),
          onPressed: () => tapped++,
        ),
      )));

      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pump();

      expect(tapped, 1);
      expect(ran, 0);
    });

    testWidgets('a null onRunAutopilot makes the long-press inert',
        (tester) async {
      await tester.pumpWidget(_wrap(const SendButtonAutopilotLongPress(
        onRunAutopilot: null,
        child: IconButton(
          key: ValueKey('composer-send-button'),
          icon: Icon(Icons.send),
          onPressed: null,
        ),
      )));

      // No callback wired → long-press is a no-op (no exception thrown).
      await tester.longPress(find.byKey(kSendButtonAutopilotLongPressKey));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('AutopilotOverflowMenuItem', () {
    testWidgets('tapping the overflow entry fires onRunAutopilot',
        (tester) async {
      var ran = 0;
      await tester.pumpWidget(_wrap(AutopilotOverflowMenuItem(
        onRunAutopilot: () => ran++,
      )));

      expect(find.byKey(kAutopilotOverflowItemKey), findsOneWidget);
      expect(find.text('Run on Autopilot'), findsOneWidget);

      await tester.tap(find.byKey(kAutopilotOverflowItemKey));
      await tester.pump();

      expect(ran, 1);
    });

    testWidgets(
        'when a loop is already running the row reads "Autopilot is running" '
        'and is disabled (UX fix #12)', (tester) async {
      var ran = 0;
      await tester.pumpWidget(_wrap(AutopilotOverflowMenuItem(
        loopActive: true,
        onRunAutopilot: () => ran++,
      )));

      expect(find.text('Autopilot is running'), findsOneWidget);
      expect(find.text('Run on Autopilot'), findsNothing);

      // The row is disabled, so a tap must NOT start a second plan.
      await tester.tap(find.byKey(kAutopilotOverflowItemKey));
      await tester.pump();
      expect(ran, 0);
    });
  });
}
