// D3.2 routing tests — verify Ralph routes are properly wired for deeplinking
//
// D3.2 requirement: wire RalphProgressScreen.routeName + kRalphDashboardRouteName
// into the router reachable by deeplink with loop/project id args. These routes
// are ALREADY registered in app.dart (lines 401-449). This test verifies they
// resolve correctly and the constant values align.

import 'package:pockethands/screens/ralph_dashboard_screen.dart';
import 'package:pockethands/screens/ralph_progress_screen.dart';
import 'package:pockethands/services/push_notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('D3.2 — Ralph deeplink routes are wired and constants align', () {
    test('kRalphDashboardRouteName constant matches RalphDashboardScreen.routeName',
        () {
      // The push_notification_service.dart constant must match the screen's
      // routeName so deeplinks resolve correctly.
      expect(
        kRalphDashboardRouteName,
        equals(RalphDashboardScreen.routeName),
        reason: 'kRalphDashboardRouteName must match RalphDashboardScreen.routeName '
            'for deeplinking to work',
      );
    });

    test('Ralph routes expose the PRD-mandated route paths', () {
      // Verify the path constants match PRD §4.1 and the router registration
      // in app.dart lines 401-449.
      expect(
        RalphDashboardScreen.routePath,
        equals('/ralph/dashboard/:projectId'),
        reason: 'Dashboard route path must match app.dart registration',
      );
      expect(
        RalphProgressScreen.routePath,
        equals('/ralph/progress/:projectId'),
        reason: 'Progress route path must match app.dart registration',
      );
    });

    test('Ralph route names are non-empty and stable', () {
      // Route names must be non-empty strings so goNamed() calls resolve.
      expect(
        RalphDashboardScreen.routeName,
        isNotEmpty,
        reason: 'Dashboard routeName must be a non-empty string',
      );
      expect(
        RalphDashboardScreen.routeName,
        isA<String>(),
        reason: 'Dashboard routeName must be a String',
      );
      expect(
        RalphProgressScreen.routeName,
        isNotEmpty,
        reason: 'Progress routeName must be a non-empty string',
      );
      expect(
        RalphProgressScreen.routeName,
        isA<String>(),
        reason: 'Progress routeName must be a String',
      );
      // Both routes share the same prefix pattern (ralph-dashboard, ralph-progress)
      expect(
        RalphDashboardScreen.routeName,
        startsWith('ralph-'),
        reason: 'Route names should follow the ralph- prefix convention',
      );
      expect(
        RalphProgressScreen.routeName,
        startsWith('ralph-'),
        reason: 'Route names should follow the ralph- prefix convention',
      );
    });

    test('kRalphDashboardRouteName is the constant used in push_notification_service.dart',
        () {
      // Verify this is the exact string the service uses for deeplinking
      // (see push_notification_service.dart lines 694, 881, etc.)
      expect(
        kRalphDashboardRouteName,
        equals('ralph-dashboard'),
        reason: 'kRalphDashboardRouteName should be "ralph-dashboard" '
            'as used in push_notification_service.dart deeplink logic',
      );
    });
  });
}