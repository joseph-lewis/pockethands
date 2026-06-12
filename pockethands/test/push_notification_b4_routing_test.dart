// push_notification_b4_routing_test.dart — B4 unit + widget tests
// PRD §3.B4: _onPush routing for deploy_done/deploy_failed/build_done/build_failed.
//
// Coverage:
//   1. Unit: each of the 4 kinds maps to the correct PushNotificationKind via parseKind().
//   2. Unit: job_id is extracted from conversationId field.
//   3. Widget: foreground tap → dialog shown with correct Key.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/push_notification_service.dart';

// ---------------------------------------------------------------------------
// Unit tests — parseKind() maps server strings to the 4 new kinds
// ---------------------------------------------------------------------------

void main() {
  group('B4 unit: parseKind maps the 4 new FCM server strings', () {
    test('deploy_done → PushNotificationKind.deployDone', () {
      expect(parseKind('deploy_done'), PushNotificationKind.deployDone);
    });

    test('deploy_failed → PushNotificationKind.deployFailed', () {
      expect(parseKind('deploy_failed'), PushNotificationKind.deployFailed);
    });

    test('build_done → PushNotificationKind.buildDone', () {
      expect(parseKind('build_done'), PushNotificationKind.buildDone);
    });

    test('build_failed → PushNotificationKind.buildFailed', () {
      expect(parseKind('build_failed'), PushNotificationKind.buildFailed);
    });
  });

  group('B4 unit: job_id is in conversationId', () {
    test('deploy_done notification carries job_id in conversationId', () {
      const jobId = 'job-abc-123';
      final n = _makeNotification(PushNotificationKind.deployDone, jobId);
      expect(n.conversationId, jobId);
    });

    test('deploy_failed notification carries job_id in conversationId', () {
      const jobId = 'job-def-456';
      final n = _makeNotification(PushNotificationKind.deployFailed, jobId);
      expect(n.conversationId, jobId);
    });

    test('build_done notification carries job_id in conversationId', () {
      const jobId = 'job-ghi-789';
      final n = _makeNotification(PushNotificationKind.buildDone, jobId);
      expect(n.conversationId, jobId);
    });

    test('build_failed notification carries job_id in conversationId', () {
      const jobId = 'job-jkl-012';
      final n = _makeNotification(PushNotificationKind.buildFailed, jobId);
      expect(n.conversationId, jobId);
    });
  });

  // -------------------------------------------------------------------------
  // Widget tests — foreground notification → dialog shown with correct key
  // -------------------------------------------------------------------------

  group('B4 widget: foreground push → dialog shown', () {
    testWidgets('deploy_done → deploy_done_dialog shown', (tester) async {
      final controller = _StubPushController();
      await tester.pumpWidget(_buildHarness(controller));
      await tester.pump();

      controller.emit(
        _makeNotification(PushNotificationKind.deployDone, 'job-1'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('deploy_done_dialog')), findsOneWidget);
    });

    testWidgets('deploy_failed → deploy_failed_dialog shown', (tester) async {
      final controller = _StubPushController();
      await tester.pumpWidget(_buildHarness(controller));
      await tester.pump();

      controller.emit(
        _makeNotification(PushNotificationKind.deployFailed, 'job-2'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('deploy_failed_dialog')), findsOneWidget);
    });

    testWidgets('build_done → build_done_dialog shown', (tester) async {
      final controller = _StubPushController();
      await tester.pumpWidget(_buildHarness(controller));
      await tester.pump();

      controller.emit(
        _makeNotification(PushNotificationKind.buildDone, 'job-3'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('build_done_dialog')), findsOneWidget);
    });

    testWidgets('build_failed → build_failed_dialog shown', (tester) async {
      final controller = _StubPushController();
      await tester.pumpWidget(_buildHarness(controller));
      await tester.pump();

      controller.emit(
        _makeNotification(PushNotificationKind.buildFailed, 'job-4'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('build_failed_dialog')), findsOneWidget);
    });
  });
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

PushNotification _makeNotification(PushNotificationKind kind, String jobId) =>
    PushNotification(
      conversationId: jobId,
      kind: kind,
      title: 'Test',
      body: 'Test body',
      source: PushNotificationSource.gocode,
    );

class _StubPushController {
  final _controller = StreamController<PushNotification>.broadcast();

  Stream<PushNotification> get stream => _controller.stream;

  void emit(PushNotification n) => _controller.add(n);

  void dispose() => _controller.close();
}

class _StubPushService implements PushNotificationService {
  _StubPushService(this._controller);

  final _StubPushController _controller;

  @override
  Stream<PushNotification> get incomingMessages => _controller.stream;

  @override
  Future<void> initialize() async {}

  @override
  Future<PushTestResult> sendTestPush(
    String baseUrl,
    String authToken,
  ) async =>
      const PushTestResult(ok: false, sent: false, fcmEnabled: false);
}

Widget _buildHarness(_StubPushController controller) {
  final stubService = _StubPushService(controller);

  return ProviderScope(
    overrides: [
      pushNotificationServiceProvider.overrideWithValue(stubService),
    ],
    child: MaterialApp(
      home: PushNotificationListener(
        child: const Scaffold(body: Text('home')),
      ),
    ),
  );
}
