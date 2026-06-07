// FirebasePushNotificationService — real production implementation
// of [PushNotificationService] backed by `firebase_messaging`.
//
// Why this file lives alongside `push_notification_service.dart`:
//   - `push_notification_service.dart` defines the abstract surface +
//     value types + the listener widget + the `StubPushNotificationService`.
//     That file is deliberately kept free of `firebase_messaging` imports
//     so unit tests / widget tests on a Firebase-less host (CI, the
//     Ralph sandbox, anyone running `flutter test` without
//     `google-services.json` on disk) can still exercise the full
//     PushNotificationListener / deep-link / foreground-suppression
//     paths.
//   - This file CAN import `firebase_messaging` because it is ONLY
//     instantiated from `main.dart` at runtime via the Riverpod
//     provider override, AFTER `Firebase.initializeApp(...)` has
//     resolved successfully. Tests never see it.
//
// What this service does (real implementation of the comments left
// behind in the stub):
//   - `requestPermission()` → `FirebaseMessaging.instance.requestPermission()`,
//     translates AuthorizationStatus enum to our PushPermissionStatus.
//   - `getDeviceToken()` → `FirebaseMessaging.instance.getToken()`.
//   - `incomingMessages` → merges three FCM streams:
//       * `FirebaseMessaging.onMessage`           (foreground)
//       * `FirebaseMessaging.onMessageOpenedApp`  (user tapped a system
//                                                  notification while
//                                                  app was backgrounded)
//       * `FirebaseMessaging.getInitialMessage()` (app cold-started by
//                                                  tapping a notification)
//     Each FCM RemoteMessage is decoded into a [PushNotification]
//     value via [decodeRemoteMessage]. Messages that can't be decoded
//     (missing conversation_id / kind) are silently dropped — we will
//     not crash the app over a malformed payload from the future
//     server-side `Stop` hook.
//   - `subscribeToConversation(id)` → subscribes this device to the
//     FCM topic `conversations.<id>`. The server-side `Stop` hook
//     publishes per-conversation messages to that topic so multiple
//     devices on the same chat (phone + tablet) both wake up.
//   - `unsubscribeFromConversation(id)` → mirror operation.
//   - `registerDeviceTokenWithServer(...)` → POST `/api/v1/push/device-tokens`
//     on the OpenHands server with the current token. Server endpoint
//     is a future tracker line ("Server-side: add a `Stop`-event hook
//     in OpenHands that calls FCM (small patch)"); this method ships
//     the body shape today so the future wire-up is mechanical. Also
//     wires `onTokenRefresh` so token rotations re-POST automatically.
//
// Payload contract (server side fires this exact JSON via FCM):
//
//   data: {
//     "conversation_id": "<uuid>",
//     "kind": "finished" | "error" | "awaiting_input"
//           | "ralph_question" | "ralph_halted"
//           | "ralph_completed" | "ralph_advanced"
//           | "loop_completed" | "loop_halted",
//     "title": "Optional human title",
//     "body":  "Optional human body"
//   }
//
// The `ralph_*` kinds are the canonical Ralph loop-event kinds fired
// by the overlay `server/push/ralph_events.py` adapter (Phase 7);
// `decodeRemoteMessage` decodes them so the deep-link router can send
// `ralph_halted` to the dashboard and the rest to the conversation.
//
// The `loop_*` kinds (`loop_completed` / `loop_halted`) come from the
// GoCode `@gocode/notify` funnel — external coding agents (Cursor /
// Claude Code / OpenCode / ralph / homer shell hooks) hitting
// `POST /api/v1/notify/send`. They ride the dispatcher's `LOOP_KINDS`
// and carry a synthetic `conversation_id`. The server fills GoCode-
// branded copy (dispatcher `LOOP_KIND_COPY`); `decodeRemoteMessage`
// supplies a matching client-side fallback for data-only pushes so the
// funnel notification always displays branded text.
//
//   notification: { "title": "...", "body": "..." }   (OS-rendered)
//
// We read kind/conversation_id from `data` (durable across iOS quirks
// where `notification` is consumed by the OS before the app sees it).
// `title`/`body` fall back to the `notification` block when `data`
// omits them.

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'push_notification_service.dart';

