// Tests for the reusable [ProviderLogo] brand-logo widget (T-3b).
//
// Verifies that the well-known providers render the bundled brand SVGs
// (and respect the tint contract), while an unknown provider degrades to a
// generic Material glyph rather than a blank slot.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/widgets/provider_logo.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget child) {
    return tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Center(child: child))),
    );
  }

  group('ProviderLogo', () {
    testWidgets('github renders an SvgPicture and applies the tint',
        (tester) async {
      await pump(
        tester,
        const ProviderLogo(kind: 'github', color: Color(0xFFFFFFFF)),
      );

      final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(svg.colorFilter, isNotNull,
          reason: 'a tint was supplied, so a color filter must be applied');
      expect(find.byIcon(Icons.help_outline), findsNothing);
    });

    testWidgets('gitlab renders an SvgPicture with no tint (keeps brand colors)',
        (tester) async {
      await pump(tester, const ProviderLogo(kind: 'gitlab'));

      final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(svg.colorFilter, isNull,
          reason: 'the multi-color tanuki must keep its own colors');
      expect(find.byIcon(Icons.help_outline), findsNothing);
    });

    testWidgets('unknown provider falls back to a generic glyph',
        (tester) async {
      await pump(tester, const ProviderLogo(kind: 'bitbucket'));

      expect(find.byType(SvgPicture), findsNothing);
      expect(find.byIcon(Icons.help_outline), findsOneWidget);
    });

    testWidgets('respects the requested size', (tester) async {
      await pump(tester, const ProviderLogo(kind: 'github', size: 40));

      final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(svg.width, 40);
      expect(svg.height, 40);
    });
  });
}
