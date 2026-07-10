// T6 — `InstallHubIcon` renders the S2 launcher/favicon icon with disk cache
// (via `Image.network`'s built-in ImageCache) and a graceful monogram
// fallback (Install Hub PRD §4 row layout / C3). These widget tests run
// offline (flutter_test has no network), so every case exercises the
// monogram path — either directly (no icon token / no server) or via the
// `errorBuilder` fallback after a real network attempt fails.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/server/server_config.dart';
import 'package:pockethands/features/install_hub/install_hub_icon.dart';

Future<void> _pumpIcon(
  WidgetTester tester, {
  required String name,
  String? iconToken,
  String baseUrl = 'https://example.test',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        serverConfigProvider.overrideWith(
          () => _FixedServerConfigController(baseUrl),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: InstallHubIcon(
            repoFullName: 'owner/repo',
            name: name,
            moduleDir: 'app',
            flavourKey: 'prod',
            iconToken: iconToken,
          ),
        ),
      ),
    ),
  );
}

class _FixedServerConfigController extends ServerConfigController {
  _FixedServerConfigController(this._baseUrl);
  final String _baseUrl;

  @override
  ServerConfig build() => ServerConfig(baseUrl: _baseUrl);
}

void main() {
  testWidgets('no iconToken renders the monogram directly, no network image',
      (tester) async {
    await _pumpIcon(tester, name: 'MyApp', iconToken: null);
    await tester.pump();

    expect(find.byKey(const Key('install-hub-icon-monogram')), findsOneWidget);
    expect(find.byKey(const Key('install-hub-icon-image')), findsNothing);
    expect(find.text('M'), findsOneWidget);
  });

  testWidgets('no server configured renders the monogram directly',
      (tester) async {
    await _pumpIcon(tester, name: 'MyApp', iconToken: 'abc123', baseUrl: '');
    await tester.pump();

    expect(find.byKey(const Key('install-hub-icon-monogram')), findsOneWidget);
    expect(find.byKey(const Key('install-hub-icon-image')), findsNothing);
  });

  testWidgets(
      'iconToken + server present attempts the network image and falls back '
      'to the monogram on load failure (offline test env)', (tester) async {
    await _pumpIcon(tester, name: 'ZebraApp', iconToken: 'abc123');
    // Give the network attempt a few pump cycles to fail (offline in tests).
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    // Eventually the errorBuilder swaps in the monogram.
    expect(find.byKey(const Key('install-hub-icon-monogram')), findsOneWidget);
    expect(find.text('Z'), findsOneWidget);
  });

  testWidgets('monogram initial is the first alphanumeric character',
      (tester) async {
    await _pumpIcon(tester, name: '  #42lounge', iconToken: null);
    await tester.pump();

    expect(find.text('4'), findsOneWidget);
  });
}
