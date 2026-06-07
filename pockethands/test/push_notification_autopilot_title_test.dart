// Tests for T-N2 (Notification Differentiation PRD §3.2 / §3.5): the CLIENT
// renders an Autopilot LOOP ping with a distinct, brand-free title.
//
// Explicit user preference (2026-06-07, recorded in .ralph/guardrails.md):
// a loop notification must read "Autopilot" and must NOT expose the loop
// tool's name ("Ralph" / "Homer"). The final copy is:
//   loop completed → "✅ Autopilot — finished"
//   loop halted    → "⚠️ Autopilot — has a question"
//
// This asserts the EXACT decorated string for each loop kind, end-to-end via
// both decorateNotificationTitle (the tested helper) and decodeRemoteMessage
// (a real FCM data payload). It also covers the redundant-"Autopilot"
// collapse and the homer source (also brand-dropped).
//
// Mirrors the harness idiom of push_notification_project_render_test.dart.

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/firebase_push_notification_service.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  // ----------------------------------------------------------------------
  // A) decorateNotificationTitle — exact Autopilot copy per loop kind
  // ----------------------------------------------------------------------
  group('decorateNotificationTitle Autopilot loop copy', () {
    test('loop_completed → "✅ Autopilot — finished" (no "Ralph")', () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot finished',
          kind: PushNotificationKind.loopCompleted,
          source: 'ralph',
          autopilot: true,
        ),
        equals('✅ Autopilot — finished'),
      );
    });

    test('loop_halted → "⚠️ Autopilot — has a question" (no "Ralph")', () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot has a question',
          kind: PushNotificationKind.loopHalted,
          source: 'ralph',
          autopilot: true,
        ),
        equals('⚠️ Autopilot — has a question'),
      );
    });

    test('homer source is ALSO brand-dropped on a loop ping', () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot finished',
          kind: PushNotificationKind.loopCompleted,
          source: 'homer',
          autopilot: true,
        ),
        equals('✅ Autopilot — finished'),
      );
    });

    test('raw copy WITHOUT a leading "Autopilot" still reads cleanly', () {
      // The server/loop may send already-stripped copy ("finished"); the
      // badge supplies "Autopilot" so the result is identical.
      expect(
        decorateNotificationTitle(
          rawTitle: 'finished',
          kind: PushNotificationKind.loopCompleted,
          source: 'ralph',
          autopilot: true,
        ),
        equals('✅ Autopilot — finished'),
      );
    });

    test('raw copy of ONLY "Autopilot" collapses to the badge alone', () {
      // Nothing to suffix once the redundant token is stripped.
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot',
          kind: PushNotificationKind.loopCompleted,
          source: 'ralph',
          autopilot: true,
        ),
        equals('✅ Autopilot'),
      );
    });

    test('project is NOT folded into a loop title (rides the body)', () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot finished',
          kind: PushNotificationKind.loopCompleted,
          source: 'ralph',
          autopilot: true,
          project: 'OpenHandApp',
        ),
        equals('✅ Autopilot — finished'),
      );
    });
  });

  // ----------------------------------------------------------------------
  // B) decodeRemoteMessage — exact title end-to-end from FCM data
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage Autopilot loop title', () {
    PushNotification decodeLoop(String kind, String title) {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-1',
          'kind': kind,
          'title': title,
          'body': 'Loop event — tap to review.',
          'source': 'ralph',
          'autopilot': 'true',
          'project': 'OpenHandApp',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      return decoded!;
    }

    test('loop_completed → "✅ Autopilot — finished"', () {
      final decoded = decodeLoop('loop_completed', 'Autopilot finished');
      expect(decoded.autopilot, isTrue);
      expect(decoded.title, equals('✅ Autopilot — finished'));
    });

    test('loop_halted → "⚠️ Autopilot — has a question"', () {
      final decoded = decodeLoop('loop_halted', 'Autopilot has a question');
      expect(decoded.autopilot, isTrue);
      expect(decoded.title, equals('⚠️ Autopilot — has a question'));
    });
  });
}
