// Widget tests for NewChatPickerScreen (GOCODE_CHAT_HOME_UX §2.5).
//
// Tracker line under test (deliverable 4 → 5 hand-off):
//   "Tapping it navigates to the new-chat picker page (2.5)."
//
// This iteration only stands up the navigation destination — the picker
// content (search bar, always-visible "New Project" row, recency-sorted
// projects) lands in the following deliverable-5 tasks. These tests assert
// the page renders as a real, titled destination so the Home wiring has
// somewhere to land.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/new_chat/new_chat_picker_screen.dart';

void main() {
  testWidgets('renders an AppBar titled "New chat" and is keyed',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: NewChatPickerScreen()),
    );

    expect(find.byKey(NewChatPickerScreen.screenKey), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('New chat')),
      findsOneWidget,
    );
  });

  test('exposes a stable route name and path for go_router', () {
    expect(NewChatPickerScreen.routeName, 'new-chat-picker');
    expect(NewChatPickerScreen.routePath, '/new-chat-picker');
  });
}
