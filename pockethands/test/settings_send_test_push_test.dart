// Widget tests for the Settings → "Send test notification" button
// (Phase 8 tracker line: "Add a 'Send test notification' button in
// Flutter app settings calling POST /api/v1/push/device-tokens/test for
// one-tap end-to-end verification").
//
// The button lives in the Diagnostics section of [SettingsHubScreen] as
// `_SendTestPushRow` (key `settings-send-test-push`). These tests prove:
//   1. The row is present + tappable.
//   2. Tapping invokes [PushNotificationService.sendTestNotification].
//   3. The decoded [PushTestResult] is surfaced as the right SnackBar
//      message across the happy / disabled / no-devices / failure paths.
//
// The push service is faked via [pushNotificationServiceProvider] (no
// Firebase SDK, no network); the auth controller is overridden so its
// async build never touches secure storage on the host.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/auth_controller.dart';
import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';
import 'package:pockethands/services/push_notification_service.dart';

/// Records the call + returns a configurable [PushTestResult]. Subclasses
/// the visible-for-testing stub so we only override the one method.
class _FakeTestPushService extends StubPushNotificationService {
  _FakeTestPushService(this.result);

  final PushTestResult result;
  int calls = 0;
  String? lastJwt;

  @override
  Future<PushTestResult> sendTestNotification({
    required Dio dio,
    required String? jwt,
  }) async {
    calls++;
    lastJwt = jwt;
    return result;
  }
}

/// Resolves to a signed-in account so the row reads a non-null JWT,
/// without running the real bootstrap (which would hit secure storage).
class _FakeAuthController extends AuthController {
  @override
  Future<Account?> build() async =>
      const Account(userId: 'github:7', jwt: 'jwt-test', login: 'octocat');
}

Future<void> _pumpHub(
  WidgetTester tester,
  _FakeTestPushService push,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        pushNotificationServiceProvider.overrideWithValue(push),
        authControllerProvider.overrideWith(_FakeAuthController.new),
      ],
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            // Pre-warm the auth controller so its async build resolves to
            // a signed-in account before the row reads `.value` on tap
            // (a freshly-read AsyncNotifier is in `loading` with a null
            // value until its build() future completes).
            ref.watch(authControllerProvider);
            return const SettingsHubScreen();
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapRow(WidgetTester tester) async {
  final row = find.byKey(const ValueKey('settings-send-test-push'));
  expect(row, findsOneWidget);
  await tester.ensureVisible(row);
  await tester.tap(row);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('row is present in the settings hub', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(ok: true, sent: 1, fcmEnabled: true),
    );
    await _pumpHub(tester, push);
    expect(
      find.byKey(const ValueKey('settings-send-test-push')),
      findsOneWidget,
    );
    expect(find.text('Send test notification'), findsOneWidget);
  });

  testWidgets('tapping calls the service with the active JWT and reports '
      'the device count', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(ok: true, sent: 2, fcmEnabled: true),
    );
    await _pumpHub(tester, push);
    await _tapRow(tester);

    expect(push.calls, 1);
    expect(push.lastJwt, 'jwt-test');
    expect(find.text('Test push sent to 2 devices.'), findsOneWidget);
  });

  testWidgets('singular device count uses "device"', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(ok: true, sent: 1, fcmEnabled: true),
    );
    await _pumpHub(tester, push);
    await _tapRow(tester);
    expect(find.text('Test push sent to 1 device.'), findsOneWidget);
  });

  testWidgets('fcm-disabled server reports "not configured"', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(ok: true, sent: 0, fcmEnabled: false),
    );
    await _pumpHub(tester, push);
    await _tapRow(tester);
    expect(
      find.text('Push is not configured on the server yet.'),
      findsOneWidget,
    );
  });

  testWidgets('enabled-but-no-devices reports "no devices"', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(ok: true, sent: 0, fcmEnabled: true),
    );
    await _pumpHub(tester, push);
    await _tapRow(tester);
    expect(
      find.text('No devices registered for this account yet.'),
      findsOneWidget,
    );
  });

  testWidgets('a failed call surfaces the error message', (tester) async {
    final push = _FakeTestPushService(
      const PushTestResult(
        ok: false,
        sent: 0,
        fcmEnabled: false,
        message: 'Could not reach the server.',
      ),
    );
    await _pumpHub(tester, push);
    await _tapRow(tester);
    expect(find.text('Could not reach the server.'), findsOneWidget);
  });
}
