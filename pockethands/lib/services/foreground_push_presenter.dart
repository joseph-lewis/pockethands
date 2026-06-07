// ForegroundPushPresenter — renders a NATIVE OS heads-up banner for an
// FCM push that arrives while the app is in the FOREGROUND.
//
// Why this exists
// ---------------
// Android (and iOS) by default DO NOT draw a system notification when an
// FCM message arrives while the app is foregrounded — the payload is
// handed straight to `FirebaseMessaging.onMessage` and nothing is shown
// to the user. For PocketHands that meant: if your phone's app was open
// and a *remote* notification came down (e.g. your Mac's Cursor/Claude
// stop-hook fired, or a GoCode chat on another device finished), you saw
// NOTHING drop from the top of the screen.
//
// The user explicitly wants the native OS heads-up banner EVEN WHEN the
// app is open — a real top-of-screen banner they can glance at and tap,
// not an in-app widget. `flutter_local_notifications` is the standard way
// to do this: on the foreground path we manually `show()` a
// high-importance notification, which Android renders as a heads-up
// banner and iOS shows via the foreground presentation options.
//
// Tap routing
// -----------
// When the user taps the banner we must deep-link exactly like a real
// system-notification tap would. We do that by handing the decoded
// [PushNotification] back to a caller-supplied `onTap` callback — the
// real wiring re-feeds it into the SAME `incomingMessages` stream the
// [PushNotificationListener] already consumes, so routing/suppression
// logic lives in exactly one place (`_onPush`).
//
// Testability
// -----------
// This file imports `flutter_local_notifications`, so — like
// `firebase_push_notification_service.dart` — it is only constructed at
// runtime (never in `flutter test`). The payload <-> map codec is kept
// as top-level `@visibleForTesting` functions so the round-trip can be
// unit-tested on a plugin-less host.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'push_notification_service.dart';

/// Android notification channel for foreground heads-up banners. Must be
/// `Importance.high` (or `max`) for Android to draw a heads-up banner
/// rather than a silent status-bar entry. Created once at init.
///
/// **`_v2` suffix (PRD T-S3 channel bump).** Android caches a channel's
/// sound at FIRST creation and ignores later changes to the SAME id. The
/// legacy `gocode_foreground_alerts` channel already exists on installed
/// devices with the OS-default sound, so the branded "rising bubble" sound
/// would NOT take effect on an upgrade under the old id. Bumping the id to
/// `_v2` forces Android to create a fresh channel that carries the new
/// bundled sound. The legacy channel is deleted on init (see
/// [_kLegacyForegroundChannelId]).
const String kForegroundChannelId = 'gocode_foreground_alerts_v2';

/// Legacy (pre-branded-sound) channel id, deleted on init so upgrading
/// installs don't keep a stale silent "Live alerts" entry alongside the new
/// `_v2` channel. Harmless no-op on a fresh install. See PRD T-S3.
const String _kLegacyForegroundChannelId = 'gocode_foreground_alerts';

/// Raw resource name (NO extension) of the bundled branded notification
/// sound. Android resolves this against `res/raw/gocode_notify.ogg`. Used on
/// both the channel (Android 8+) and [AndroidNotificationDetails] (pre-O /
/// defensive parity). See PRD T-S1.
const String kBrandedSoundRawResource = 'gocode_notify';

const String kForegroundChannelName = 'Live alerts';
const String kForegroundChannelDescription =
    'Heads-up banners for chat + IDE notifications that arrive while the '
    'app is open.';

/// Channel id the SERVER names in `android.notification.channel_id` for
/// OS-rendered (background / locked / cold-start) pushes. MUST equal the
/// server constant `ANDROID_PUSH_CHANNEL_ID` in
/// `.pockethands-patches/v0/openhands/server/push/dispatcher.py`. If these
/// two strings ever diverge, Android falls back to the low-importance default
/// channel and locked-screen pushes silently get deferred again (PRD §4
/// risk #1 — single source of truth). See PRD T-P3.
///
/// A NEW id (`..._high_v1`, NOT a reuse of [kForegroundChannelId]) is required
/// because Android caches a channel's importance at first creation and ignores
/// later changes — a fresh id always gets the requested HIGH importance
/// (PRD §4 risk #2).
const String kBackgroundPushChannelId = 'gocode_push_high_v1';

const String kBackgroundPushChannelName = 'Alerts';
const String kBackgroundPushChannelDescription =
    'High-priority notifications (agent finished / needs you) that break '
    'through on the lock screen even when the app is closed.';

