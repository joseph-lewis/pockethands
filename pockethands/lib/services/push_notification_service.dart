// PushNotificationService — abstraction over "receive a push when
// the agent finishes / errors / needs input, tap to open the chat"
// for the M8 push-notification flow (PRD §6.1 "Push notifications:
// Firebase Cloud Messaging for 'your agent finished' toasts" + PRD
// §6.3 "Deep links: `oh://conversations/<id>` from push
// notifications opens the chat directly" + PRD §7.4 "FCM push
// notifications are the real solution here — fire them from a
// server-side `Stop` hook" + PRD §9 "Push notification fires for a
// chat the user is already viewing | Suppress (the chat screen is
// foregrounded, no need)" + tracker line "FCM integration for push
// when agent finishes / errors / needs input").
//
// What this service does:
//   - Exposes a tiny five-method interface (request-permission,
//     get-device-token, incoming-messages stream, subscribe /
//     unsubscribe-by-conversation-id, register-token-with-server).
//     The composer / chat lifecycle never see Firebase types; they
//     see [PushNotification] values + a `Stream<PushNotification>`.
//   - Defines [PushNotification] as a value type with a `kind`
//     enum (`finished` / `error` / `awaitingInput`) and the
//     conversation id the agent is running in, so the router /
//     deep-link layer can route by conversation id alone.
//   - Defines [parseConversationIdFromDeepLink] so the deep-link
//     path is exercisable in pure-Dart unit tests with no
//     `go_router` / `platform_dispatcher` shimming required.
//   - Defines [PushNotificationListener], a `ConsumerStatefulWidget`
//     that subscribes to the service's `incomingMessages` stream
//     at app root + routes to `oh://conversations/<id>` UNLESS the
//     active foreground conversation matches (PRD §9
//     suppress-when-foregrounded rule). The chat screen
//     publishes the active foreground conversation id via
//     [foregroundedConversationIdProvider].
//
// What this service does NOT do (deliberate scope cuts):
//   - Add `firebase_core` / `firebase_messaging` to `pubspec.yaml`.
//     The real Firebase plugins require a Firebase project +
//     `google-services.json` (Android) + `GoogleService-Info.plist`
//     (iOS) + an APNs cert provisioned via the Apple Developer
//     portal. None of those can be created from the Ralph sandbox
//     (iter-18 / iter-19 hit the same offline-pub-cache wall and
//     shipped stub services; see those files' headers). This iter
//     ships the full abstraction surface + the deep-link router
//     hook + the foreground-suppression provider + the tests; a
//     future iter on a Firebase-equipped host swaps
//     [StubPushNotificationService] for
//     `FirebasePushNotificationService` without touching call
//     sites.
//   - The server-side `Stop`-event hook in OpenHands that calls
//     FCM. That's a separate tracker line ("Server-side: add a
//     `Stop`-event hook in OpenHands that calls FCM (small
//     patch)") and is M1-style server-ops out-of-band per the
//     guardrails — the Flutter loop flips that box with a journal
//     note when it reaches it.
//   - Local notifications (`flutter_local_notifications`) for
//     in-app banners. Today the OS surfaces FCM payloads as system
//     notifications directly; an in-app heads-up banner UI is a
//     polish item, not in the tracker.
//   - Token rotation / refresh on JWT change. The service exposes
//     a `registerDeviceTokenWithServer` method the auth-controller
//     can call after each sign-in; the wiring of that into the
//     auth flow is a follow-up tracker line ("Server-side: ... FCM
//     (small patch)") because it depends on a server endpoint
//     that doesn't exist yet.
//
// Why the abstraction (not inlining `FirebaseMessaging.instance`):
//   - Identical to iter-15/17/18/19/22 — widget + unit tests run
//     on a host with no Firebase SDK available, so the service is
//     injected via Riverpod and the production impl is a stub.
//     Tests pump an in-memory fake (a `StreamController` for
//     `incomingMessages`, a record of `subscribeToConversation`
//     calls, etc.) and exercise the FULL composer / router
//     contract end-to-end with no platform plugins involved.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app.dart';
import '../core/server/server_config.dart';
import '../features/ide_chats/ide_chats_service.dart';

/// Permission outcome for the OS-level "Allow push notifications?"
/// prompt. Mirrors the iOS / Android / WebPush three-state model
/// without binding to any specific plugin's enum.
enum PushPermissionStatus {
  /// User explicitly allowed push.
  granted,

  /// User explicitly denied push (or device policy denies).
  denied,

  /// Permission has never been asked yet — first-launch baseline.
  notDetermined,
}

/// The kind of agent transition a push payload is announcing. PRD
/// §6.1 lists "finished / errors / needs input" as the three
/// events worth interrupting the user for.
enum PushNotificationKind {
  /// Agent transitioned to a stopped / done state with new
  /// content. Mirrors the server's `Stop` hook (PRD §7.4) firing
  /// after the agent settles.
  finished,

  /// Agent errored mid-run. Surface immediately so the user can
  /// open the chat and re-issue / adjust.
  error,

  /// Agent paused awaiting user input (a confirm-yes-no, a
  /// missing-credential, etc). The user MUST see this — without
  /// the push the agent sits idle indefinitely.
  awaitingInput,

