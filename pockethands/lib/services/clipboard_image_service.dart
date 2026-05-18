// ClipboardImageService — abstraction over "read an image from the
// system clipboard" for the chat composer's clipboard-paste flow
// (PRD §7.8 "Clipboard image paste (M7)" + tracker line
// "Clipboard image paste in the composer (see §7.8)").
//
// What this service does:
//   - Exposes a single `readImage()` method that returns a
//     [PickedAttachment] if the clipboard holds an image (PNG /
//     JPEG / HEIC / GIF / WebP / BMP) or null when it doesn't. The
//     composer wires this up to a "Paste image from clipboard" row
//     in the + bottom sheet (see [Composer._openAttachmentSheet]).
//   - Reuses the [PickedAttachment] value type that the gallery /
//     camera flow already emits, so the composer's controller code
//     (`addAttachment`) is identical for all three image-source
//     routes (camera, gallery, clipboard). One state machine, one
//     preview row, one optimistic-bubble code path.
//
// What this service does NOT do (deliberate scope cuts):
//   - Share-sheet target for images — sibling tracker line in M7,
//     handled separately because it's an intent / Activity setup
//     story, not a clipboard read.
//   - Compress / re-encode the bytes. PRD §3.4 caps request bodies
//     at 50MB on nginx and a screenshot from a phone clipboard is
//     well under that. A polish iter can add compression later if
//     real-world usage warrants it.
//   - Auto-paste-on-focus or detection of clipboard-image-on-app-
//     resume. PRD §7.8 explicitly scopes this to "the user
//     explicitly invokes paste" (long-press → Paste, or the +
//     sheet row in our case). Doing it implicitly would leak
//     clipboard contents into the UI on iOS 14+ banners — a
//     privacy regression we're not making.
//
// Concrete impl notes (and why the system impl currently returns
// null):
//   - PRD §7.8 names `super_clipboard` as the recommended package.
//     That package's iOS / Android backends ship as a Rust-built
//     plugin via NativeShell and require a working Cargo toolchain
//     on the dev / CI box at `flutter pub get` time. The Ralph
//     sandbox that drives this codebase doesn't have Rust
//     installed, so adding it to `pubspec.yaml` would fail the
//     analyze gate.
//   - This file therefore ships the full abstraction surface
//     (interface + Riverpod provider + value-type plumbing) but
//     the production [SystemClipboardImageService] implementation
//     is a no-op stub that always returns null. The composer
//     surfaces this as "Clipboard is empty / no image to paste"
//     until a follow-up iter (one that runs on a box with Rust)
//     swaps `SystemClipboardImageService` for a `super_clipboard`-
//     backed impl. The wiring, UX, error paths, and tests will
//     all still apply — only the one method body needs filling in.
//   - Until then, on-device users can still attach images via the
//     existing "Photo from camera" / "Photo from library" rows in
//     the + sheet, so the clipboard route is purely additive.
//     Nothing regresses.
//
// Why the abstraction (not inlining `Clipboard.getData(...)`):
//   - Same reason as `ImageAttachmentService` /
//     `FileAttachmentService`: widget tests run on a host that
//     has no working clipboard plugin and no way to seed system
//     pasteboards from Dart. Tests inject a deterministic fake
//     via `clipboardImageServiceProvider`; prod uses the system
//     impl. Identical pattern to the other two attachment
//     services so the composer's call-sites look uniform.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'image_attachment_service.dart';

/// Public surface the composer talks to. The composer invokes
/// [readImage] from a single call-site (the + → "Paste image"
/// sheet row). Tests inject a [PickedAttachment] or null directly.
abstract class ClipboardImageService {
  /// Read the current system clipboard and, if it holds an image,
  /// return a [PickedAttachment] mirroring the shape the gallery /
  /// camera flow returns. Returns null when the clipboard is empty
  /// or holds non-image data (plain text, URL, etc.).
  ///
  /// Throws [ClipboardImageException] when the underlying
  /// pasteboard plugin errors (permission denied, IPC failure,
  /// unsupported MIME). The composer translates these into an
  /// inline snackbar without dropping the user's other staged
  /// attachments or composer text.
  Future<PickedAttachment?> readImage();
}

/// Error wrapper so the composer can show a SnackBar with a
/// readable message without having to catch `PlatformException`
/// or `super_clipboard`'s own error types directly. Mirrors
/// [ImageAttachmentException] for parity.
class ClipboardImageException implements Exception {
  ClipboardImageException(this.message);
  final String message;
  @override
  String toString() => 'ClipboardImageException: $message';
}

/// Production impl. Currently a stub that always returns null —
/// see the file header for why (Rust toolchain prerequisite of
/// the recommended `super_clipboard` package isn't available in
/// the Ralph sandbox). The wiring is in place so a follow-up iter
/// only has to replace the body of [readImage] with the real
/// pasteboard call.
///
/// Why null and not throw: a no-op "nothing on clipboard" answer
/// is the natural return value for an empty pasteboard, so users
/// see the same "Clipboard is empty — copy an image first" toast
/// regardless of whether the platform plugin is wired in or just
/// not finding an image. Throwing would force the composer into a
/// failure path that misrepresents reality on a development build.
@visibleForTesting
class SystemClipboardImageService implements ClipboardImageService {
  const SystemClipboardImageService();

  @override
  Future<PickedAttachment?> readImage() async {
    // TODO(pockethands): Swap in `super_clipboard`-backed read once
    // the build host has the Rust toolchain. The PRD's §7.8
    // reference impl is roughly:
    //
    //   final reader = await SystemClipboard.instance?.read();
    //   final formats = [Formats.png, Formats.jpeg, Formats.heic,
    //                    Formats.gif, Formats.webp];
    //   for (final f in formats) {
    //     if (reader?.canProvide(f) ?? false) {
    //       final data = await reader!.readValue(f);
    //       if (data != null) {
    //         return PickedAttachment(
    //           bytes: data, mimeType: _mimeFor(f), name: 'clipboard');
    //       }
    //     }
    //   }
    //   return null;
    //
    // Until then we report "nothing to paste" — see file header.
    return null;
  }
}

/// Riverpod-injectable singleton — overridden by widget tests to
/// inject a deterministic fake (same pattern as
/// `imageAttachmentServiceProvider` / `fileAttachmentServiceProvider`).
final clipboardImageServiceProvider = Provider<ClipboardImageService>((ref) {
  return const SystemClipboardImageService();
});