/// The high-importance Android channel for OS-rendered BACKGROUND / locked /
/// cold-start pushes. Exposed `@visibleForTesting` so the round-trip can be
/// asserted on a plugin-less host (constructing the channel is pure data; only
/// `createNotificationChannel` is plugin-bound). Created at startup in
/// [ForegroundPushPresenter._doInitialize] so it exists before the first push.
@visibleForTesting
const AndroidNotificationChannel kBackgroundPushChannel =
    AndroidNotificationChannel(
  kBackgroundPushChannelId,
  kBackgroundPushChannelName,
  description: kBackgroundPushChannelDescription,
  importance: Importance.high,
  playSound: true,
  // Same branded "rising bubble" sound as the foreground banner so a
  // locked-screen alert sounds identical to one shown while the app is open.
  sound: RawResourceAndroidNotificationSound(kBrandedSoundRawResource),
  enableVibration: true,
);

/// Renders native heads-up banners for foreground FCM pushes.
class ForegroundPushPresenter {
  ForegroundPushPresenter({
    FlutterLocalNotificationsPlugin? plugin,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  /// In-flight (or completed) initialization. Stored so concurrent
  /// callers await the SAME init rather than racing: if a foreground FCM
  /// message arrives during app startup while `ensureInitialized()` is
  /// still running, `present()` awaits this future before calling
  /// `show()` — guaranteeing the high-importance channel exists first
  /// (otherwise the very first banner could post without the heads-up
  /// channel, or be dropped). Reset to null on failure so a transient
  /// init error can be retried (we do NOT cache a failed init as "done").
  Future<void>? _initFuture;

  /// Caller-supplied tap handler. Wired in `main.dart` to re-feed the
  /// decoded push into the same `incomingMessages` stream the
  /// [PushNotificationListener] consumes, so the existing deep-link
  /// router (`_onPush`) handles it.
  void Function(PushNotification push)? onTap;

  /// Idempotent. Creates the Android channel + sets iOS foreground
  /// presentation options. Safe to call concurrently / more than once —
  /// concurrent callers share the same in-flight future, and a failed
  /// attempt is NOT cached (so it can be retried on the next call).
  Future<void> ensureInitialized() {
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _doInitialize();
    _initFuture = future;
    // If init throws, clear the cached future so the next caller retries
    // instead of being stuck behind a permanently-failed init.
    return future.catchError((Object e, StackTrace _) {
      _initFuture = null;
      if (kDebugMode) {
        debugPrint('[FCM] foreground presenter init failed (will retry): $e');
      }
    });
  }

  Future<void> _doInitialize() async {
    const androidInit =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    // We do NOT request iOS permissions here — `firebase_messaging`
    // already owns the permission prompt (`requestPermission()`), and
    // double-requesting can confuse the OS. We only ask the OS to
    // PRESENT foreground notifications (alert/sound) for the ones we
    // show locally.
    const darwinInit = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const initSettings = InitializationSettings(
      android: androidInit,
      iOS: darwinInit,
      macOS: darwinInit,
    );

    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _handleTap,
    );

    // Android 8+ requires an explicit high-importance channel for
    // heads-up banners. Create it up-front (idempotent on the OS side).
    final androidImpl =
        _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    // Drop the legacy channel BEFORE creating the v2 one so an upgrading
    // install doesn't keep a stale silent "Live alerts" entry. No-op (safe)
    // on a fresh install where the old channel never existed.
    await androidImpl?.deleteNotificationChannel(_kLegacyForegroundChannelId);
    await androidImpl?.createNotificationChannel(
      const AndroidNotificationChannel(
        kForegroundChannelId,
        kForegroundChannelName,
        description: kForegroundChannelDescription,
        importance: Importance.high,
        playSound: true,
        // Branded "rising bubble" sound. Channel sound is immutable after
        // first creation — the `_v2` id bump above is what lets existing
        // installs pick this up on upgrade.
        sound: RawResourceAndroidNotificationSound(kBrandedSoundRawResource),
        enableVibration: true,
      ),
    );
    // High-importance channel for OS-rendered BACKGROUND / locked / cold-start
    // pushes. The server stamps this channel id into
    // android.notification.channel_id (dispatcher.py: ANDROID_PUSH_CHANNEL_ID),
    // so it MUST exist before the first push arrives — create it at startup
    // here. Without a high-importance channel Android 8+ renders the push on
    // the low-importance default channel and it never breaks through on a
    // locked screen (PRD T-P3 / §4 risk #1-2).
    await androidImpl?.createNotificationChannel(kBackgroundPushChannel);
  }

  /// Show a native heads-up banner for [push]. Title/body fall back to a
  /// sensible default so a banner is never blank. The decoded push is
  /// JSON-encoded into the notification payload so [_handleTap] can
  /// reconstruct it and route on tap.
  Future<void> present(PushNotification push) async {
    // ALWAYS await init — if a foreground push lands during app startup
    // while init is still in flight, this blocks until the high-importance
    // channel exists so the first banner isn't dropped / mis-channeled.
    await ensureInitialized();
    final title = (push.title != null && push.title!.trim().isNotEmpty)
        ? push.title!.trim()
        : 'GoCode';
    final body = (push.body != null && push.body!.trim().isNotEmpty)
        ? push.body!.trim()
        : 'Tap to open.';

    final androidDetails = AndroidNotificationDetails(
      kForegroundChannelId,
      kForegroundChannelName,
      channelDescription: kForegroundChannelDescription,
      importance: Importance.high,
      priority: Priority.high,
      // Branded sound on the details too, for pre-O devices (which have no
      // channels) and defensive parity with the channel. Post-O the channel
      // sound wins; this is a harmless belt-and-braces.
      playSound: true,
      sound: const RawResourceAndroidNotificationSound(kBrandedSoundRawResource),
      // Heads-up ticker so older Androids also peek the banner.
      ticker: title,
      styleInformation: BigTextStyleInformation(body),
    );
    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentSound: true,
    );
    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
    );

