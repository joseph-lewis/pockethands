// B-AC1 (PRD §12.6): in Ralph mode the chat page's outlines and accent text
// render orange (`kRalphOrange`); in Agent mode the page is visually unchanged.
//
// The chat page recolours by wrapping its Scaffold in a scoped `Theme` whose
// `data` is `ralphChatTheme(Theme.of(context))` (chat_screen.dart). Every
// relevant widget — the composer's borderSide-less `OutlineInputBorder`, the
// SegmentedButton mode toggle, accent text — derives its colour from
// `Theme.of(context).colorScheme`, so verifying the override pushes
// `colorScheme.outline` and `colorScheme.primary` to orange (and that the
// default deep-purple base does NOT) is the direct, deterministic check for
// B-AC1, without standing up ChatScreen's event-poll timers.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/ralph_theme.dart';

void main() {
  // The app's real base theme (app.dart): deep-purple-seeded, dark by default.
  ThemeData baseDarkTheme() => ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
      );

  test('kRalphOrange is the documented Ralph brand orange', () {
    expect(kRalphOrange, const Color(0xFFFB8C00));
  });

  test('ralphChatTheme forces outline + primary to Ralph orange', () {
    final themed = ralphChatTheme(baseDarkTheme());
    expect(themed.colorScheme.outline, kRalphOrange);
    // Seeded from kRalphOrange → primary reads as orange accent text/borders,
    // materially different from the deep-purple default's primary.
    expect(themed.colorScheme.primary,
        isNot(baseDarkTheme().colorScheme.primary));
  });

  test('ralphChatTheme preserves the base brightness (dark stays dark)', () {
    expect(ralphChatTheme(baseDarkTheme()).brightness, Brightness.dark);
    final light = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.deepPurple,
        brightness: Brightness.light,
      ),
    );
    expect(ralphChatTheme(light).brightness, Brightness.light);
  });

  test('the default (agent-mode) theme is NOT Ralph orange', () {
    // Guards B-AC1's "Agent mode visually unchanged": the unwrapped base theme
    // keeps its deep-purple-seeded outline, distinct from kRalphOrange.
    expect(baseDarkTheme().colorScheme.outline, isNot(kRalphOrange));
  });

  testWidgets('a widget under the Theme override reads orange from the scheme',
      (tester) async {
    late ColorScheme observed;
    await tester.pumpWidget(
      MaterialApp(
        theme: baseDarkTheme(),
        home: Builder(
          builder: (context) => Theme(
            data: ralphChatTheme(Theme.of(context)),
            child: Builder(
              builder: (inner) {
                observed = Theme.of(inner).colorScheme;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    // This is exactly what the composer's borderSide-less OutlineInputBorder
    // and the SegmentedButton resolve their colour from.
    expect(observed.outline, kRalphOrange);
  });
}
