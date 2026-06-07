// Unit tests for the foreground-banner payload codec. The presenter
// itself imports `flutter_local_notifications` (plugin-bound), so we only
// test the top-level `encodeForegroundPayload` / `decodeForegroundPayload`
// round-trip + the platform-support guard, which are Firebase/plugin-free.

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/foreground_push_presenter.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  group('encode/decode foreground payload round-trip', () {
    test('preserves all fields for a GoCode chat push', () {
      const push = PushNotification(
        conversationId: 'abc-123',
        kind: PushNotificationKind.finished,
        title: '✅ GoCode — Agent finished',
        body: '5 files changed.',
        source: 'gocode',
        project: 'joseph-lewis/gocode-sync',
        autopilot: false,
      );
      final decoded = decodeForegroundPayload(encodeForegroundPayload(push));
      expect(decoded, isNotNull);
      expect(decoded!.conversationId, 'abc-123');
      expect(decoded.kind, PushNotificationKind.finished);
      expect(decoded.title, '✅ GoCode — Agent finished');
      expect(decoded.body, '5 files changed.');
      expect(decoded.source, 'gocode');
      expect(decoded.project, 'joseph-lewis/gocode-sync');
      expect(decoded.autopilot, isFalse);
    });

    test('preserves autopilot + ide_chat_id for an external IDE push', () {
      const push = PushNotification(
        conversationId: 'gocode-notify-xyz',
        kind: PushNotificationKind.loopHalted,
        title: '⚠️ Cursor — Loop halted',
        body: 'Needs you.',
        source: 'cursor',
        autopilot: true,
        ideChatId: 'ext-chat-42',
      );
      final decoded = decodeForegroundPayload(encodeForegroundPayload(push));
      expect(decoded, isNotNull);
      expect(decoded!.kind, PushNotificationKind.loopHalted);
      expect(decoded.source, 'cursor');
      expect(decoded.autopilot, isTrue);
      expect(decoded.ideChatId, 'ext-chat-42');
      expect(decoded.isExternalIde, isTrue);
    });

    test('omits absent optional fields (no null keys leak through)', () {
      const push = PushNotification(
        conversationId: 'minimal-1',
        kind: PushNotificationKind.error,
      );
      final map = encodeForegroundPayload(push);
      expect(map.containsKey('title'), isFalse);
      expect(map.containsKey('body'), isFalse);
      expect(map.containsKey('source'), isFalse);
      expect(map.containsKey('ide_chat_id'), isFalse);
      final decoded = decodeForegroundPayload(map);
      expect(decoded!.conversationId, 'minimal-1');
      expect(decoded.kind, PushNotificationKind.error);
      expect(decoded.autopilot, isFalse);
    });
  });

  group('Android branded-sound channel (PRD T-S1/T-S3)', () {
    test('channel id is bumped to _v2 so upgrade installs pick up the new '
        'sound', () {
      // Android caches a channel's sound at FIRST creation and ignores later
      // changes to the same id. The branded "rising bubble" sound therefore
      // only reaches existing installs under a NEW channel id. This locks the
      // bump so it can't silently regress back to the legacy id (which would
      // leave upgraders on the OS-default chime).
      expect(kForegroundChannelId, 'gocode_foreground_alerts_v2');
    });

    test('branded sound raw-resource name has no extension (res/raw lookup)',
        () {
      // RawResourceAndroidNotificationSound resolves against res/raw/<name>
      // WITHOUT an extension. A stray '.ogg' here would silently fall back to
      // the default chime.
      expect(kBrandedSoundRawResource, 'gocode_notify');
      expect(kBrandedSoundRawResource, isNot(contains('.')));
    });
  });

  group('Android background/locked push channel (PRD T-P3)', () {
    test('background channel id equals the server constant (single source of '
        'truth)', () {
      // dispatcher.py stamps ANDROID_PUSH_CHANNEL_ID = "gocode_push_high_v1"
      // into android.notification.channel_id. If the client constant ever
      // diverges, Android falls back to the low-importance default channel and
      // locked-screen pushes silently get deferred again (PRD §4 risk #1).
      expect(kBackgroundPushChannelId, 'gocode_push_high_v1');
    });

    test('background channel id is distinct from the foreground channel id', () {
      // A NEW id is required because Android caches a channel's importance at
      // first creation; reusing the foreground id would not guarantee HIGH
      // importance on existing installs (PRD §4 risk #2).
      expect(kBackgroundPushChannelId, isNot(kForegroundChannelId));
    });

    test('background channel is created with HIGH importance + branded sound',
        () {
      // Importance.high is what lets a backgrounded/locked phone draw a
      // heads-up banner instead of a silent status-bar entry.
      expect(kBackgroundPushChannel.id, 'gocode_push_high_v1');
      expect(kBackgroundPushChannel.importance, Importance.high);
      expect(kBackgroundPushChannel.playSound, isTrue);
      // RawResourceAndroidNotificationSound has no value `==`, so assert the
      // resolved raw-resource name via its `.sound` getter instead.
      expect(
        kBackgroundPushChannel.sound,
        isA<RawResourceAndroidNotificationSound>(),
      );
      expect(kBackgroundPushChannel.sound?.sound, kBrandedSoundRawResource);
    });
  });

  group('decodeForegroundPayload rejects bad input', () {
    test('returns null when conversation_id missing', () {
      expect(
        decodeForegroundPayload({'kind': 'finished'}),
        isNull,
      );
    });

    test('returns null when kind missing', () {
      expect(
        decodeForegroundPayload({'conversation_id': 'x'}),
        isNull,
      );
    });

    test('returns null for an unknown kind (forward-compat safe)', () {
      expect(
        decodeForegroundPayload({
          'conversation_id': 'x',
          'kind': 'some_future_kind_we_dont_know',
        }),
        isNull,
      );
    });

    test('returns null for empty conversation_id', () {
      expect(
        decodeForegroundPayload({'conversation_id': '', 'kind': 'finished'}),
        isNull,
      );
    });

    test('does not throw when fields are the wrong type (defensive casts)',
        () {
      // A malformed payload with non-string / non-bool fields must not
      // throw a TypeError out of the decoder — it returns null or coerces.
      expect(
        () => decodeForegroundPayload({
          'conversation_id': 123, // wrong type -> treated as absent -> null
          'kind': 'finished',
        }),
        returnsNormally,
      );
      expect(
        decodeForegroundPayload({
          'conversation_id': 123,
          'kind': 'finished',
        }),
        isNull,
      );
      // A valid id/kind but garbage optional fields -> coerces safely.
      final decoded = decodeForegroundPayload({
        'conversation_id': 'ok-1',
        'kind': 'finished',
        'autopilot': 'not-a-bool', // -> false
        'title': 42, // -> null
      });
      expect(decoded, isNotNull);
      expect(decoded!.autopilot, isFalse);
      expect(decoded.title, isNull);
    });
  });
}