    try {
      await _plugin.show(
        _notificationIdFor(push),
        title,
        body,
        details,
        payload: jsonEncode(encodeForegroundPayload(push)),
      );
    } on Exception catch (e) {
      // Never let a banner failure break the push pipeline.
      if (kDebugMode) {
        debugPrint('[FCM] foreground banner present() failed: $e');
      }
    }
  }

  void _handleTap(NotificationResponse response) {
    final raw = response.payload;
    if (raw == null || raw.isEmpty) return;
    PushNotification? push;
    // Catch Object (not just Exception): `jsonDecode(...) as Map` and the
    // `as` casts inside decodeForegroundPayload throw `TypeError` (an
    // `Error`, not an `Exception`) when the payload is valid JSON but the
    // wrong shape (e.g. a list, or a field of the wrong type). We never
    // want a malformed payload to crash the tap callback.
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        if (kDebugMode) {
          debugPrint('[FCM] foreground banner tap payload not an object: '
              '${decoded.runtimeType}');
        }
        return;
      }
      push = decodeForegroundPayload(decoded);
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('[FCM] foreground banner tap decode failed: $e');
      }
      return;
    }
    if (push != null) onTap?.call(push);
  }

  /// Stable-ish id per conversation so a newer push for the same chat
  /// replaces the older banner instead of stacking. Hash keeps it within
  /// 31-bit int range required by the Android notification id.
  int _notificationIdFor(PushNotification push) =>
      push.conversationId.hashCode & 0x7fffffff;
}

/// Whether the running platform can show local notifications at all.
/// (Linux/web are unsupported by `flutter_local_notifications` heads-up.)
bool foregroundBannersSupported() {
  if (kIsWeb) return false;
  return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
}

/// Encode the fields needed to reconstruct a [PushNotification] on tap.
/// Top-level + `@visibleForTesting` so the round-trip is unit-testable
/// without the plugin.
@visibleForTesting
Map<String, dynamic> encodeForegroundPayload(PushNotification push) =>
    <String, dynamic>{
      'conversation_id': push.conversationId,
      'kind': push.kind.name,
      if (push.title != null) 'title': push.title,
      if (push.body != null) 'body': push.body,
      if (push.source != null) 'source': push.source,
      if (push.project != null) 'project': push.project,
      'autopilot': push.autopilot,
      if (push.ideChatId != null) 'ide_chat_id': push.ideChatId,
      if (push.origin != null) 'origin': push.origin,
      if (push.ide != null) 'ide': push.ide,
    };

/// Reconstruct a [PushNotification] from the tap payload map. Returns
/// null if the kind can't be resolved (forward-compat safe).
@visibleForTesting
PushNotification? decodeForegroundPayload(Map<String, dynamic> map) {
  // Defensive: read every field via a type check, never a raw `as` cast,
  // so a malformed payload (wrong field type) returns null / falls back
  // instead of throwing a `TypeError` out of the tap handler.
  String? str(String key) {
    final v = map[key];
    return v is String ? v : null;
  }

  final conversationId = str('conversation_id');
  final kindName = str('kind');
  if (conversationId == null || conversationId.isEmpty) return null;
  if (kindName == null || kindName.isEmpty) return null;
  PushNotificationKind? kind;
  for (final k in PushNotificationKind.values) {
    if (k.name == kindName) {
      kind = k;
      break;
    }
  }
  if (kind == null) return null;
  final autopilotRaw = map['autopilot'];
  return PushNotification(
    conversationId: conversationId,
    kind: kind,
    title: str('title'),
    body: str('body'),
    source: str('source'),
    project: str('project'),
    autopilot: autopilotRaw is bool ? autopilotRaw : false,
    ideChatId: str('ide_chat_id'),
    origin: str('origin'),
    ide: str('ide'),
  );
}
