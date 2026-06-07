// T-W8 — the Add-to-Home-Screen coach + favicon preview (GoCode Web App
// Build→Host→Install Sub-PRD §3.6.1). Locks the coach's contract: it previews
// the site favicon (degrading to a deterministic initial badge), states the
// platform-correct A2HS steps, and the Open button routes through the injected
// `webSiteOpenerProvider`. No live server/device — the opener is faked.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_opener.dart';

Widget _host({
  TargetPlatform platform = TargetPlatform.android,
  String? iconUrl,
  List<String>? opened,
}) {
  return ProviderScope(
    overrides: [
      webSiteOpenerProvider.overrideWithValue((ctx, url) async {
        opened?.add(url);
        return true;
      }),
    ],
    child: MaterialApp(
      theme: ThemeData(platform: platform),
      home: Consumer(
        builder: (context, ref, _) => Scaffold(
          body: Builder(
            builder: (btnCtx) => ElevatedButton(
              onPressed: () => showAddToHomeScreenCoach(
                btnCtx, ref,
                url: 'https://mysite.jeltechsolutions.com',
                appName: 'My Cool App',
                iconUrl: iconUrl,
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ),
  );
}

// The coach is a bottom sheet; give the test surface room so its Open button
// isn't laid out below the default 800×600 viewport and stays hit-testable.
void _bigSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  group('generatedIconUrlFor', () {
    test('appends the generated icon route, trimming trailing slashes', () {
      expect(
        generatedIconUrlFor('https://x.jeltechsolutions.com/'),
        'https://x.jeltechsolutions.com/_pwa/icon.svg',
      );
      expect(
        generatedIconUrlFor('https://x.jeltechsolutions.com'),
        'https://x.jeltechsolutions.com/_pwa/icon.svg',
      );
    });
  });

  group('showAddToHomeScreenCoach', () {
    testWidgets('default preview is the deterministic initial badge + Android '
        'install steps', (tester) async {
      _bigSurface(tester);
      await tester.pumpWidget(_host());
      await tester.tap(find.text('go'));
      await tester.pump();

      expect(find.byKey(const ValueKey('web-a2hs-coach')), findsOneWidget);
      // No iconUrl → the favicon badge (mirrors the server's generated icon).
      expect(find.byKey(const ValueKey('web-a2hs-favicon-fallback')),
          findsOneWidget);
      expect(find.text('M'), findsOneWidget); // initial of "My Cool App"
      expect(find.text('Your My Cool App is live'), findsOneWidget);
      expect(find.textContaining('Chrome'), findsOneWidget);
      expect(find.text('Open & Install'), findsOneWidget);
    });

    testWidgets('explicit favicon URL renders the network preview', (tester) async {
      _bigSurface(tester);
      // A raster URL takes the Image.network path; in the test HTTP-400 env it
      // falls back to the badge, but the preview wrapper is present.
      await tester.pumpWidget(_host(iconUrl: 'https://x/apple-touch-icon.png'));
      await tester.tap(find.text('go'));
      await tester.pump();
      expect(find.byKey(const ValueKey('web-a2hs-favicon-preview')),
          findsOneWidget);
    });

    testWidgets('iOS shows the Safari Share steps + label', (tester) async {
      _bigSurface(tester);
      await tester.pumpWidget(_host(platform: TargetPlatform.iOS));
      await tester.tap(find.text('go'));
      await tester.pump();

      expect(find.textContaining('tap Share'), findsOneWidget);
      expect(find.text('Open in Safari'), findsOneWidget);
    });

    testWidgets('Open button invokes the opener with the site url',
        (tester) async {
      _bigSurface(tester);
      final opened = <String>[];
      await tester.pumpWidget(_host(opened: opened));
      await tester.tap(find.text('go'));
      await tester.pump(); // start the sheet entrance
      await tester.pump(const Duration(milliseconds: 400)); // finish it
      await tester.tap(find.byKey(const ValueKey('web-a2hs-open-button')));
      await tester.pump();

      expect(opened, ['https://mysite.jeltechsolutions.com']);
    });
  });
}