/// Real production [PushNotificationService] backed by Firebase
/// Cloud Messaging. Instantiate exactly once from `main.dart` AFTER
/// `Firebase.initializeApp(...)` has resolved.
class FirebasePushNotificationService implements PushNotificationService {
  FirebasePushNotificationService({
    FirebaseMessaging? messaging,
    this.onForegroundMessage,
  }) : _messaging = messaging ?? FirebaseMessaging.instance {
    _controller = StreamController<PushNotification>.broadcast(
      onListen: _ensureWired,
    );
  }

  /// Invoked ONLY for messages that arrive while the app is foregrounded
  /// (`FirebaseMessaging.onMessage`). `main.dart` wires this to the
  /// [ForegroundPushPresenter] so a native heads-up banner is drawn even
  /// when the app is open (the OS suppresses its own banner in that
  /// case). NOT called for tap-opened / cold-start messages — those
  /// already came FROM a tapped OS banner, so re-presenting would be a
  /// duplicate.
  final void Function(PushNotification push)? onForegroundMessage;

  final FirebaseMessaging _messaging;
  late final StreamController<PushNotification> _controller;
  final List<StreamSubscription<RemoteMessage>> _subs = [];
  bool _wired = false;
  bool _initialMessageProcessed = false;

  /// Lazy-wire the three FCM streams the first time anyone listens.
  /// Mirrors `BackgroundChatPolling._reconcileTimer()` — no work until
  /// there's actually a consumer. Subscriptions are cancelled in
  /// [dispose].
  void _ensureWired() {
    if (_wired) return;
    _wired = true;

    // 1. Foreground messages: agent fired a push while the app is
    //    visible. The OS does NOT render a system notification in
    //    this case (per iOS + Android default behaviour). We do TWO
    //    things here:
    //      (a) draw a native OS heads-up banner ourselves via
    //          [onForegroundMessage] -> ForegroundPushPresenter, so a
    //          remote IDE/device notification still drops from the top
    //          even though the app is open (the user explicitly wants
    //          this), and
    //      (b) surface the payload to the in-app listener which
    //          routes / suppresses per PRD §9 (e.g. drops the route if
    //          the user is already viewing that exact chat).
    _subs.add(FirebaseMessaging.onMessage.listen(_onForegroundMessage));

    // 2. Background tap: user tapped a system notification while
    //    the app was backgrounded (not killed). FCM hands us the
    //    payload via this stream when the engine resumes.
    _subs.add(FirebaseMessaging.onMessageOpenedApp.listen(_onRemoteMessage));

    // 3. Cold-start tap: app was killed, user tapped a system
    //    notification, OS launched the app fresh. The triggering
    //    payload is in `getInitialMessage()` exactly once per
    //    cold-start.
    if (!_initialMessageProcessed) {
      _initialMessageProcessed = true;
      unawaited(_messaging.getInitialMessage().then((msg) {
        if (msg != null) _onRemoteMessage(msg);
      }));
    }
  }

  /// Foreground-only path (`onMessage`). Presents a native heads-up
  /// banner (so an open app still shows the OS banner) AND forwards the
  /// payload to the in-app listener for deep-link/suppression. The
  /// banner is drawn BEFORE forwarding so it appears even if the
  /// in-app router decides to suppress the route (PRD §9). Note: the
  /// in-app foreground-suppression (already-viewing-this-chat) is about
  /// not churning the user's scroll/composer — it is NOT a reason to
  /// hide the banner, which the user explicitly wants to always see.
  void _onForegroundMessage(RemoteMessage message) {
    final decoded = decodeRemoteMessage(message);
    if (decoded == null) {
      if (kDebugMode) {
        debugPrint('[FCM] dropping undecodable foreground message: '
            'data=${message.data}, notification=${message.notification?.title}');
      }
      return;
    }
    // (a) Native heads-up banner for the open app.
    onForegroundMessage?.call(decoded);
    // (b) In-app deep-link / suppression pipeline.
    if (_controller.isClosed) return;
    _controller.add(decoded);
  }

  void _onRemoteMessage(RemoteMessage message) {
    final decoded = decodeRemoteMessage(message);
    if (decoded == null) {
      if (kDebugMode) {
        debugPrint('[FCM] dropping undecodable message: '
            'data=${message.data}, notification=${message.notification?.title}');
      }
      return;
    }
    if (_controller.isClosed) return;
    _controller.add(decoded);
  }

