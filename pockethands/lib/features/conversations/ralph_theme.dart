// Ralph-mode chat theming (PRD §12, Deliverable B).
//
// When a conversation's composer mode is `ComposerMode.ralph`, the chat page
// is re-themed to Ralph's orange brand colour so it is obvious at a glance
// that the autonomous Ralph loop is active. The recolour is achieved by a
// single scoped `Theme` override around the chat subtree (see
// `ChatScreen.build`) rather than hand-colouring each widget: every relevant
// widget on the page already derives its colour from
// `Theme.of(context).colorScheme` (the composer `OutlineInputBorder` which has
// no explicit `borderSide`, the `SegmentedButton` mode toggle, accent text via
// `scheme.primary`/`onSurfaceVariant`), so overriding the scheme recolours all
// of them in one place and auto-covers future widgets too.

import 'package:flutter/material.dart';

/// Ralph Wiggum loop brand colour (orange). Single source of truth — do NOT
/// hand-pick orange shades elsewhere on the chat page (PRD §12 B-AC2).
///
/// `0xFFFB8C00` is Material orange 600. Chosen to read clearly as an outline
/// and as accent text against the app's dark-by-default background.
const Color kRalphOrange = Color(0xFFFB8C00);

/// Build a Ralph-orange-seeded copy of [base] for the chat subtree.
///
/// Seeds a `ColorScheme` from [kRalphOrange] preserving the current brightness
/// (the app is dark-by-default), then forces the `outline` role explicitly so
/// the composer's `OutlineInputBorder` and any `BorderSide`-less outlines render
/// a clear orange rather than a muted tonal-palette tone. Accent text that uses
/// `scheme.primary` turns orange for free (PRD §12.4 B-T2).
ThemeData ralphChatTheme(ThemeData base) {
  final scheme = ColorScheme.fromSeed(
    seedColor: kRalphOrange,
    brightness: base.brightness,
  ).copyWith(
    outline: kRalphOrange,
    outlineVariant: kRalphOrange,
  );
  return base.copyWith(colorScheme: scheme);
}
