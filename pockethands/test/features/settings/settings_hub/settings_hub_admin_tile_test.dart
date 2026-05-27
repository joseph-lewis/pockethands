// Widget tests for the admin-gated "Server resources (admin)" tile in the
// Settings hub — POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED §AC-8 (T-RC-5).
//
// The repurposed McpCatalogScreen is an operational, admin-only view, so its
// hub tile is rendered only when [isAdminProbeProvider] resolves to `true`.
// These tests override that provider directly (no network) and assert the
// tile shows for an admin and is absent for a non-admin.
//
// A wide (>= 768dp) viewport is used so the hub builds in its two-column
// layout — Columns build every row eagerly, so `find.text` is reliable for
// both the present and absent cases without scrolling.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_admin_service.dart';
import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';

Future<void> _pumpHub(WidgetTester tester, {required bool isAdmin}) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAdminProbeProvider.overrideWith((ref) async => isAdmin),
      ],
      child: const MaterialApp(home: SettingsHubScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Settings hub — Server resources (admin) tile (T-RC-5)', () {
    testWidgets('is visible when isAdminProbeProvider resolves to true',
        (tester) async {
      await _pumpHub(tester, isAdmin: true);

      expect(find.text('Server resources (admin)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('is hidden when isAdminProbeProvider resolves to false',
        (tester) async {
      await _pumpHub(tester, isAdmin: false);

      expect(find.text('Server resources (admin)'), findsNothing);
      // The old user-facing "MCP Catalog" label is gone for everyone now.
      expect(find.text('MCP Catalog'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