  @override
  Future<PushPermissionStatus> requestPermission() async {
    final settings = await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    return _translateAuthorizationStatus(settings.authorizationStatus);
  }

  @override
  Future<String?> getDeviceToken() => _messaging.getToken();

  @override
  Stream<PushNotification> get incomingMessages => _controller.stream;

  /// Re-inject a [PushNotification] into the `incomingMessages` stream as
  /// if it had just arrived. Used by the [ForegroundPushPresenter] when
  /// the user TAPS a foreground heads-up banner: we feed the decoded push
  /// back through the same stream the [PushNotificationListener]
  /// consumes, so the existing deep-link router (`_onPush`) handles the
  /// tap identically to a real system-notification tap. (We do NOT
  /// re-present a banner for it — that would loop.)
  void injectForBannerTap(PushNotification push) {
    if (_controller.isClosed) return;
    _controller.add(push);
  }

  @override
  Future<void> subscribeToConversation(String conversationId) async {
    // FCM topic names must match `[a-zA-Z0-9-_.~%]+`. Conversation
    // ids are UUIDs (already in that charset) — safe to use directly.
    await _messaging.subscribeToTopic('conversations.$conversationId');
  }

  @override
  Future<void> unsubscribeFromConversation(String conversationId) async {
    await _messaging.unsubscribeFromTopic('conversations.$conversationId');
  }

  @override
  Future<void> registerDeviceTokenWithServer({
    required Dio dio,
    required String? jwt,
  }) =>
      _postDeviceToken(dio: dio, jwt: jwt, unregister: false);

  @override
  Future<void> unregisterDeviceTokenFromServer({
    required Dio dio,
    required String? jwt,
  }) =>
      _postDeviceToken(dio: dio, jwt: jwt, unregister: true);

  /// Shared body for register / unregister — both hit the same
  /// `POST /api/v1/push/device-tokens` endpoint and differ only by the
  /// `unregister` flag (the server keys the row on the JWT `sub` + the
  /// token and either upserts or deletes it).
  Future<void> _postDeviceToken({
    required Dio dio,
    required String? jwt,
    required bool unregister,
  }) async {
    final token = await _messaging.getToken();
    if (token == null) {
      // No token yet (permission denied / not granted / iOS pre-APNs
      // registration). Caller is expected to retry after a permission
      // change; do not POST a null token. On unregister this also means
      // there's nothing the server could be holding for us.
      return;
    }
    final platform = _platformLabel();
    final body = <String, dynamic>{
      'token': token,
      'platform': platform,
      'unregister': unregister,
    };
    try {
      await dio.post(
        '/api/v1/push/device-tokens',
        options: Options(
          headers: jwt == null ? null : {'Authorization': 'Bearer $jwt'},
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (_) => true,
        ),
        data: body,
      );
    } on Exception catch (e) {
      // Swallow — the server endpoint may not be deployed yet (per
      // the M8 tracker line). The next sign-in or token-refresh will
      // retry. Logging only — we do not surface this to the user.
      if (kDebugMode) {
        final verb = unregister ? 'unregister' : 'register';
        debugPrint('[FCM] ${verb}DeviceTokenWithServer failed: $e');
      }
    }
  }

  @override
  Future<PushTestResult> sendTestNotification({
    required Dio dio,
    required String? jwt,
  }) async {
    // No body — the server fans out a synthetic "PocketHands test push"
    // to every device token registered for the JWT `sub`. We decode the
    // `{ok, sent, fcm_enabled}` response so the caller can distinguish
    // "sent to N devices" from "FCM not configured server-side" from
    // "enabled but no devices registered" (sent == 0).
    try {
      final response = await dio.post<dynamic>(
        '/api/v1/push/device-tokens/test',
        options: Options(
          headers: jwt == null ? null : {'Authorization': 'Bearer $jwt'},
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          // Inspect the status ourselves so a 4xx/5xx maps to a typed
          // failure result instead of throwing through the interceptor.
          validateStatus: (_) => true,
        ),
      );
      // Firebase-free decode lives in push_notification_service.dart so
      // it's unit-testable without the Firebase SDK.
      return decodeTestPushResponse(response.statusCode ?? 0, response.data);
    } on Exception catch (e) {
      // Network failure / timeout — surface it so the user can retry
      // rather than silently swallowing (this is an explicit user
      // action, unlike the best-effort token register).
      if (kDebugMode) {
        debugPrint('[FCM] sendTestNotification failed: $e');
      }
      return PushTestResult(
        ok: false,
        sent: 0,
        fcmEnabled: false,
        message: 'Could not reach the server.',
      );
    }
  }

