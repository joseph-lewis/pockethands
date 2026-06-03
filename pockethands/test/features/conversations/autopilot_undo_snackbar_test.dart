// Tests for the §3.3 auto-fire "Building this on Autopilot — Undo" snackbar.
//
// The snackbar's copy/timing are centralized in `buildAutopilotUndoSnackBar`
// (the canonical source of truth, Phase 4) so the §3.3 guarantee — exact
// message, the ~8s window, an "Undo" action that fires the supplied callback —
// is verifiable without standing up the whole chat widget tree. The actual
// force-stop + restore-to-composer wiring lives in the chat screen's
// `_undoAutopilot`; here we only pin the canonical surface the chat screen
// builds.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';

void main() {
  group('autopilot Undo snackbar (§3.3)', () {
    test('canonical copy/timing constants match the PRD §3.3 spec', () {
      expect(kAutopilotUndoMessage, 'Building this on Autopilot');
      expect(kAutopilotUndoActionLabel, 'Undo');
      // ~8s window per §3.3.
      expect(kAutopilotUndoDuration, const Duration(seconds: 8));
    });

    test('builder wires the canonical content, duration, and action label', () {
      final snack = buildAutopilotUndoSnackBar(onUndo: () {});

      expect(snack.duration, kAutopilotUndoDuration);
      final content = snack.content as Text;
      expect(content.data, kAutopilotUndoMessage);
      expect(snack.action, isNotNull);
      expect(snack.action!.label, kAutopilotUndoActionLabel);
    });

    testWidgets('shows the snackbar and the Undo action fires onUndo once',
        (tester) async {
      var undone = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                buildAutopilotUndoSnackBar(onUndo: () => undone++),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('go'));
      await tester.pump(); // surface the snackbar
      await tester.pump(const Duration(milliseconds: 750)); // settle entrance

      expect(find.text(kAutopilotUndoMessage), findsOneWidget);
      expect(find.text(kAutopilotUndoActionLabel), findsOneWidget);

      await tester.tap(find.text(kAutopilotUndoActionLabel));
      await tester.pump();

      expect(undone, 1);
    });
  });
}