  /// A Ralph loop escalated an in-loop clarification and is paused
  /// awaiting a human answer (Phase 5 `async` branch). Server kind
  /// `ralph_question`. Routes to the conversation, where the
  /// pending-question card renders inline (the dashboard's
  /// `_PendingQuestionsCard` is the alternate surface).
  ralphQuestion,

  /// A Ralph loop ended on a non-clean terminal status
  /// (`RALPH_BLOCKED` / repeated `RALPH_ITER_FAIL`) and needs
  /// attention. Server kind `ralph_halted`. Routes to the Ralph
  /// dashboard for the loop.
  ralphHalted,

  /// A Ralph loop finished cleanly (all tasks done). Server kind
  /// `ralph_completed`. Routes to the conversation.
  ralphCompleted,

  /// A Ralph queue auto-advanced to the next PRD. Server kind
  /// `ralph_advanced` (reused from the legacy `queue_advanced`
  /// concept). Routes to the conversation. Decoded here so the
  /// adapter's fourth canonical kind isn't silently dropped.
  ralphAdvanced,

  /// An external coding-agent loop (Cursor / Claude Code / OpenCode /
  /// ralph / homer) finished cleanly, relayed through the GoCode
  /// `@gocode/notify` funnel → `POST /api/v1/notify/send`. Server kind
  /// `loop_completed` (rides `LOOP_KINDS` on the dispatcher). The
  /// `conversation_id` is synthetic (these loops are not OpenHands
  /// conversations) so the listener routes it via the default path; its
  /// GoCode-branded copy is server-provided, with a client fallback in
  /// [decodeRemoteMessage].
  loopCompleted,

  /// An external coding-agent loop stopped and needs the user (a halt /
  /// blocked / repeated-failure state), relayed through the GoCode
  /// funnel. Server kind `loop_halted` (rides `LOOP_KINDS`). Like
  /// [loopCompleted] the `conversation_id` is synthetic, so it routes
  /// via the default path rather than the Ralph dashboard (which is
  /// scoped to in-app OpenHands loops, not external ones).
  loopHalted,

  /// The auto-push pull-before-push flow aborted on a real git conflict
  /// (PRD §3 step 3b / §4). Server kind `git_conflict`, an error-class
  /// event carrying `{conversation_id, repo_key, branch, remote,
  /// conflicting_files[]}`. Routes to the EXACT chat (`conversation_id`)
  /// via the default path — the `GitConflictBannerHost` already mounted
  /// in `ChatScreen` fetches the persisted `conversation_conflict`
  /// record and surfaces the Acknowledge / AI-Solve banner inline, so
  /// no dashboard hop is needed.
  gitConflict,
}

/// Payload shape the service hands to the listener / router. All
/// fields except `conversationId` and `kind` are optional — the
/// title / body are surfaced by the OS notification UI; the app
/// only routes by id.
@immutable
class PushNotification {
  const PushNotification({
    required this.conversationId,
    required this.kind,
    this.title,
    this.body,
    this.source,
    this.project,
    this.autopilot = false,
    this.ideChatId,
    this.origin,
    this.ide,
  });

  /// Conversation the agent is running in. Used both to route
  /// (`oh://conversations/<id>`) and to check against
  /// [foregroundedConversationIdProvider] for suppression.
  final String conversationId;

  /// Which transition this push is announcing.
  final PushNotificationKind kind;

  /// Optional human-readable title (e.g. "Agent finished").
  final String? title;

  /// Optional human-readable body (e.g. "5 files changed, ready
  /// to review.").
  final String? body;

  /// Raw `data.source` — which tool/IDE fired this push. In-app GoCode
  /// chats + Ralph loops send `"gocode"`; the external funnel sends the
  /// IDE name (`"cursor"` / `"claude_code"` / `"opencode"`) or
  /// `"ralph"` / `"homer"` / `"manual"`. Drives the title source-prefix
  /// (see [sourceLabel]) and the IDE-vs-GoCode routing branch. Null on
  /// legacy pushes that predate the field.
  final String? source;

  /// Optional `data.project` — the repo/project name an external IDE
  /// (funnel) notification came from. Used to deep-link an IDE
  /// notification to that project instead of the phantom
  /// `gocode-notify-<uuid>` chat (which 500s). Null for in-app chats
  /// (they route by [conversationId]).
  final String? project;

  /// Whether this run was an Autopilot (Ralph/Homer autonomous loop).
  /// Surfaced in the title ("· Autopilot") so the user can tell an
  /// autonomous run from a hand-driven chat at a glance. Defaults false.
  final bool autopilot;

  /// Optional `data.ide_chat_id` — the stable `external_chat_id` of a synced
  /// IDE transcript (FUTURE_PRD_IDE_CHAT_LINK). When present on an external-IDE
  /// notification, the listener deep-links to the read-only viewer for THAT
  /// chat instead of landing on Home. Null on every legacy / non-sync push.
  final String? ideChatId;

  /// Optional `data.origin` — how this loop was launched. `"ide-launch"`
  /// marks a server-side Autopilot loop fired from a desktop IDE via
  /// `POST /api/v1/notify/launch` (PRD §3.3). Unlike an external-IDE FUNNEL
  /// push (which only pings the phone and has a synthetic `gocode-notify-*`
  /// id), an IDE-LAUNCHED loop is a REAL server-side conversation with a real
  /// id — so it deep-links into that conversation / Autopilot view, never
  /// Home. Null on every app-launched / legacy push.
  final String? origin;

