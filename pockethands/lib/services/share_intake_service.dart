// ShareIntakeService — abstraction over "another app shared an
// image into PocketHands" (PRD §7.8 "share sheet target" + the
// M7 tracker line "Share-sheet target for images (see §7.8)").
//
// What this service does:
//   - Exposes a `Stream<List<PickedAttachment>> incomingImages` of
//     image batches received from the OS share-sheet **while the
//     app is running** (e.g. user is in PocketHands' chat list,
//     switches to Photos, taps Share → PocketHands, returns).
//   - Exposes `initialImages()` — the image batch the app was
//     **launched with** when the OS routed a cold-start share
//     intent to us (Android `ACTION_SEND` with `image/*` + iOS
//     share extension hand-off). Returned exactly once per app
//     launch; subsequent calls return an empty list.
//   - Reuses the [PickedAttachment] value type that the
//     image-picker / clipboard-paste flows already emit, so the
//     composer's `addAttachment` code path is **identical** for
//     every image source (camera, gallery, clipboard, share-in).
//     One state machine, one preview row, one optimistic-bubble
//     path. The "Pick a chat or start new" intake screen
//     (`features/share_intake/share_intake_screen.dart`) is the
//     only new UI surface — once the user picks a destination,
//     everything downstream reuses the composer's existing
//     image-attachment machinery.
//
// What this service does NOT do (deliberate scope cuts):
//   - Non-image shares (text, URL, video). PRD §7.8 explicitly
//     scopes this M7 line to images. A future tracker line can
//     add a text-share path that pre-fills the composer textbox
//     instead of staging an attachment.
//   - Multi-target share UX (Cursor-style "share to multiple
//     chats at once"). One destination per share invocation;
//     the user can re-share to add to another chat.
//   - Server-side fan-out. We just stage the bytes locally; the
//     existing send-message flow uploads them inline as a
//     data-URL image part (PRD §4.2).
//   - Permission management. iOS share extensions inherit
//     temporary file-system permissions from the host app and
//     Android `ACTION_SEND` extras carry the bytes / content://
//     URI directly. Nothing for us to ask the user.
//
// Concrete impl notes (and why the system impl currently emits
// nothing — same pattern as `ClipboardImageService`):
//   - The PRD's reference path uses `receive_sharing_intent`
//     (pub.dev) on Android and a dedicated Share Extension target
//     on iOS. Both require platform-side native code that the
//     Flutter sandbox driving this codebase cannot wire up:
//       * Android: needs a new `MediaSharingActivity` registered
//         in `AndroidManifest.xml` AND the `receive_sharing_intent`
//         plugin's MethodChannel — pubspec addition only is not
//         enough on its own to translate the intent to a
//         well-typed Dart `SharedMediaFile` until a real `flutter
//         pub get` runs against a host that can fetch the plugin.
//       * iOS: needs a separate Share Extension target in the
//         Xcode project (`Share.appex`) with `NSExtensionAttributes
//         > NSExtensionActivationRule > NSExtensionActivationSupports
//         ImageWithMaxCount = N`. Adding an Xcode target requires
//         either an Xcode-driven `pbxproj` mutation or the
//         flutter_share_handler scaffolding script — both depend
//         on a working iOS toolchain (Xcode / xcrun) which isn't
//         present in the Ralph sandbox.
//   - This file therefore ships the full abstraction surface
//     (interface + Riverpod provider + value-type plumbing) but
//     the production [SystemShareIntakeService] implementation
//     is a no-op stub that emits no images and returns no initial
//     images. The Android manifest intent-filter IS registered
//     (manifest changes are toolchain-free) so the OS *will* hand
//     incoming image shares to MainActivity — they just get
//     dropped on the Dart side until a follow-up iter swaps the
//     stub for a `receive_sharing_intent`-backed impl. The
//     intake screen, navigation wiring, error paths, and tests
//     will all still apply — only the two method bodies need
//     filling in.
//
// Why the abstraction (not inlining `receive_sharing_intent`):
//   - Same reason as `ImageAttachmentService` /
//     `FileAttachmentService` / `ClipboardImageService`: widget
//     tests run on a host that has no working share-intent
//     plugin and no way to seed an OS-level share from Dart.
//     Tests inject a deterministic fake via the provider and
//     drive both the `initialImages()` cold-start path and the
//     `incomingImages` warm-share path without ever touching
//     native code. Identical pattern to the other three
//     attachment services so the cross-cutting share-intake
//     wiring's call-sites look uniform.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'image_attachment_service.dart';

