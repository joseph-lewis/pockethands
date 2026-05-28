// Golden tests for SettingsHubScreen (POCKETHANDS_NAV_OVERHAUL §4 T-NV-H4).
//
// Covers AC-9 ("renders correctly on narrow (360dp), normal (412dp), and wide
// (768dp) widths. Golden tests cover all three") across BOTH brightnesses =
// light + dark × 360/412/768 = 6 goldens, checked into
// `test/goldens/settings_hub/` per the tracker line.
//
// `golden_toolkit` is NOT a dependency (verified via pubspec — see iter-010
// journal), so the tracker line directs us to Flutter's built-in
// `matchesGoldenFile`. The PNGs live two-and-a-bit dirs up at
// `test/goldens/settings_hub/`; from this file's directory
// (test/features/settings/settings_hub/) that is `../../../goldens/...`.
//
// The screen is a ConsumerWidget whose build() only reads Theme.of(context)
// and pushes routes on tap — never during build — so a bare ProviderScope +
// MaterialApp harness with no GoRouter/provider overrides is sufficient (same
// rationale as settings_hub_screen_test.dart). The theme mirrors the app's
// real one (app.dart: deepPurple seed, Material 3) so the goldens reflect what
// ships, including the two-column tablet layout that activates at >= 768dp.
//
// Regenerate after an intentional visual change with:
//   flutter test --update-goldens \
//     test/features/settings/settings_hub/settings_hub_golden_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_admin_service.dart';
import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';

/// The app's light theme (mirrors app.dart so goldens reflect production).
ThemeData _lightTheme() => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
    );

/// The app's dark theme (mirrors app.dart).
ThemeData _darkTheme() => ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.deepPurple,
        brightness: Brightness.dark,
      ),
    );

/// Pumps the hub at a fixed logical viewport (devicePixelRatio 1.0 so logical
/// px == physical px == golden px) under [theme], then settles.
Future<void> _pumpHub(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      // The "Server resources (admin)" tile is admin-gated (T-RC-5). Pin the
      // probe to the non-admin default so the goldens are deterministic and
      // never touch the network; they depict the hub the typical user sees.
      overrides: [
        isAdminProbeProvider.overrideWith((ref) async => false),
      ],
      child: MaterialApp(
        theme: theme,
        home: const SettingsHubScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('SettingsHubScreen goldens (T-NV-H4 / AC-9)', () {
    // Each (brightness, width) pair → one PNG in test/goldens/settings_hub/.
    final widths = <String, double>{
      '360': 360, // Android narrow — single column
      '412': 412, // Pixel-class normal — single column
      '768': 768, // tablet — two-column layout
    };

    for (final entry in widths.entries) {
      final label = entry.key;
      final width = entry.value;
      // Tall enough that the hub lays out without artificial clipping; the
      // 768 case is taller to give the two-column layout room.
      final height = width >= 768 ? 1024.0 : 900.0;

      testWidgets('light @ ${label}dp', (tester) async {
        await _pumpHub(
          tester,
          size: Size(width, height),
          theme: _lightTheme(),
        );
        await expectLater(
          find.byType(SettingsHubScreen),
          matchesGoldenFile(
            '../../../goldens/settings_hub/settings_hub_light_$label.png',
          ),
        );
      });

      testWidgets('dark @ ${label}dp', (tester) async {
        await _pumpHub(
          tester,
          size: Size(width, height),
          theme: _darkTheme(),
        );
        await expectLater(
          find.byType(SettingsHubScreen),
          matchesGoldenFile(
            '../../../goldens/settings_hub/settings_hub_dark_$label.png',
          ),
        );
      });
    }
  });
}
