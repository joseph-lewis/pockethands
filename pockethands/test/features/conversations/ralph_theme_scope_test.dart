// B-AC3 (PRD §12.6): the orange theme is scoped to the chat subtree of a
// Ralph-mode conversation only — no other screen changes colour.
//
// B-AC1 wired the recolour as a scoped `Theme` override that wraps ChatScreen's
// own returned `Scaffold` (chat_screen.dart) — NOT the global `MaterialApp`
// theme in app.dart. B-AC3 is the invariant that locks that scoping down:
//
//   1. The override must be *local* — a widget OUTSIDE the override (a sibling
//      subtree, an ancestor) keeps the base deep-purple theme. Orange must not
//      bleed up into the app shell or sideways into other routes.
//   2. The recolour hook (`ralphChatTheme`) must live INSIDE ChatScreen wrapping
//      its own Scaffold, and the global theme (app.dart/main.dart) must never
//      reference it — otherwise the orange would apply app-wide, not just to a
//      Ralph-mode chat.
//
// (1) is a deterministic widget test of the exact scoping pattern; (2) is a
// source-level guard so a future edit that hoists the override to the app theme
// (or imports the Ralph theme into another screen) fails here immediately.
// Source scanning keeps the test fast and timer-free — it does not stand up
// ChatScreen's event-poll loop (mirrors ralph_theme_test.dart / B-AC2).
//
// `flutter test` runs with the package root as the working directory, so the
// relative `lib/...` paths resolve against the pockethands package.

import 'dart:io';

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

  File libFile(String relative) {
    final f = File(relative);
    expect(
      f.existsSync(),
      isTrue,
      reason: '$relative not found — run from the pockethands package root. '
          'cwd=${Directory.current.path}',
    );
    return f;
  }

  testWidgets(
      'the orange override is scoped to its subtree — siblings and the root '
      'keep the base theme', (tester) async {
    final base = baseDarkTheme();
    late ColorScheme insideChat; // under the Theme override (the chat subtree)
    late ColorScheme outsideChat; // a sibling subtree (another screen / shell)

    await tester.pumpWidget(
      MaterialApp(
        theme: base,
        home: Column(
          children: [
            // Mirrors ChatScreen.build: the override wraps ONLY this subtree
            // (its own Scaffold), exactly as `Theme(data: ralphChatTheme(...),
            // child: scaffold)` does in chat_screen.dart.
            Builder(
              builder: (context) => Theme(
                data: ralphChatTheme(Theme.of(context)),
                child: Builder(builder: (inner) {
                  insideChat = Theme.of(inner).colorScheme;
                  return const SizedBox.shrink();
                }),
              ),
            ),
            // A SIBLING subtree, not wrapped by the override — stands in for any
            // other screen / the app shell. It must keep the base theme.
            Builder(builder: (sibling) {
              outsideChat = Theme.of(sibling).colorScheme;
              return const SizedBox.shrink();
            }),
          ],
        ),
      ),
    );

    // Inside the chat subtree: orange (this is what the composer's
    // borderSide-less OutlineInputBorder and the toggle resolve from).
    expect(insideChat.outline, kRalphOrange);

    // Outside the chat subtree: the unchanged deep-purple base — the orange did
    // NOT leak to a sibling. (B-AC3: "no other screen changes colour".)
    expect(outsideChat.outline, base.colorScheme.outline);
    expect(outsideChat.outline, isNot(kRalphOrange));
    expect(outsideChat.primary, base.colorScheme.primary);
  });

  test(
      'the override is GATED on a live Autopilot loop and wraps ChatScreen\'s '
      'own Scaffold (idle chats return the bare scaffold)', () {
    final src = libFile('lib/features/conversations/chat_screen.dart')
        .readAsStringSync();
    // Match the whole conditional, not just the pieces: the override
    // `Theme(data: ralphChatTheme(...), child: scaffold)` must be the TRUE arm
    // of a `loopActive ? … : scaffold` ternary, and the FALSE arm must be the
    // bare `scaffold`. Phase 5 removed the Agent⇄Ralph toggle, so the orange is
    // now re-keyed off `loopActive` (autopilotLoopActiveProvider, PRD §6.4) —
    // not the old `isRalph` flag. This proves the recolour is (a) scoped to the
    // locally built scaffold (the chat subtree, not the app theme) AND (b)
    // gated on a live loop, so idle chats and every other screen stay
    // unchanged. (`\s` matches across newlines via dotAll — the ternary spans
    // three lines in the source.)
    final gated = RegExp(
      r'loopActive\s*\?\s*Theme\(\s*data:\s*ralphChatTheme\(.*?\),\s*'
      r'child:\s*scaffold\s*\)\s*:\s*scaffold',
      dotAll: true,
    );
    expect(
      gated.hasMatch(src),
      isTrue,
      reason: 'chat_screen.dart must return `loopActive ? Theme(data: '
          'ralphChatTheme(...), child: scaffold) : scaffold` so the orange is '
          'scoped to the chat subtree AND gated on a live Autopilot loop '
          '(B-AC3). An unconditional wrap, or wrapping something other than the '
          'local scaffold, must fail here.',
    );
  });

  test('the global theme never pulls in the Ralph orange', () {
    // If app.dart / main.dart referenced ralphChatTheme / kRalphOrange / the
    // ralph_theme import, the orange would apply app-wide and break B-AC3. The
    // global theme must stay deep-purple-seeded.
    for (final path in const ['lib/app.dart', 'lib/main.dart']) {
      final f = File(path);
      if (!f.existsSync()) continue; // not all entry points exist in every tree
      final src = f.readAsStringSync();
      for (final needle in const [
        'ralphChatTheme',
        'kRalphOrange',
        'ralph_theme.dart',
      ]) {
        expect(
          src.contains(needle),
          isFalse,
          reason: '$path references "$needle" — the Ralph orange must stay '
              'scoped to the chat subtree, never the global theme (B-AC3).',
        );
      }
    }
  });

  test('only the chat screen imports the Ralph theme (no cross-screen leak)',
      () {
    // The override can only recolour a screen that imports ralph_theme.dart.
    // Locking the import to chat_screen.dart proves no other screen can apply
    // the orange theme. Scan all of lib/ for the import.
    final importers = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('ralph_theme.dart')) continue; // the def itself
      if (entity.readAsStringSync().contains('ralph_theme.dart')) {
        importers.add(entity.path);
      }
    }
    expect(
      importers.length,
      1,
      reason: 'ralph_theme.dart must be imported by exactly one screen so the '
          'orange cannot leak to others. Importers: $importers',
    );
    expect(importers.single, endsWith('chat_screen.dart'));
  });
}