  /// Optional `data.ide` — the free-text IDE label an `ide-launch` loop was
  /// fired from (`"cursor"` / `"claude_code"` / `"opencode"` / …). Drives the
  /// `Autopilot (from <IDE>)` banner copy. Null when [origin] is not
  /// `ide-launch` or no label was sent.
  final String? ide;

  /// True when this push is a SERVER-SIDE loop launched from a desktop IDE
  /// (`origin == "ide-launch"`) that carries a REAL (non-synthetic)
  /// conversation id. These are first-class in-app conversations — they must
  /// deep-link into the conversation / Autopilot view, NOT be mistaken for an
  /// external-IDE funnel push and bounced Home (PRD §5 #3). A server-forced
  /// origin label can never ride a phantom `gocode-notify-*` id.
  bool get isIdeLaunchedLoop =>
      origin == 'ide-launch' && !isSyntheticConversationId(conversationId);

  /// True when this push is an EXTERNAL IDE/funnel event (Cursor /
  /// Claude Code / OpenCode / a `loop_*` kind) rather than an in-app
  /// GoCode conversation. Drives routing: IDE notifications open the
  /// project (or Home), never a phantom in-app chat. The `loop_*` kinds
  /// are always external; otherwise we key off a non-`gocode` source.
  ///
  /// An IDE-LAUNCHED server loop ([isIdeLaunchedLoop]) is explicitly NOT
  /// external even when its `source` is an IDE name — it has a real
  /// conversation behind it, so it routes to that conversation, not Home.
  bool get isExternalIde =>
      !isIdeLaunchedLoop &&
      (kind == PushNotificationKind.loopCompleted ||
          kind == PushNotificationKind.loopHalted ||
          (source != null && source != 'gocode' && source != 'manual'));

  /// Human-readable IDE label for the `Autopilot (from <IDE>)` banner, e.g.
  /// `"cursor"` → "Cursor". Reuses [sourceLabelFor] so the IDE-name mapping
  /// stays in one place. Null when no [ide] label was sent.
  String? get ideLabel => sourceLabelFor(ide);

  /// Human-readable source label for the title prefix. `"gocode"` →
  /// "GoCode"; IDE sources map to their brand name; anything else
  /// title-cases the raw token. Null when no source was sent (legacy).
  String? get sourceLabel => sourceLabelFor(source);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PushNotification &&
          other.conversationId == conversationId &&
          other.kind == kind &&
          other.title == title &&
          other.body == body &&
          other.source == source &&
          other.project == project &&
          other.autopilot == autopilot &&
          other.ideChatId == ideChatId &&
          other.origin == origin &&
          other.ide == ide);

  @override
  int get hashCode => Object.hash(
        conversationId,
        kind,
        title,
        body,
        source,
        project,
        autopilot,
        ideChatId,
        origin,
        ide,
      );

  @override
  String toString() =>
      'PushNotification(conversationId: $conversationId, kind: $kind, '
      'title: $title, body: $body, source: $source, project: $project, '
      'autopilot: $autopilot, ideChatId: $ideChatId, origin: $origin, '
      'ide: $ide)';
}

/// Map a raw `data.source` token to a display brand name for the
/// notification title prefix. Top-level so [decodeRemoteMessage] and the
/// `PushNotification.sourceLabel` getter share one source of truth and
/// unit tests can exercise it directly.
String? sourceLabelFor(String? source) {
  if (source == null || source.trim().isEmpty) return null;
  switch (source.trim().toLowerCase()) {
    case 'gocode':
      return 'GoCode';
    case 'cursor':
      return 'Cursor';
    case 'claude_code':
    case 'claude':
      return 'Claude';
    case 'opencode':
      return 'OpenCode';
    case 'ralph':
      return 'Ralph';
    case 'homer':
      return 'Homer';
    case 'manual':
      return null; // generic manual send — no brand prefix
    default:
      // Title-case an unknown token defensively so a new server source
      // still renders something sensible.
      final t = source.trim();
      return t[0].toUpperCase() + t.substring(1);
  }
}

/// The "Send test push" failure copy shown ONLY when the active service is
/// the [StubPushNotificationService] — i.e. `Firebase.initializeApp` either
/// was never wired (an unconfigured platform: iOS / web / desktop) or failed
/// at launch on Android and `main()` fell back to the stub (see
/// `main.dart::_initializeFirebase`). It deliberately names the *reason*
/// (push needs Firebase, which isn't set up on this build/device) instead of
/// the old generic "not available on this device" string, so a user hitting
/// the button on a fell-back build gets an actionable explanation rather than
/// a dead end. The real [FirebasePushNotificationService] never returns this
/// message — its failure paths are server-decoded HTTP results or
/// "Could not reach the server.". A unit test asserts that stub-only
/// invariant so the copy can't silently leak into the real path.
const String kStubPushUnavailableMessage =
    'Push isn’t set up on this build — notifications need Firebase, which '
    'isn’t configured on this device.';

/// Error wrapper so callers can surface a SnackBar / inline banner
/// without having to catch `PlatformException` or
/// `firebase_messaging`'s own error types. Mirrors the
/// [PickedAttachment]-error wrappers from sibling services.
class PushNotificationException implements Exception {
  PushNotificationException(this.message);
  final String message;
  @override
  String toString() => 'PushNotificationException: $message';
}