  /// Wire token rotation: FCM rotates the device token periodically
  /// (~weekly, plus on app reinstall / data clear). Re-POST whenever
  /// it changes so the server's "send to this device" list stays
  /// fresh. Call once from `main.dart` after sign-in plumbing is
  /// ready so we know which [Dio] / JWT to use.
  @override
  StreamSubscription<String> wireTokenRefresh({
    required Dio Function() dioBuilder,
    required String? Function() jwtBuilder,
  }) {
    return _messaging.onTokenRefresh.listen((_) async {
      await registerDeviceTokenWithServer(
        dio: dioBuilder(),
        jwt: jwtBuilder(),
      );
    });
  }

  /// Cancel all FCM stream subscriptions + close the broadcast
  /// controller. Wired via `ref.onDispose` in the provider override.
  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    if (!_controller.isClosed) await _controller.close();
  }

  String _platformLabel() {
    if (kIsWeb) return 'web';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    return 'other';
  }
}

/// Translate Firebase's [AuthorizationStatus] to our local
/// [PushPermissionStatus] enum. Kept top-level for unit testability
/// without instantiating the service.
PushPermissionStatus _translateAuthorizationStatus(AuthorizationStatus s) {
  switch (s) {
    case AuthorizationStatus.authorized:
    case AuthorizationStatus.provisional:
      return PushPermissionStatus.granted;
    case AuthorizationStatus.denied:
      return PushPermissionStatus.denied;
    case AuthorizationStatus.notDetermined:
      return PushPermissionStatus.notDetermined;
  }
}

/// Decode an FCM [RemoteMessage] into our [PushNotification] value
/// type, or null when the payload doesn't carry the two required
/// fields (`conversation_id` + `kind`). Top-level so unit tests can
/// exercise it without a real FCM SDK.
///
/// Payload shape (server fires):
///   data: { conversation_id, kind, title?, body? }
///   notification: { title?, body? }   (optional, OS-rendered)
@visibleForTesting
PushNotification? decodeRemoteMessage(RemoteMessage message) {
  final data = message.data;
  final conversationId = data['conversation_id'] as String?;
  final kindStr = data['kind'] as String?;
  if (conversationId == null || conversationId.isEmpty) return null;
  if (kindStr == null || kindStr.isEmpty) return null;

  final kind = _parseKind(kindStr);
  if (kind == null) return null;

  // Prefer explicit `data.title` / `data.body` (server can set those
  // for "data-only" pushes), fall back to the OS-rendered
  // notification block, then — for the GoCode-funnel `loop_*` kinds —
  // to the branded client fallback so a data-only funnel push never
  // surfaces as an empty tray entry. `_nonBlank` treats empty /
  // whitespace-only values as absent so a malformed `""` field can't
  // win over the notification block (or the branded fallback) and
  // render a blank notification.
  // Source / project / autopilot ride `data_extra` (string-only FCM data)
  // from the server: in-app GoCode chats + Ralph loops send
  // `source: "gocode"`; the external funnel sends the IDE name
  // (`cursor` / `claude_code` / …). They drive the title source-prefix and
  // the IDE-vs-GoCode routing (external IDE pushes route Home, not to a
  // phantom chat — see `_onPush`). All optional / legacy-safe.
  final source = _nonBlank(data['source'] as String?);
  final project = _nonBlank(data['project'] as String?);
  // Optional free-text conversation / PRD-title context (this PRD §3.4). The
  // loop ping can pass `chat:"<prd-title>"`; per-turn IDE pings usually omit
  // it. Folded into the body after the project (`<project> › <chat> · …`) by
  // [decorateNotificationBody]. Legacy-safe (absent on every pre-feature push).
  final chat = _nonBlank(data['chat'] as String?);
  final autopilot = (data['autopilot'] as String?)?.toLowerCase() == 'true';
  // FUTURE_PRD_IDE_CHAT_LINK — optional linked synced-transcript id. When the
  // `@trygocode/sync` companion is enabled, an IDE notification carries the
  // stable `external_chat_id` so the listener can deep-link to the read-only
  // viewer instead of Home. Legacy-safe (absent on every non-sync push).
  final ideChatId = _nonBlank(data['ide_chat_id'] as String?);
  // Remote Autopilot Launch (this PRD) — `origin: "ide-launch"` + a free-text
  // `ide` label ride `data_extra` on the `send_ralph_event` push so the app
  // can deep-link a server-side IDE-launched loop into its real conversation
  // and badge "Autopilot (from <IDE>) — done/needs you". Both optional /
  // legacy-safe (absent on every app-launched / pre-feature push).
  final origin = _nonBlank(data['origin'] as String?);
  final ide = _nonBlank(data['ide'] as String?);

  final fallback = _loopKindFallbackCopy[kind];
  final rawTitle = _nonBlank(data['title'] as String?) ??
      _nonBlank(message.notification?.title) ??
      fallback?.$1;
  final rawBody = _nonBlank(data['body'] as String?) ??
      _nonBlank(message.notification?.body) ??
      fallback?.$2;

  // Decorate the title so it reads at a glance:
  //   per-turn  "<status-emoji> <Source>[ · <project>] — <raw title>"
  //   loop ping "<status-emoji> Autopilot — <raw title>"  (brand DROPPED)
  // e.g. "✅ Cursor · openhandapp — Agent finished" /
  //      "✅ Autopilot — finished" / "⚠️ Autopilot — has a question".
  // For an IDE-LAUNCHED server loop (origin == "ide-launch") the banner instead
  // reads "<emoji> Autopilot (from <IDE>) — done/needs you" (PRD §3.3).
  final title = decorateNotificationTitle(
    rawTitle: rawTitle,
    kind: kind,
    source: source,
    autopilot: autopilot,
    project: project,
    origin: origin,
    ide: ide,
  );

  // Fold the project (and optional chat/PRD title) into the body so every
  // push is distinguishable on the phone (this PRD §3.1):
  //   "<project> · <body>"  or  "<project> › <chat> · <body>".
  // Graceful when project/chat are absent — the raw body is returned unchanged
  // (legacy pushes render exactly as before).
  final body = decorateNotificationBody(
    rawBody: rawBody,
    project: project,
    chat: chat,
  );

  return PushNotification(
    conversationId: conversationId,
    kind: kind,
    title: title,
    body: body,
    source: source,
    project: project,
    autopilot: autopilot,
    ideChatId: ideChatId,
    origin: origin,
    ide: ide,
  );
}

