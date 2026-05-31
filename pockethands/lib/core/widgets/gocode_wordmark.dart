// Global GoCode brand wordmark — the SINGLE source of truth for the
// "GoCode" logo lockup used in chrome (app bars, onboarding header, etc.).
//
// Why this exists: the brand mark used to be hard-coded as `Text('GoCode')`
// in several places. When the brand was refreshed (PocketHands → GoCode, the
// `> GoCode|` terminal lockup), every one of those call-sites would have to be
// hunted down and changed. Instead, render the real wordmark image here, once,
// behind a tiny widget. To swap the logo in the future, change [_assetPath]
// (and/or the asset file) in THIS file only — every screen updates.
//
// The asset is a transparent PNG of the `> GoCode|` lockup ("Go" mint, "Code"
// off-white, prompt chevron + glowing cursor), trimmed to its content bounds.
// It reads on the app's dark chrome. A PNG (not the SVG master) is used on
// purpose: the SVG wordmark sets type in "Inter Display", which `flutter_svg`
// cannot render without bundling that font, so it would fall back to the wrong
// glyphs. The rasterised lockup is guaranteed pixel-accurate everywhere.

import 'package:flutter/material.dart';

class GoCodeWordmark extends StatelessWidget {
  const GoCodeWordmark({super.key, this.height = 26, this.semanticLabel = 'GoCode'});

  /// Rendered height in logical pixels. Width scales to preserve the
  /// lockup's ~3.86:1 aspect ratio. 26 suits a Material AppBar title row.
  final double height;

  /// Accessibility label announced by screen readers (the brand name).
  final String semanticLabel;

  /// The one place to change if the brand logo is ever replaced.
  static const String _assetPath = 'assets/brand/gocode_wordmark.png';

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      _assetPath,
      height: height,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      semanticLabel: semanticLabel,
      // If the asset ever fails to load, fall back to the brand name as text
      // so chrome never renders an empty/broken slot.
      errorBuilder: (context, error, stack) => Text(
        semanticLabel,
        style: Theme.of(context).textTheme.titleLarge,
      ),
    );
  }
}