/// Outcome of [PushNotificationService.sendTestNotification] — the
/// decoded `POST /api/v1/push/device-tokens/test` response so the
/// settings "Send test notification" button can tell the user exactly
/// what happened (a push went out, FCM isn't configured server-side, or
/// the request failed) without scraping logs.
@immutable
class PushTestResult {
  const PushTestResult({
    required this.ok,
    required this.sent,
    required this.fcmEnabled,
    this.message,
  });

  /// The server accepted the request and attempted a send. False when
  /// the call failed (network / non-2xx) or the platform has no push.
  final bool ok;

  /// How many registered device tokens the server attempted to send to
  /// for this account. `0` means "enabled but no devices registered".
  final int sent;

  /// Whether the server has FCM configured
  /// (`FIREBASE_SERVICE_ACCOUNT_JSON_PATH` present). When false the
  /// server degraded to a logged no-op — a test push cannot arrive even
  /// though the endpoint returned 200.
  final bool fcmEnabled;

  /// Human-readable note on a failure path (HTTP error / unavailable
  /// platform), or null on the happy path.
  final String? message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PushTestResult &&
          other.ok == ok &&
          other.sent == sent &&
          other.fcmEnabled == fcmEnabled &&
          other.message == message);

  @override
  int get hashCode => Object.hash(ok, sent, fcmEnabled, message);

  @override
  String toString() => 'PushTestResult(ok: $ok, sent: $sent, '
      'fcmEnabled: $fcmEnabled, message: $message)';
}

/// Public surface the app talks to. The [PushNotificationListener]
/// mounted under [GoCodeApp] is the only consumer of
/// [incomingMessages]; the auth controller (future iter) calls
/// [registerDeviceTokenWithServer] after each sign-in; the
/// chat-events controller (future iter) calls
/// [subscribeToConversation] when it starts a new chat.
abstract class PushNotificationService {
  /// Request permission to show push notifications. Idempotent —
  /// callers can invoke at every app launch; the underlying plugin
  /// will short-circuit if the user has already answered. Returns
  /// the current status either way.
  Future<PushPermissionStatus> requestPermission();

  /// Read the FCM device token for this install, or null if the
  /// plugin hasn't bootstrapped yet / permission was denied.
  Future<String?> getDeviceToken();

  /// Stream of decoded push payloads. Fires both when the app is
  /// foregrounded (the OS hands the payload to the in-process
  /// plugin) AND when the user taps a system notification while
  /// the app was backgrounded (cold-start or warm-start, both
  /// surface through this stream by the time the listener mounts).
  Stream<PushNotification> get incomingMessages;

  /// Subscribe this device to a per-conversation FCM topic so the
  /// server-side `Stop` hook can fan out a push to every device
  /// that's "interested" in this chat. PRD §7.4 names per-chat
  /// topics implicitly via "your agent finished" — a global topic
  /// is too noisy for a multi-conversation user.
  Future<void> subscribeToConversation(String conversationId);

  /// Mirror of [subscribeToConversation] — fire-and-forget on
  /// chat archive / explicit unsubscribe.
  Future<void> unsubscribeFromConversation(String conversationId);

  /// POST the device token to the OpenHands server so the
  /// server-side `Stop` hook knows which token to FCM-send to.
  /// The endpoint is `/api/v1/push/device-tokens` (server-side
  /// patch, future tracker line); this method ships the body
  /// shape today so the wire-up is one swap-line when the
  /// endpoint lands.
  Future<void> registerDeviceTokenWithServer({
    required Dio dio,
    required String? jwt,
  });

  /// Tell the server to forget this device's FCM token — used on
  /// sign-out so a logged-out device stops receiving the previous
  /// account's "your agent finished" pushes. Hits the SAME endpoint
  /// (`POST /api/v1/push/device-tokens`) with `unregister: true`; the
  /// server deletes the `(user_id_from_jwt, token)` row. The [jwt] must
  /// be the OUTGOING account's JWT — at sign-out the active-account
  /// pointer is already cleared, so the caller passes it explicitly
  /// rather than relying on the auth interceptor.
  Future<void> unregisterDeviceTokenFromServer({
    required Dio dio,
    required String? jwt,
  });

  /// Wire FCM token rotation so the server's send-list stays fresh. The
  /// device token is rotated periodically by FCM (~weekly, plus on
  /// reinstall / data-clear); every rotation must re-POST the new token
  /// via [registerDeviceTokenWithServer]. Called once from the
  /// post-sign-in flow ([FcmLifecycleCoordinator.onSignedIn]) so it knows
  /// which [Dio] / JWT to use, and the returned [StreamSubscription] is
  /// cancelled on sign-out / teardown. On platforms without a real FCM
  /// token (the stub) this returns a live-but-silent subscription that
  /// never fires, so the caller can store + cancel it without a
  /// Firebase-vs-stub branch.
  StreamSubscription<String> wireTokenRefresh({
    required Dio Function() dioBuilder,
    required String? Function() jwtBuilder,
  });

  /// Fire a one-tap end-to-end test push: `POST /api/v1/push/device-tokens/test`
  /// asks the server to send a "PocketHands test push" to every device
  /// token registered for the caller (JWT `sub`). Used by the settings
  /// "Send test notification" button to verify the FCM wiring without a
  /// real agent run. Returns a [PushTestResult] decoded from the server
  /// response (`{ok, sent, fcm_enabled}`); never throws — failures map to
  /// `ok: false` with a [PushTestResult.message].
  Future<PushTestResult> sendTestNotification({
    required Dio dio,
    required String? jwt,
  });
}

