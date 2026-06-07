// Tests for T-N1 (Notification Differentiation PRD §3.1): the CLIENT renders
// the `project` (and optional `chat`/PRD-title) context in the notification
// body, and folds `project` into the title for per-turn (non-Autopilot) pings.
//
//   A) decorateNotificationBody — the tested body helper:
//      project present → prefixed; absent → raw body unchanged (graceful);
//      project + chat → "<project> › <chat> · <body>"; chat only; body absent →
//      context only; long names truncate.
//   B) decorateNotificationTitle — project folded after the source label for a
//      per-turn ping ("✅ Cursor · openhandapp — Agent finished"); NOT folded
//      for an Autopilot loop ping (project rides the body instead); truncation.
//   C) decodeRemoteMessage — end-to-end: a `project` (+ optional `chat`) in the
//      FCM data surfaces in the decoded body for EVERY source
//      (cursor / claude / gocode / ralph); absent project leaves the body raw.
//
// Mirrors the harness idiom of `push_notification_loop_decoder_test.dart`.

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/firebase_push_notification_service.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  // ----------------------------------------------------------------------
  // A) decorateNotificationBody
  // ----------------------------------------------------------------------
  group('decorateNotificationBody', () {
    test('project present → prefixed onto the body', () {
      expect(
        decorateNotificationBody(
          rawBody: 'Your coding run finished — tap to review.',
          project: 'openhandapp',
        ),
        equals('openhandapp · Your coding run finished — tap to review.'),
      );
    });

    test('project absent → raw body unchanged (graceful)', () {
      expect(
        decorateNotificationBody(rawBody: 'plain body', project: null),
        equals('plain body'),
      );
    });

    test('empty/whitespace project → raw body unchanged', () {
      expect(
        decorateNotificationBody(rawBody: 'plain body', project: '   '),
        equals('plain body'),
      );
    });

    test('project + chat → "<project> › <chat> · <body>"', () {
      expect(
        decorateNotificationBody(
          rawBody: 'Loop completed — tap to review.',
          project: 'OpenHandApp',
          chat: 'Notif Diff PRD',
        ),
        equals('OpenHandApp › Notif Diff PRD · Loop completed — tap to review.'),
      );
    });

    test('chat only (no project) → "<chat> · <body>"', () {
      expect(
        decorateNotificationBody(
          rawBody: 'body',
          project: null,
          chat: 'My Chat',
        ),
        equals('My Chat · body'),
      );
    });

    test('body absent → context alone (no trailing separator)', () {
      expect(
        decorateNotificationBody(rawBody: null, project: 'proj'),
        equals('proj'),
      );
      expect(
        decorateNotificationBody(rawBody: '   ', project: 'proj', chat: 'c'),
        equals('proj › c'),
      );
    });

    test('everything absent → null', () {
      expect(
        decorateNotificationBody(rawBody: null, project: null),
        isNull,
      );
    });

    test('long project name truncates with an ellipsis', () {
      final longName = 'a' * 80;
      final result = decorateNotificationBody(rawBody: 'b', project: longName);
      // Capped name + " · b". The name segment is exactly the cap length.
      final namePart = result!.split(' · ').first;
      expect(namePart.length, equals(kNotificationNameMaxLen));
      expect(namePart.endsWith('…'), isTrue);
    });

    test('name exactly at the cap is NOT truncated', () {
      final exact = 'x' * kNotificationNameMaxLen;
      expect(truncateNotificationName(exact), equals(exact));
      expect(truncateNotificationName(exact)!.contains('…'), isFalse);
    });
  });

  // ----------------------------------------------------------------------
  // B) decorateNotificationTitle — project folding
  // ----------------------------------------------------------------------
  group('decorateNotificationTitle project folding', () {
    test('per-turn (non-autopilot) ping folds project after the source label',
        () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Agent finished',
          kind: PushNotificationKind.finished,
          source: 'cursor',
          autopilot: false,
          project: 'openhandapp',
        ),
        equals('✅ Cursor · openhandapp — Agent finished'),
      );
    });

    test('autopilot loop ping drops the loop-tool brand + folds no project', () {
      // Project rides the body for loop pings; the title reads "Autopilot"
      // and NEVER exposes the loop tool's name (user preference 2026-06-07).
      expect(
        decorateNotificationTitle(
          rawTitle: 'Autopilot finished',
          kind: PushNotificationKind.loopCompleted,
          source: 'ralph',
          autopilot: true,
          project: 'openhandapp',
        ),
        equals('✅ Autopilot — finished'),
      );
    });

    test('absent project leaves the title unchanged (legacy)', () {
      expect(
        decorateNotificationTitle(
          rawTitle: 'Agent finished',
          kind: PushNotificationKind.finished,
          source: 'cursor',
          autopilot: false,
        ),
        equals('✅ Cursor — Agent finished'),
      );
    });

    test('long project name in the title truncates', () {
      final longName = 'p' * 80;
      final title = decorateNotificationTitle(
        rawTitle: 'done',
        kind: PushNotificationKind.finished,
        source: 'cursor',
        autopilot: false,
        project: longName,
      );
      expect(title, contains('…'));
      expect(title.contains('p' * 80), isFalse);
    });
  });

  // ----------------------------------------------------------------------
  // C) decodeRemoteMessage — project surfaces in the body for every source
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage renders project in the body', () {
    for (final source in const ['cursor', 'claude_code', 'gocode', 'ralph']) {
      test('source "$source" → project prefixed in body', () {
        final message = RemoteMessage(
          data: <String, dynamic>{
            'conversation_id': 'c1',
            'kind': 'finished',
            'body': 'Your coding run finished — tap to review.',
            'source': source,
            'project': 'openhandapp',
          },
        );
        final decoded = decodeRemoteMessage(message);
        expect(decoded, isNotNull);
        expect(
          decoded!.body,
          equals('openhandapp · Your coding run finished — tap to review.'),
        );
        expect(decoded.project, equals('openhandapp'));
      });
    }

    test('absent project → body unchanged (graceful)', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'c1',
          'kind': 'finished',
          'body': 'plain body',
          'source': 'cursor',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.body, equals('plain body'));
    });

    test('project + chat fold into the body for a loop completion', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_completed',
          'title': 'Autopilot finished',
          'body': 'Loop completed — tap to review.',
          'source': 'ralph',
          'autopilot': 'true',
          'project': 'OpenHandApp',
          'chat': 'Notif Diff PRD',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.autopilot, isTrue);
      expect(
        decoded.body,
        equals('OpenHandApp › Notif Diff PRD · Loop completed — tap to review.'),
      );
      // Loop title reads "Autopilot" (no "Ralph"); project is NOT in the title.
      expect(decoded.title, equals('✅ Autopilot — finished'));
    });
  });
}