/// Status emoji per kind — gives the tray title an at-a-glance signal:
/// ✅ success, ❌ error, ❓ question/needs-you, ⚠️ halt, 🔀 conflict.
String _statusEmojiFor(PushNotificationKind kind) {
  switch (kind) {
    case PushNotificationKind.finished:
    case PushNotificationKind.ralphCompleted:
    case PushNotificationKind.loopCompleted:
    case PushNotificationKind.ralphAdvanced:
      return '✅';
    case PushNotificationKind.error:
      return '❌';
    case PushNotificationKind.awaitingInput:
    case PushNotificationKind.ralphQuestion:
      return '❓';
    case PushNotificationKind.ralphHalted:
    case PushNotificationKind.loopHalted:
      return '⚠️';
    case PushNotificationKind.gitConflict:
      return '🔀';
  }
}

/// "done" for a clean-finish kind, "needs you" for anything that wants the
/// user (halt / question / error). Drives the IDE-launch banner suffix
/// `Autopilot (from <IDE>) — done/needs you`. The done-set mirrors the ✅
/// kinds in [_statusEmojiFor] so the word and the emoji never disagree.
String _ideLaunchStatusWord(PushNotificationKind kind) {
  switch (kind) {
    case PushNotificationKind.finished:
    case PushNotificationKind.ralphCompleted:
    case PushNotificationKind.loopCompleted:
    case PushNotificationKind.ralphAdvanced:
      return 'done';
    case PushNotificationKind.error:
    case PushNotificationKind.awaitingInput:
    case PushNotificationKind.ralphQuestion:
    case PushNotificationKind.ralphHalted:
    case PushNotificationKind.loopHalted:
    case PushNotificationKind.gitConflict:
      return 'needs you';
  }
}