/// Production stub. Returns [PushPermissionStatus.notDetermined]
/// from [requestPermission], null from [getDeviceToken], an empty
/// broadcast stream from [incomingMessages], no-op
/// subscribe / unsubscribe / register. See file header for why.
@visibleForTesting
class StubPushNotificationService implements PushNotificationService {
  StubPushNotificationService();

  // Broadcast so multiple listeners (none today, possibly the
  // listener + a future settings-screen "test push" subscriber)
  // don't fight over a single-subscription stream.
  final StreamController<PushNotification> _controller =
      StreamController<PushNotification>.broadcast();

  @override
  Future<PushPermissionStatus> requestPermission() async {
    // Real impl path: `FirebaseMessaging.instance.requestPermission()`
    // then translate `AuthorizationStatus.{authorized,provisional}`
    // → granted, `.denied` → denied, `.notDetermined` →
    // notDetermined. Until then we report "haven't asked" so the
    // OS doesn't believe permission was decided one way or the
    // other.
    return PushPermissionStatus.notDetermined;
  }

  @override
  Future<String?> getDeviceToken() async {
    // Real impl path: `FirebaseMessaging.instance.getToken()`.
    // Returns null until then so callers branch into "no FCM yet"
    // without crashing.
    return null;
  }

  @override
  Stream<PushNotification> get incomingMessages => _controller.stream;

  @override
  Future<void> subscribeToConversation(String conversationId) async {
    // Real impl path:
    //   await FirebaseMessaging.instance
    //       .subscribeToTopic('conversations.$conversationId');
    // Today a no-op so callers don't crash.
  }

  @override
  Future<void> unsubscribeFromConversation(String conversationId) async {
    // Real impl path:
    //   await FirebaseMessaging.instance
    //       .unsubscribeFromTopic('conversations.$conversationId');
    // Today a no-op so callers don't crash.
  }

  @override
  Future<void> registerDeviceTokenWithServer({
    required Dio dio,
    required String? jwt,
  }) async {
    // Real impl path: POST `/api/v1/push/device-tokens` with the
    // body shape below. Server endpoint is a future server-side
    // tracker line ("Server-side: add a `Stop`-event hook ..."),
    // so we don't actually fire the request today — but the
    // body-shape decision is made here so the future swap is
    // mechanical.
    //
    //   await dio.post('/api/v1/push/device-tokens',
    //     options: Options(headers: jwt == null
    //         ? null
    //         : {'Authorization': 'Bearer $jwt'}),
    //     data: {
    //       'token': await getDeviceToken(),
    //       'platform': Theme.of(context).platform.name,
    //       // The server uses `app_install_id` to dedup tokens
    //       // across re-installs of the same app on the same
    //       // device-id; future-proofs token churn.
    //       'app_install_id': await _installId(),
    //     });
  }

  @override
  Future<void> unregisterDeviceTokenFromServer({
    required Dio dio,
    required String? jwt,
  }) async {
    // Real impl path: POST `/api/v1/push/device-tokens` with
    // `unregister: true`. A no-op here so sign-out on a Firebase-less
    // platform (iOS / web / the stub default) doesn't crash.
  }

  @override
  StreamSubscription<String> wireTokenRefresh({
    required Dio Function() dioBuilder,
    required String? Function() jwtBuilder,
  }) {
    // The stub has no FCM token and never rotates one, so there is
    // nothing to keep fresh. Hand back a live-but-silent subscription
    // (an empty stream completes immediately and never emits) so the
    // coordinator can store + cancel it uniformly. The real
    // token-rotation listener lives in
    // [FirebasePushNotificationService.wireTokenRefresh].
    return const Stream<String>.empty().listen((_) {});
  }

  @override
  Future<PushTestResult> sendTestNotification({
    required Dio dio,
    required String? jwt,
  }) async {
    // The stub is the production default on platforms without a
    // configured Firebase project (iOS / web / desktop). Those installs
    // have no FCM token, so they never registered one with the server —
    // a test push could not arrive. Report `fcmEnabled: false` so the
    // settings button surfaces a clear, actionable reason
    // ([kStubPushUnavailableMessage] — "push needs Firebase, which isn't
    // set up on this build/device") instead of firing a request that can't
    // succeed. The real POST lives in
    // [FirebasePushNotificationService.sendTestNotification].
    return const PushTestResult(
      ok: false,
      sent: 0,
      fcmEnabled: false,
      message: kStubPushUnavailableMessage,
    );
  }

  /// Test hook — push a fake payload through the stream so
  /// integration tests can exercise the listener's full code
  /// path without touching a real Firebase SDK.
  @visibleForTesting
  void emitForTest(PushNotification notification) {
    _controller.add(notification);
  }

  /// Test hook — close the stream so listeners' onDone
  /// branches can be verified.
  @visibleForTesting
  Future<void> closeForTest() => _controller.close();
}

/// Riverpod-injectable singleton — overridden by widget tests to
/// inject a deterministic fake (same pattern as
/// `shareIntakeServiceProvider` / `clipboardImageServiceProvider`).
final pushNotificationServiceProvider = Provider<PushNotificationService>((
  ref,
) {
  final service = StubPushNotificationService();
  ref.onDispose(service.closeForTest);
  return service;
});

