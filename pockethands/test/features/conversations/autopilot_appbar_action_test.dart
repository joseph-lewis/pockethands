// Widget tests for AutopilotAppBarAction (UX fix batch 2026-06-04, #4/#6).
//
// Contract:
//   - The circular Autopilot pill is HIDDEN when no Autopilot loop is live
//     for the conversation (the only entry point to the dashboard is now
//     loop-gated — there is no permanently-visible overflow row).
//   - When a loop IS live, the pill renders and tapping it opens the
//     Autopilot dashboard as a fullscreen DIALOG (the chat stays mounted
//     underneath), with a close button that pops just the dialog.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/autopilot_appbar_action.dart';
import 'package:pockethands/features/conversations/autopilot_loop_active.dart';

const _conversationId = 'conv-abc-123';

Widget _host({required Override loopOverride}) {
  return ProviderScope(
    overrides: [loopOverride],
    child: const MaterialApp(
      home: Scaffold(
        appBar: _TestAppBar(),
        body: SizedBox.shrink(),
      ),
    ),
  );
}

class _TestAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _TestAppBar();

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: const Text('Chat'),
      actions: const [
        AutopilotAppBarAction(conversationId: _conversationId),
      ],
    );
  }
}

void main() {
  testWidgets('pill is hidden when no loop is active', (tester) async {
    await tester.pumpWidget(
      _host(
        loopOverride: autopilotLoopActiveProvider(_conversationId)
            .overrideWith((ref) => Stream<bool>.value(false)),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('chat-autopilot-appbar-action')),
      findsNothing,
    );
  });

  testWidgets('pill is shown when a loop is active', (tester) async {
    await tester.pumpWidget(
      _host(
        loopOverride: autopilotLoopActiveProvider(_conversationId)
            .overrideWith((ref) => Stream<bool>.value(true)),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('chat-autopilot-appbar-action')),
      findsOneWidget,
    );
  });
}