/// Build the displayed title:
///   per-turn ping  → `<emoji> <Source>[ · <project>] — <raw>`
///   Autopilot loop → `<emoji> Autopilot — <raw>`  (loop-tool brand DROPPED)
/// Falls back gracefully when source/raw are absent (legacy pushes) so a
/// title is never empty. Top-level + `@visibleForTesting` so the title
/// format is unit-testable without an FCM message.
///
/// For an Autopilot loop ping (`autopilot == true`, the `loop_*` kinds) the
/// title reads `✅ Autopilot — finished` / `⚠️ Autopilot — has a question` and
/// NEVER exposes the loop tool's name ("Ralph" / "Homer") — explicit user
/// preference (2026-06-07). The brand source label is dropped and a redundant
/// leading "Autopilot" in the raw copy is collapsed so the badge isn't echoed.
/// The project rides the BODY (decorateNotificationBody) for loop pings.
///
/// For an IDE-LAUNCHED server loop (`origin == "ide-launch"` with an `ide`
/// label) the banner reads `<emoji> Autopilot (from <IDE>) — done/needs you`
/// (PRD §3.3) instead of the generic source-prefixed form — this is the
/// headline copy that tells the user their hand-off finished. An `ide-launch`
/// origin with NO resolvable label falls through to the generic decoration so
/// the banner is never broken.
@visibleForTesting
String decorateNotificationTitle({
  required String? rawTitle,
  required PushNotificationKind kind,
  required String? source,
  required bool autopilot,
  String? project,
  String? origin,
  String? ide,
}) {
  final emoji = _statusEmojiFor(kind);

  // IDE-launch headline copy takes precedence when we can name the IDE.
  if (origin == 'ide-launch') {
    final ideLabel = sourceLabelFor(ide);
    if (ideLabel != null) {
      return '$emoji Autopilot (from $ideLabel) — ${_ideLaunchStatusWord(kind)}';
    }
  }

  // For an Autopilot loop ping we DROP the loop-tool's brand label entirely
  // (explicit user preference 2026-06-07): the title must read
  // "✅ Autopilot — finished", never "✅ Ralph · Autopilot — …". Per-turn
  // (non-Autopilot) pings keep their source label + folded project, e.g.
  // "✅ Cursor · openhandapp — Agent finished" (PRD §3.5); the project rides
  // the BODY for loop pings (decorateNotificationBody).
  final brandLabel = autopilot ? null : sourceLabelFor(source);
  final projectLabel = autopilot ? null : truncateNotificationName(project);
  final prefixParts = <String>[
    ?brandLabel,
    ?projectLabel,
    if (autopilot) 'Autopilot',
  ];
  final prefix = prefixParts.join(' · ');

  var base = (rawTitle != null && rawTitle.trim().isNotEmpty)
      ? rawTitle.trim()
      : null;
  if (autopilot && base != null) {
    // Collapse a redundant leading "Autopilot" token from the raw copy so the
    // "Autopilot" badge isn't echoed: "Autopilot finished" → "finished",
    // "Autopilot has a question" → "has a question". A title that is ONLY
    // "Autopilot" drops to null (the badge alone carries it).
    final stripped = base
        .replaceFirst(
          RegExp(r'^autopilot\b[\s:·—–-]*', caseSensitive: false),
          '',
        )
        .trim();
    base = stripped.isEmpty ? null : stripped;
  }

  // Assemble: "<emoji> <prefix> — <base>", omitting any empty segment.
  final left = prefix.isNotEmpty ? '$emoji $prefix' : emoji;
  if (base == null) return left;
  return prefix.isNotEmpty ? '$left — $base' : '$emoji $base';
}

/// Max display length for a project / chat name folded into the title or
/// body. Phones truncate a notification to ~2 lines, so an over-long repo
/// name or PRD title is ellipsized to keep the actual message visible.
@visibleForTesting
const int kNotificationNameMaxLen = 40;

/// Trim + cap a project / chat name at [kNotificationNameMaxLen], appending an
/// ellipsis when truncated. Null when [name] is null or only whitespace so a
/// blank field never folds an empty segment into the title/body.
@visibleForTesting
String? truncateNotificationName(String? name) {
  final n = _nonBlank(name)?.trim();
  if (n == null) return null;
  if (n.length <= kNotificationNameMaxLen) return n;
  // Reserve one char for the ellipsis so the result length equals the cap.
  return '${n.substring(0, kNotificationNameMaxLen - 1)}…';
}

