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

  // --------------------------------------------------------------------------
  // Tracker line under test (§2.4 acceptance criterion 3):
  //   "It is keyboard/scroll friendly and matches the app's visual style."
  //
  // The button is mounted in the home screen's fixed chrome Column, BETWEEN
  // the search bar and the Expanded(HomeBody) (home_screen.dart ~273-282).
  // These tests assert the two properties of that placement + styling:
  //   * visual style — a full-width Material 3 FilledButton primary action
  //     that inherits the ambient theme's colour scheme (not a bespoke,
  //     hard-coded colour), with the app's rounded-pill shape.
  //   * keyboard/scroll friendly — pinned above a scrolling list (it does NOT
  //     scroll away with the recent-chats body) and survives the keyboard
  //     inset (a constrained viewport with a bottom viewInsets) with no
  //     RenderFlex overflow while staying findable + hit-testable.
  // --------------------------------------------------------------------------

  group('matches the app visual style', () {
    testWidgets('is a full-width Material 3 FilledButton (primary action)',
        (tester) async {
      await tester.pumpWidget(_wrap(HomeNewChatButton(onPressed: () {})));

      // Material 3 FilledButton = the app's "primary action" affordance.
      expect(find.byType(FilledButton), findsOneWidget);

      // Full-width: a SizedBox(width: infinity) wraps the button so it spans
      // the home body like the other full-width home rows.
      final sized = tester.widget<SizedBox>(
        find.ancestor(
          of: find.byType(FilledButton),
          matching: find.byType(SizedBox),
        ).first,
      );
      expect(sized.width, double.infinity);
    });

    testWidgets('inherits the ambient theme colour scheme (not hard-coded)',
        (tester) async {
      const seed = Color(0xFF7E2FAE); // a distinctive purple seed
      final scheme = ColorScheme.fromSeed(seedColor: seed);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme, useMaterial3: true),
          home: Scaffold(body: HomeNewChatButton(onPressed: () {})),
        ),
      );

      // FilledButton with no explicit backgroundColor resolves to the theme's
      // primary — confirming the button "matches the app's visual style"
      // rather than pinning a one-off colour.
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(FilledButton),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, scheme.primary);
    });

    testWidgets('uses the app rounded-pill shape', (tester) async {
      await tester.pumpWidget(_wrap(HomeNewChatButton(onPressed: () {})));

      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      final shape = button.style
          ?.shape
          ?.resolve(<WidgetState>{}) as RoundedRectangleBorder?;
      expect(shape, isNotNull);
      expect(shape!.borderRadius, BorderRadius.circular(28));
    });
  });

  group('is keyboard/scroll friendly', () {
    // Mirror the home_screen.dart chrome: a fixed search field + the New chat
    // button pinned ABOVE an Expanded scrolling body.
    Widget homeLikeChrome({double bottomInset = 0}) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              viewInsets: EdgeInsets.only(bottom: bottomInset),
            ),
            child: Scaffold(
              // resizeToAvoidBottomInset (default true) pads the body by the
              // keyboard inset — the same mechanism the real home relies on.
              body: Column(
                children: [
                  const TextField(key: ValueKey('search')),
                  HomeNewChatButton(onPressed: () {}),
                  Expanded(
                    child: ListView(
                      key: const ValueKey('recents'),
                      children: List.generate(
                        40,
                        (i) => ListTile(title: Text('chat $i')),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

    testWidgets('stays pinned above the recent-chats list while it scrolls',
        (tester) async {
      await tester.pumpWidget(homeLikeChrome());

      final before = tester.getTopLeft(
        find.byKey(HomeNewChatButton.buttonKey),
      );

      // Scroll the recent-chats body up; the pinned button must not move.
      await tester.drag(
        find.byKey(const ValueKey('recents')),
        const Offset(0, -400),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(HomeNewChatButton.buttonKey), findsOneWidget);
      final after = tester.getTopLeft(
        find.byKey(HomeNewChatButton.buttonKey),
      );
      expect(after, before); // pinned in the fixed chrome, did not scroll away
    });

    testWidgets('no overflow + stays tappable when the keyboard is open',
        (tester) async {
      // A tall keyboard inset on a normal viewport — the Expanded body
      // absorbs the squeeze, so the pinned button must NOT overflow.
      await tester.pumpWidget(homeLikeChrome(bottomInset: 320));
      await tester.pump();

      // pump() throws if a RenderFlex overflowed during layout.
      expect(tester.takeException(), isNull);

      // Still present and hit-testable above the keyboard.
      expect(find.byKey(HomeNewChatButton.buttonKey), findsOneWidget);
      await tester.tap(find.byKey(HomeNewChatButton.buttonKey));
      await tester.pump();
    });
  });
}