/// Active foreground conversation id, or null when no chat screen
/// is open. The `ChatScreen`'s `initState` / `dispose` set / clear
/// this. The [PushNotificationListener] reads it before deciding
/// whether to route to the chat (PRD §9 suppress-when-foregrounded
/// rule).
final foregroundedConversationIdProvider = StateProvider<String?>(
  (ref) => null,
);

/// The most recent OS push-permission outcome for this session, or
/// `null` before the first [PushNotificationService.requestPermission]
/// call has resolved (Phase 7 tracker line: "Android 13+
/// POST_NOTIFICATIONS runtime permission prompt at a sensible moment —
/// first sign-in … not cold launch — handle denial gracefully").
///
/// Written by [FcmLifecycleCoordinator.onSignedIn] (the "ask at first
/// sign-in" moment, NOT in `main()`'s cold-launch path) with whatever
/// `requestPermission()` returned, and re-written by the
/// `PushPermissionBanner`'s "Enable" re-request. The banner watches
/// this and surfaces a "notifications are off" nudge only while the
/// value is [PushPermissionStatus.denied]; on `granted` /
/// `notDetermined` / `null` it collapses to nothing.
final pushPermissionStatusProvider =
    StateProvider<PushPermissionStatus?>((ref) => null);

/// Mirror of `ChatScreen.routeName` kept here to avoid a cyclic
/// import (chat_screen depends on this file's
/// [foregroundedConversationIdProvider]; importing chat_screen
/// back here just for the route name would form a pointless
/// cycle). A guard test asserts the two strings stay in sync.
const String kChatRouteName = 'chat';

/// Mirror of `RalphDashboardScreen.routeName` kept here for the same
/// cycle-avoidance reason as [kChatRouteName] — the deep-link router
/// routes `ralph_halted` pushes to the Ralph dashboard without
/// importing the screen. A guard test asserts the two strings stay in
/// sync.
const String kRalphDashboardRouteName = 'ralph-dashboard';

/// Mirror of `RalphProgressScreen.routeName` kept here for the same
/// cycle-avoidance reason. The deep-link router may route some push kinds
/// to the progress report screen. A guard test asserts the two strings
/// stay in sync.
const String kRalphProgressRouteName = 'ralph-progress';

/// Mirror of the `'home'` route name (see `app.dart`). External IDE /
/// funnel notifications (`loop_*` kinds, or any non-`gocode` source)
/// have a SYNTHETIC `gocode-notify-<uuid>` conversation id with no real
/// in-app chat behind it — routing them to the chat screen 500s
/// ("Couldn't load messages — HTTP 500"). They route HOME instead: the
/// detailed body already says what happened on the user's computer, and
/// the funnel `project` field is a bare folder name (not the `owner/repo`
/// the project-detail route needs), so Home is the safe, correct landing.
///
/// FUTURE (paywalled — see `docs/FUTURE_PRD_IDE_CHAT_LINK.md`): when the
/// "link IDE chats" feature ships, an IDE notification carrying a linked
/// conversation id will deep-link to the read-only mirrored transcript
/// instead of Home. Gated behind a subscription; open to all during beta.
const String kHomeRouteName = 'home';

/// Mirror of `ExternalIdeChatScreen.routeName` kept here for the same
/// cycle-avoidance reason as the other route-name mirrors. The deep-link
/// router routes an external-IDE push that carries a linked `ide_chat_id`
/// (FUTURE_PRD_IDE_CHAT_LINK) to the read-only synced-transcript viewer. A
/// guard test asserts the two strings stay in sync.
const String kIdeChatRouteName = 'ide-chat';

/// True when [conversationId] is a SYNTHETIC id that has no real in-app
/// chat behind it, so deep-linking to the chat screen would open a phantom
/// "No messages yet / Waiting for the agent" screen (or 500).
///
/// Two synthetic shapes exist:
///   * `pockethands-fcm-test-<uuid>` — the server's "Send test push" probe
///     (`routes.py::test_device_token`). A *test* notification must never
///     navigate to a fake chat — tapping it should just land Home.
///   * `gocode-notify-<uuid>` — the external-IDE/funnel synthetic id (also
///     guarded by [PushNotification.isExternalIde], but this is a
///     belt-and-braces check in case a funnel push arrives without a
///     `source` field on a legacy CLI).
///
/// Centralised + top-level so it's unit-testable without the router.
bool isSyntheticConversationId(String conversationId) {
  final id = conversationId.trim();
  return id.startsWith('pockethands-fcm-test-') ||
      id.startsWith('gocode-notify-');
}

/// Parse a deep-link URI of the form `oh://conversations/<id>` into
/// just the conversation id, or null when the URI doesn't match.
/// Lives at top-level so it's exhaustively unit-testable without
/// pulling in the listener or router infrastructure.
String? parseConversationIdFromDeepLink(String raw) {
  if (raw.trim().isEmpty) return null;
  final Uri uri;
  try {
    uri = Uri.parse(raw.trim());
  } on FormatException {
    return null;
  }
  // The scheme is registered as `oh` (iter-2 onboarding wizard
  // added `<intent-filter android:scheme="oh"/>` and
  // `CFBundleURLSchemes:[oh]`). Anything else is foreign.
  if (uri.scheme != 'oh') return null;
  // Path-style: `oh://conversations/<id>`. `host` is
  // `conversations`, `pathSegments` is `[<id>]`. Reject when id
  // is missing or empty.
  if (uri.host != 'conversations') return null;
  if (uri.pathSegments.length != 1) return null;
  final id = uri.pathSegments.single;
  if (id.isEmpty) return null;
  return id;
}

