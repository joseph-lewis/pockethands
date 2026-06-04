// Widget tests for the GOCODE_NOTIFY_ENHANCEMENT T-A6 hub promotion.
//
// T-A6 promotes Notify to a core brand feature: the old "Notifications"
// _Section is renamed "GoCode Notify" and moved to the TOP of the hub (above
// "Profile & Account"), with a new first-class "GoCode Notify" settings row as
// its first entry (→ NotifySettingsScreen).
//
// These tests assert the rename, the promoted ordering, and the presence of
// the new settings row. The hub's build() only reads Theme.of(context) and
// pushes routes on tap (never during build), so a bare ProviderScope +
// MaterialApp harness with the admin probe pinned off is enough — same
// rationale as settings_hub_screen_test.dart.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_admin_service.dart';
import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';

Future<void> _pumpHub(WidgetTester tester) async {
  // A tall, NARROW (< 768dp) viewport → the single-column layout, so the
  // promoted "GoCode Notify" section and "Profile & Account" beneath it both
  // render near the top in document order. This makes the vertical-ordering
  // assertion meaningful (the two-column layout puts each section at the top
  // of its own column, which would defeat a dy comparison).
  tester.view.physicalSize = const Size(412, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAdminProbeProvider.overrideWith((ref) async => false),
      ],
      child: const MaterialApp(home: SettingsHubScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('SettingsHub GoCode Notify promotion (T-A6)', () {
    testWidgets('renames the section to "GoCode Notify" (old label gone)',
        (tester) async {
      await _pumpHub(tester);

      // Section header is uppercased by _SectionHeader.
      expect(find.text('GOCODE NOTIFY'), findsOneWidget);
      // The old "Notifications" section header must be gone.
      expect(find.text('NOTIFICATIONS'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'consolidates to a single "GoCode Notify" row (T15) — the old '
        'standalone device rows are gone', (tester) async {
      await _pumpHub(tester);

      // The single consolidated settings-surface row. Its subtitle now reflects
      // that the one screen also hosts connected-device management.
      expect(
        find.text(
            'Auto-push, quiet hours, what gets notified & connected devices'),
        findsOneWidget,
      );
      // T15: the former separate "Connect a device" + "Connected devices" hub
      // rows are removed — NotifySettingsScreen already hosts both (its
      // "Connect another machine" entry + "Connected machines" group).
      expect(find.text('Connect a device'), findsNothing);
      expect(find.text('Connected devices'), findsNothing);
    });

    testWidgets('promotes GoCode Notify above Profile & Account',
        (tester) async {
      await _pumpHub(tester);

      final notifyHeader = tester.getTopLeft(find.text('GOCODE NOTIFY')).dy;
      final profileHeader =
          tester.getTopLeft(find.text('PROFILE & ACCOUNT')).dy;
      expect(
        notifyHeader,
        lessThan(profileHeader),
        reason: 'GoCode Notify must sit above Profile & Account (T-A6 §5.1)',
      );
    });
  });
}