/// Public surface the rest of the app talks to.
///
/// The runtime contract:
///   - [initialImages] returns the batch of images that launched
///     the app via a cold-start share intent. Implementations
///     MUST return an empty list on every call after the first
///     so a router redraw doesn't re-stage the same images.
///   - [incomingImages] is a broadcast `Stream` so multiple
///     listeners (the router redirect AND any future "active
///     share toast" widget) can subscribe without consuming each
///     other's events. Implementations MUST keep the stream
///     open for the lifetime of the app — closing it would
///     prevent late subscribers from seeing future shares.
abstract class ShareIntakeService {
  /// The batch of images the app was cold-started with via a
  /// share intent. Returned exactly once per app launch; later
  /// calls (e.g. after the router rebuilds) MUST return an empty
  /// list so the share-intake screen doesn't re-trigger.
  Future<List<PickedAttachment>> initialImages();

  /// A broadcast stream of share batches received while the app
  /// is already running. Each emission is one OS-level share
  /// invocation, which may carry one or more images (Android
  /// `ACTION_SEND_MULTIPLE`, iOS share extension multi-pick).
  Stream<List<PickedAttachment>> get incomingImages;
}

/// Error wrapper so the share-intake controller can surface a
/// readable SnackBar without leaking PlatformException internals.
/// Mirrors [ImageAttachmentException] / [ClipboardImageException]
/// for parity. Currently only the test fakes throw this — the
/// stub system impl is a no-op — but the typed surface is in
/// place so a follow-up iter doesn't have to retrofit it.
class ShareIntakeException implements Exception {
  ShareIntakeException(this.message);
  final String message;
  @override
  String toString() => 'ShareIntakeException: $message';
}

/// Production impl. Currently a stub that returns no images and
/// emits nothing — see the file header for why (the
/// `receive_sharing_intent` plugin needs platform-side native
/// code and an iOS Share Extension target that the Ralph sandbox
/// can't generate). The Android manifest intent-filter that
/// makes the app *appear* in another app's share sheet IS
/// registered, so this is "the door is wired, the doorman isn't
/// yet". A follow-up iter on a host with the right toolchain
/// swaps the body of [initialImages] / [incomingImages] for
/// real plugin calls; everything downstream (router redirect,
/// intake screen, composer hand-off) already works because the
/// tests drive it via the [ShareIntakeService] interface.
@visibleForTesting
class SystemShareIntakeService implements ShareIntakeService {
  SystemShareIntakeService();

  // A single broadcast controller, never closed, so late
  // subscribers (e.g. the router redirect listener that mounts
  // after onboarding completes) still see future shares. We
  // never call [_controller.add] in the stub — but the typed
  // surface is in place for the follow-up impl to use.
  final StreamController<List<PickedAttachment>> _controller =
      StreamController<List<PickedAttachment>>.broadcast();

  @override
  Future<List<PickedAttachment>> initialImages() async {
    // TODO(pockethands): When the platform plugin lands, replace
    // this with something roughly like:
    //
    //   final media = await ReceiveSharingIntent.instance
    //       .getInitialMedia();
    //   // Drain so subsequent calls return empty.
    //   await ReceiveSharingIntent.instance.reset();
    //   return _toAttachments(media.where((m) =>
    //       m.type == SharedMediaType.image));
    //
    // Until then we report "nothing was shared at launch".
    return const <PickedAttachment>[];
  }

  @override
  Stream<List<PickedAttachment>> get incomingImages => _controller.stream;

  // TODO(pockethands): When the platform plugin lands, also
  // subscribe to `ReceiveSharingIntent.instance.getMediaStream()`
  // and forward image-typed payloads to [_controller] here.
}

/// Riverpod-injectable singleton — overridden by widget tests to
/// inject a deterministic fake (same pattern as
/// `imageAttachmentServiceProvider` / `fileAttachmentServiceProvider`
/// / `clipboardImageServiceProvider`).
final shareIntakeServiceProvider = Provider<ShareIntakeService>((ref) {
  return SystemShareIntakeService();
});