/// Decode a `POST /api/v1/push/device-tokens/test` HTTP response into a
/// [PushTestResult]. Kept top-level + free of any `firebase_messaging`
/// import so the decode logic is exhaustively unit-testable on a host
/// without the Firebase SDK (same rationale as
/// [parseConversationIdFromDeepLink] / `decodeRemoteMessage`). The live
/// [FirebasePushNotificationService.sendTestNotification] does the POST
/// then hands the `(statusCode, body)` here.
///
/// The server returns `{ok, sent, fcm_enabled, test_conversation_id}` on
/// 2xx. Anything else (non-2xx, or a body that isn't a JSON object) maps
/// to an `ok: false` result carrying the HTTP code.
///
/// Public (not `@visibleForTesting`) because the production
/// [FirebasePushNotificationService.sendTestNotification] in a sibling
/// file calls it after the POST.
PushTestResult decodeTestPushResponse(int statusCode, Object? data) {
  if (statusCode < 200 || statusCode >= 300 || data is! Map) {
    return PushTestResult(
      ok: false,
      sent: 0,
      fcmEnabled: false,
      message: 'Server returned HTTP $statusCode.',
    );
  }
  return PushTestResult(
    ok: data['ok'] == true,
    sent: (data['sent'] as num?)?.toInt() ?? 0,
    fcmEnabled: data['fcm_enabled'] == true,
  );
}

