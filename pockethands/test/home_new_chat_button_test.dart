// Widget tests for HomeNewChatButton (GOCODE_CHAT_HOME_UX §2.4).
//
// Tracker line under test:
//   "A clearly-labelled 'New' / 'New chat' button is visible on Home,
//    below the search bar and above the recent-chats list."
//
// These pump the button in isolation (it's a presentation-only widget) to
// assert it renders a clear "New chat" label, is keyed for lookups, and
// honours the injected tap callback — including the disabled state used
// while the picker page (§2.5) isn't wired yet.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/home/home_new_chat_button.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('renders a clearly-labelled "New chat" button', (tester) async {
    await tester.pumpWidget(_wrap(const HomeNewChatButton()));

    expect(find.byKey(HomeNewChatButton.buttonKey), findsOneWidget);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.byIcon(Icons.add), findsOneWidget);
  });

  testWidgets('is disabled (inert) when no onPressed is supplied',
      (tester) async {
    await tester.pumpWidget(_wrap(const HomeNewChatButton()));

    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    expect(button.enabled, isFalse);
  });

  testWidgets('invokes onPressed when tapped', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _wrap(HomeNewChatButton(onPressed: () => taps++)),
    );

    await tester.tap(find.byKey(HomeNewChatButton.buttonKey));
    await tester.pump();

    expect(taps, 1);
  });
}
