// B-AC2 (PRD §12.6): a single Ralph brand colour token (`kRalphOrange`) is the
// sole source of truth; no ad-hoc orange shades are added to the chat page.
//
// B-AC1 already introduced `kRalphOrange` + `ralphChatTheme()` and wired the
// scoped Theme override into ChatScreen. B-AC2 is the *invariant* that locks
// that down: there must be exactly ONE definition of the orange token, the
// chat-page widgets must derive their colour from the theme (never hand-pick an
// orange `Colors.orange`/`amber`/raw hex), and the raw brand hex must not be
// duplicated outside its single declaration. These are source-level guards, so
// the test scans the actual `lib/` sources rather than rendering widgets —
// deterministic, fast, and regression-proof (a future edit that sneaks an
// ad-hoc orange onto the chat page fails here immediately).
//
// `flutter test` runs with the package root as the working directory, so the
// relative `lib/...` paths resolve against the pockethands package.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/ralph_theme.dart';

void main() {
  // The widgets that make up the chat page (PRD §12.2). The empty-state
  // placeholder and the `_RalphDraftingBubble` live inside chat_screen.dart.
  const chatPageSources = <String>[
    'lib/features/conversations/chat_screen.dart',
    'lib/features/conversations/composer_mode_toggle.dart',
    'lib/features/conversations/ralph_composer_status_strip.dart',
  ];

  // The brand hex, written without the `0x` prefix so the matcher below can
  // catch it case-insensitively regardless of how it's spelled.
  const brandHexBody = 'FB8C00';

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

  test('kRalphOrange is declared exactly once (single source of truth)', () {
    // Match the *assignment* of the token (`kRalphOrange =`) rather than one
    // exact declaration spelling, so any valid Dart form counts — `const Color
    // kRalphOrange = …`, `static const … kRalphOrange = …`, or `const
    // kRalphOrange = Color(…)`. The negative lookahead excludes equality (`==`)
    // so a comparison usage isn't mistaken for a declaration.
    final declRe = RegExp(r'kRalphOrange\s*=(?!=)');
    final dir = Directory('lib/features/conversations');
    final decls = <String>[];
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final count = declRe.allMatches(entity.readAsStringSync()).length;
      for (var i = 0; i < count; i++) {
        decls.add(entity.path);
      }
    }
    expect(
      decls.length,
      1,
      reason: 'kRalphOrange must be the sole source of truth, declared once. '
          'Found assignment(s) in: $decls',
    );
    expect(decls.single, endsWith('ralph_theme.dart'));
  });

  test('no ad-hoc orange shades on the chat page', () {
    // Forbidden ways to hand-pick an orange that bypass the kRalphOrange token.
    // Covers the Material orange family in all its spellings, plus the common
    // raw-hex orange literals (incl. the brand hex itself, which must be
    // referenced by symbol, never re-typed) and the low-level Color builders
    // that can smuggle an orange in without a named constant.
    final forbidden = <RegExp>[
      RegExp(r'Colors\.(orange|deepOrange|amber)', caseSensitive: false),
      // The brand hex + the two most common stock oranges (Material orange 500
      // 0xFFFF9800 and CSS orange 0xFFFFA500). Hex matched on its body so the
      // 0x/0xFF prefix spelling doesn't matter.
      RegExp('($brandHexBody|FF9800|FFA500)', caseSensitive: false),
      // Raw ARGB/RGBO builders have no place on the chat page — all colour must
      // come from the theme or kRalphOrange, so flag them outright.
      RegExp(r'Color\.from(ARGB|RGBO)', caseSensitive: false),
    ];
    for (final path in chatPageSources) {
      final src = libFile(path).readAsStringSync();
      for (final pattern in forbidden) {
        expect(
          pattern.hasMatch(src),
          isFalse,
          reason: '$path contains an ad-hoc orange (${pattern.pattern}). '
              'Use kRalphOrange / ralphChatTheme instead (B-AC2).',
        );
      }
    }
  });

  test('chat_screen recolours via the kRalphOrange token, not by hand', () {
    final src = libFile('lib/features/conversations/chat_screen.dart')
        .readAsStringSync();
    // The single recolour hook: the scoped Theme override from B-AC1. This ties
    // the chat page's orange to the one token rather than per-widget colouring.
    expect(
      src.contains('ralphChatTheme('),
      isTrue,
      reason: 'chat_screen.dart must recolour through ralphChatTheme() so the '
          'orange stays sourced from kRalphOrange.',
    );
  });

  test('the brand token resolves to the single documented orange', () {
    // Cross-check the symbol the sources reference equals the documented hex,
    // so "single source of truth" is anchored to a concrete value here too.
    expect(kRalphOrange, const Color(0xFFFB8C00));
  });
}