/// Fold the project (and optional chat/PRD-title) context into the
/// notification body so every push is distinguishable at a glance:
///   `<project> · <body>`  or  `<project> › <chat> · <body>`.
/// When BOTH project and chat are absent the [rawBody] is returned unchanged
/// (legacy pushes render exactly as before). When the body itself is absent
/// the context alone is returned. Long names are truncated via
/// [truncateNotificationName]. Top-level + `@visibleForTesting` so the format
/// is unit-testable without an FCM message. Works for every source
/// (cursor / claude / gocode / ralph) since they all send `project`.
@visibleForTesting
String? decorateNotificationBody({
  required String? rawBody,
  required String? project,
  String? chat,
}) {
  final base = _nonBlank(rawBody)?.trim();
  final proj = truncateNotificationName(project);
  final conv = truncateNotificationName(chat);

  final contextParts = <String>[
    ?proj,
    ?conv,
  ];
  if (contextParts.isEmpty) return base;
  final context = contextParts.join(' › ');
  if (base == null) return context;
  return '$context · $base';
}

/// Null when [v] is null or only whitespace, otherwise [v] unchanged.
/// Lets the title/body coalescing chain skip empty `""` payload fields
/// (a common malformed-push edge case) so they don't shadow a present
/// notification block or the branded loop fallback.
String? _nonBlank(String? v) => (v != null && v.trim().isNotEmpty) ? v : null;

PushNotificationKind? _parseKind(String raw) {
  // Server-side hook uses snake_case keys. We accept a couple of
  // common aliases so a sloppy hook doesn't silently fail. The
  // `ralph_*` kinds are the canonical loop-event kinds fired by the
  // overlay `server/push/ralph_events.py` adapter (Phase 7); keeping
  // them in lockstep with `RALPH_KINDS` there means a question / halt
  // / completion / queue-advance push decodes + deep-links instead of
  // being dropped as undecodable.
  switch (raw.toLowerCase()) {
    case 'finished':
    case 'done':
    case 'stopped':
      return PushNotificationKind.finished;
    case 'error':
    case 'errored':
    case 'failed':
      return PushNotificationKind.error;
    case 'awaiting_input':
    case 'awaitinginput':
    case 'needs_input':
      return PushNotificationKind.awaitingInput;
    case 'ralph_question':
    case 'ralphquestion':
      return PushNotificationKind.ralphQuestion;
    case 'ralph_halted':
    case 'ralphhalted':
      return PushNotificationKind.ralphHalted;
    case 'ralph_completed':
    case 'ralphcompleted':
      return PushNotificationKind.ralphCompleted;
    case 'ralph_advanced':
    case 'ralphadvanced':
      return PushNotificationKind.ralphAdvanced;
    // GoCode-funnel loop kinds (dispatcher `LOOP_KINDS`). camelCase
    // aliases accepted defensively, mirroring the `ralph_*` handling.
    case 'loop_completed':
    case 'loopcompleted':
      return PushNotificationKind.loopCompleted;
    case 'loop_halted':
    case 'loophalted':
      return PushNotificationKind.loopHalted;
    // Auto-push pull-before-push conflict (PRD §4). Carries
    // `{conversation_id, repo_key, branch, remote, conflicting_files[]}`;
    // the deep-link router opens the chat where the conflict banner
    // surfaces the Acknowledge / AI-Solve actions.
    case 'git_conflict':
    case 'gitconflict':
      return PushNotificationKind.gitConflict;
    default:
      return null;
  }
}

/// GoCode-branded fallback copy for the funnel `loop_*` kinds, used only
/// when a push omits BOTH `data.title`/`data.body` AND the OS
/// `notification` block (a data-only send). Mirrors the server's
/// dispatcher `LOOP_KIND_COPY` so the funnel notification still displays
/// branded text instead of an empty tray entry. Normal sends carry the
/// server-provided title/body and never hit this map.
const Map<PushNotificationKind, (String title, String body)>
    _loopKindFallbackCopy = <PushNotificationKind, (String, String)>{
  PushNotificationKind.loopCompleted: (
    'GoCode: loop completed',
    'Your coding agent finished — tap to review.',
  ),
  PushNotificationKind.loopHalted: (
    'GoCode: loop halted — needs you',
    'Your loop stopped and needs your input — tap to resolve.',
  ),
};
