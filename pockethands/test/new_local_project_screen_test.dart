// Widget tests for the local-first new-project landing page
// (GOCODE_CHAT_HOME_UX §2.6 / deliverable 6).
//
// Tracker line under test (§2.5): "Tapping 'New Project' enters the local-first
// flow (2.6)." This file covers the destination of that tap — the landing page
// that introduces the local-first project. The picker-side wiring (the row
// invoking onNewProject) is covered in new_chat_picker_screen_test.dart.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/new_chat/new_local_project_screen.dart';

// NewLocalProjectScreen is a ConsumerWidget (it reads providers to launch the
// local-first chat), so it needs a ProviderScope ancestor.
Widget _host(Widget child) => ProviderScope(child: MaterialApp(home: child));

void main() {
  group('NewLocalProjectScreen route', () {
    test('exposes a stable route name and path for go_router', () {
      expect(NewLocalProjectScreen.routeName, 'new-local-project');
      expect(NewLocalProjectScreen.routePath, '/new-local-project');
    });
  });

  group('NewLocalProjectScreen layout (§2.6)', () {
    testWidgets('renders the local-first intro', (tester) async {
      await tester.pumpWidget(_host(const NewLocalProjectScreen()));

      expect(find.byKey(NewLocalProjectScreen.screenKey), findsOneWidget);
      expect(find.text('New project'), findsOneWidget); // app bar
      expect(find.text('Start a local project'), findsOneWidget);
      // The defining promise of the local-first flow: no remote until push.
      expect(
        find.textContaining('No remote until you push'),
        findsOneWidget,
      );
    });

    testWidgets('shows an enabled "Start working" CTA that opens the chat',
        (tester) async {
      await tester.pumpWidget(_host(const NewLocalProjectScreen()));

      final start = find.byKey(NewLocalProjectScreen.startButtonKey);
      expect(start, findsOneWidget);
      expect(find.text('Start working'), findsOneWidget);
      // The CTA is enabled (a tappable launch action, not a disabled stub).
      final button = tester.widget<FilledButton>(start);
      expect(button.onPressed, isNotNull);
    });
  });
}