/// App-root listener for incoming push payloads. Mounted under
/// [GoCodeApp] so it's alive for the whole session. On each
/// emit:
///   1. If the payload's conversation matches
///      [foregroundedConversationIdProvider], suppress (PRD §9).
///   2. Otherwise deep-link via [_deepLinkPush] — reset the stack to Home
///      then PUSH the target (chat / dashboard / ide-chat) on top, so the
///      deep-linked screen always has a back button and the device back
///      gesture returns Home instead of exiting the app.
///
/// The widget renders [child] unchanged; it's a pure side-effect
/// host. Mount it once at the root of the app tree.
class PushNotificationListener extends ConsumerStatefulWidget {
  const PushNotificationListener({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<PushNotificationListener> createState() =>
      _PushNotificationListenerState();
}

class _PushNotificationListenerState
    extends ConsumerState<PushNotificationListener> {
  StreamSubscription<PushNotification>? _sub;

  @override
  void initState() {
    super.initState();
    final service = ref.read(pushNotificationServiceProvider);
    _sub = service.incomingMessages.listen(_onPush);
  }

  /// Deep-link to [routeName] in a way that ALWAYS leaves a back affordance.
  ///
  /// ROOT-CAUSE FIX (2026-06-04): every deep-link used to call
  /// `router.goNamed(...)`, but go_router's `go`/`goNamed` *replaces* the
  /// entire navigation stack. So tapping a push (or the app processing one on
  /// resume) landed the user on a chat / dashboard with **no back button**,
  /// and the device back gesture then **exited the app** (empty stack). The
  /// user hit exactly this — "opened a chat page with no back button, pressed
  /// back and it closed the app".
  ///
  /// The fix: reset the stack to Home first (`go(home)`), then `push` the
  /// target on top. Home is cheap to (re)build and is the universal safe
  /// landing, so the target now always has Home underneath it → a real back
  /// button that returns Home, and the device back gesture can never exit the
  /// app from a deep-linked screen.
  void _deepLinkPush(
    GoRouter router,
    String routeName, {
    Map<String, String> pathParameters = const {},
  }) {
    router.goNamed(kHomeRouteName);
    router.pushNamed(routeName, pathParameters: pathParameters);
  }

  void _onPush(PushNotification push) {
    if (!mounted) return;
    final router = ref.read(goRouterProvider);

    // T2.1: invalidate synced chats provider on any push so fresh synced
    // transcripts appear immediately at the top of Recent chats instead of
    // waiting for the 2-min background poll. This fires for all push kinds
    // (IDE syncs, agent finished, etc.) — it's a no-op if no synced chats
    // are loaded, but the cost is negligible.
    try {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      ref.invalidate(homeSyncedIdeChatsProvider(baseUrl));
    } catch (_) {
      // If the provider isn't available in this context (e.g., during
      // app startup before homeBody mounts), silently skip — the next
      // background refresh will pick it up anyway.
    }

    // ralph_completed / ralph_advanced route to the conversation (chat) so
    // the user lands on the finished/advanced loop transcript. (Superseded
    // the earlier "route to the Ralph dashboard" behavior in the T12
    // IDE-launch work — a completion/advance push, including one launched
    // from a desktop IDE with `origin: ide-launch`, deep-links into the
    // launched loop's conversation, not the analytics dashboard.) Foreground
    // suppression still applies: if the user is already viewing that exact
    // chat there's nothing to route.
    if (push.kind == PushNotificationKind.ralphCompleted ||
        push.kind == PushNotificationKind.ralphAdvanced) {
      final foregrounded = ref.read(foregroundedConversationIdProvider);
      if (foregrounded == push.conversationId) {
        return;
      }
      _deepLinkPush(
        router,
        kChatRouteName,
        pathParameters: {'id': push.conversationId},
      );
      return;
    }

    // `ralph_halted` routes to the Ralph dashboard for the loop (the
    // user needs the queue/stop/PRD affordances, not the chat). The
    // dashboard is a different screen from the chat, so PRD §9
    // foreground-suppression (keyed on the *chat* conversation id)
    // does not apply — a halted loop must always surface.
    if (push.kind == PushNotificationKind.ralphHalted) {
      _deepLinkPush(
        router,
        kRalphDashboardRouteName,
        pathParameters: {'projectId': push.conversationId},
      );
      return;
    }

    // `ralph_question` routes to the conversation where the inline
    // QuestionCard renders (Phase 5). The roof banner (Deliverable 4)
    // will be present so the user can jump to analytics if desired.
    if (push.kind == PushNotificationKind.ralphQuestion) {
      final foregrounded = ref.read(foregroundedConversationIdProvider);
      if (foregrounded == push.conversationId) {
        // Already viewing this conversation; suppress.
        return;
      }
      _deepLinkPush(
        router,
        kChatRouteName,
        pathParameters: {'id': push.conversationId},
      );
      return;
    }

    // DELIVERABLE 5: loop_completed / loop_halted (external / local loops)
    // route to the local-loop summary page if available; fall back to the
    // project. These are NOT Ralph dashboard — they're external agent loops
    // that have a best-effort summary snapshot on the server.
    if (push.kind == PushNotificationKind.loopCompleted ||
        push.kind == PushNotificationKind.loopHalted) {
      // FUTURE: when LocalLoopSummaryScreen lands, route here:
      //   _deepLinkPush(router, kLocalLoopSummaryRouteName,
      //       pathParameters: {'repoKey': push.project ?? ''});
      // For now, fall back to the project if available, else Home.
      if (push.project != null && push.project!.isNotEmpty) {
        _deepLinkPush(
          router,
          'project',
          pathParameters: {'name': push.project!},
        );
        return;
      }
      router.goNamed(kHomeRouteName);
      return;
    }

    // EXTERNAL IDE / funnel notification (Cursor / Claude Code / OpenCode).
    // Its `conversationId` is a synthetic `gocode-notify-<uuid>` with NO
    // real in-app chat behind it, so routing to the chat screen would 500
    // ("Couldn't load messages — HTTP 500"). Route HOME instead — the
    // detailed body already says what happened. This is the fix for the
    // phantom-chat 500 the user hit tapping a test push.
    if (push.isExternalIde) {
      // FUTURE_PRD_IDE_CHAT_LINK — if the IDE notification carries a linked
      // synced-transcript id (the optional @trygocode/sync companion is
      // enabled), deep-link straight to the read-only viewer for THAT chat so
      // the user lands exactly where they left off. Otherwise fall back to
      // Home (the safe landing for a phantom `gocode-notify-<uuid>` chat).
      final ideChatId = push.ideChatId;
      if (ideChatId != null && ideChatId.trim().isNotEmpty) {
        _deepLinkPush(
          router,
          kIdeChatRouteName,
          pathParameters: {'id': ideChatId.trim()},
        );
        return;
      }
      router.goNamed(kHomeRouteName);
      return;
    }

    // All other kinds — chat `finished` / `error` / `awaiting_input`
    // (unchanged) and the auto-push `git_conflict` (PRD §4) — open the
    // conversation. `git_conflict` opens the chat where the
    // `GitConflictBannerHost` (already mounted in `ChatScreen`) fetches the
    // persisted conflict record and surfaces the Acknowledge / AI-Solve
    // banner — so simply routing to the conversation is all that's needed.
    // Foreground suppression still applies: if the user is already in that
    // exact chat the banner is already on screen, so there's nothing to route.
    // SYNTHETIC-ID GUARD (2026-06-04): the server's "Send test push" probe
    // (`pockethands-fcm-test-<uuid>`) and legacy funnel pushes
    // (`gocode-notify-<uuid>` with no `source`) have NO real chat behind
    // them. Routing to the chat screen would open a phantom
    // "No messages yet / Waiting for the agent" page (or 500). A *test*
    // notification in particular must never navigate to a fake chat — so we
    // land Home instead (the notification body already says what happened).
    if (isSyntheticConversationId(push.conversationId)) {
      router.goNamed(kHomeRouteName);
      return;
    }

    final foregrounded = ref.read(foregroundedConversationIdProvider);
    if (foregrounded == push.conversationId) {
      // PRD §9: "Push notification fires for a chat the user is
      // already viewing — Suppress (the chat screen is
      // foregrounded, no need)." Drop the route so the user's
      // current scroll position / composer text aren't churned.
      return;
    }
    // Route name kept as a string literal to break the cyclic
    // import that would otherwise form (chat_screen imports this
    // file for the foreground provider, and importing
    // chat_screen back here for `ChatScreen.routeName` is a
    // pointless circular hop). The route name is asserted by
    // `chat_screen_routeName_matches_listener_constant_test` so
    // a future rename can't silently drift.
    _deepLinkPush(
      router,
      kChatRouteName,
      pathParameters: {'id': push.conversationId},
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _sub = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
