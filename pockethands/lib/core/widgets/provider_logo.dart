// Reusable brand-logo widget for the well-known Git providers (T-3b).
//
// Renders the real GitHub / GitLab brand marks (bundled SVGs under
// `assets/brand/`) instead of generic Material glyphs. Built once here so
// the SAME logos are reused by Linked Providers (T-3b), the onboarding
// sign-in buttons (T-5), and the Projects provider filter chips (T-6).
//
//  - GitHub: the official Octocat `github-mark` (monochrome single path).
//    It carries no intrinsic brand color worth preserving, so callers pass
//    a [color] and it tints to the current scheme — readable on a dark or
//    light avatar background alike.
//  - GitLab: the official multi-color "tanuki". Its brand colors ARE the
//    identity, so callers leave [color] null and the SVG renders as-is.
//  - Any other / unknown `kind`: falls back to a generic Material glyph so
//    a future server-advertised provider never renders a blank slot.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

class ProviderLogo extends StatelessWidget {
  const ProviderLogo({
    super.key,
    required this.kind,
    this.size = 20,
    this.color,
  });

  /// Canonical provider key — `'github'`, `'gitlab'`, or anything else
  /// (which degrades to the generic fallback glyph).
  final String kind;

  /// Rendered width/height in logical pixels. The logos are square.
  final double size;

  /// Optional tint. When non-null it is applied as a `srcIn` color filter
  /// over the whole mark — use this for the monochrome GitHub logo so it
  /// reads on any background. Leave null for GitLab so the multi-color
  /// tanuki keeps its brand colors. Also used as the fallback glyph color.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final asset = _assetFor(kind);
    if (asset == null) {
      return Icon(Icons.help_outline, size: size, color: color);
    }
    return SvgPicture.asset(
      asset,
      width: size,
      height: size,
      colorFilter:
          color == null ? null : ColorFilter.mode(color!, BlendMode.srcIn),
      semanticsLabel: '$_displayName logo',
    );
  }

  static String? _assetFor(String kind) {
    switch (kind) {
      case 'github':
        return 'assets/brand/github.svg';
      case 'gitlab':
        return 'assets/brand/gitlab.svg';
      default:
        return null;
    }
  }

  String get _displayName {
    switch (kind) {
      case 'github':
        return 'GitHub';
      case 'gitlab':
        return 'GitLab';
      default:
        return 'Provider';
    }
  }
}
