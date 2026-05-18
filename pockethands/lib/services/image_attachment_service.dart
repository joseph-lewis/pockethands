// ImageAttachmentService — thin abstraction over `image_picker` for
// the chat composer's + button (PRD §6.1 "Image / file picker:
// `image_picker` + `file_picker`" + §7.4 "Composer: + button (left)
// → bottom sheet: Photo from camera / Photo from library / …").
//
// What this service does:
//   - Exposes two source-of-picking methods — `pickFromCamera()` and
//     `pickFromGallery()` — each returning a [PickedAttachment] or
//     null when the user cancelled the system picker.
//   - Reads the picked file's bytes off disk and wraps them with a
//     mime type derived from the file extension. The composer
//     converts these bytes into a data-URL `image_url` content part
//     per PRD §4.2 send-message body shape ("[{type:'text',…},
//     {type:'image', image_url:'…'}]"). The data-URL is the
//     OpenAI-vision-style `image_url` that LiteLLM accepts when
//     OpenHands forwards the request upstream.
//
// What this service does NOT do (deliberate scope cuts — explicit
// per the tracker's M7 split):
//   - File-picker integration (PDFs, source files, etc.). That's a
//     sibling tracker line ("+ button → file picker → file uploaded
//     to sandbox + path inserted as chip"). The two features share
//     the + button bottom sheet but use different upload paths
//     (data-URL inline vs. sandbox upload) so they're cleanly
//     separable.
//   - Clipboard image paste: sibling tracker line in M7.
//   - Share-sheet target for images: sibling tracker line in M7.
//   - Image compression / max-dimension scaling. PRD §3.4 nginx
//     allows 50MB request bodies; phone-camera HEIC photos run
//     5-15MB which fits comfortably. A future polish iter can add
//     `flutter_image_compress` and re-encode huge originals if it
//     becomes a problem in practice.
//
// Why the abstraction (not just calling `ImagePicker()` inline):
//   - Widget tests run under `flutter test` on a host with no
//     camera or photo library plugin registered. The composer
//     resolves the service via Riverpod (`imageAttachmentServiceProvider`)
//     and tests override it with a deterministic fake that returns
//     a pre-cooked [PickedAttachment]. This is the same pattern the
//     project already uses for `apiClientProvider`,
//     `githubOAuthServiceProvider`, etc.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

/// Where the user picked the image from. Used solely by the
/// composer's + bottom sheet to label which underlying picker route
/// to invoke. The byte payload is identical either way.
enum ImagePickerSource { camera, gallery }

/// A picked image ready to be turned into a content part on the
/// outgoing message. Immutable value type — the composer holds a
/// list of these in its state until send / cancel.
@immutable
class PickedAttachment {
  const PickedAttachment({
    required this.bytes,
    required this.mimeType,
    required this.name,
  });

  /// Raw image bytes — converted to a data-URL on send.
  final Uint8List bytes;

  /// IANA mime type, lowercased. Defaults to `image/jpeg` when the
  /// underlying picker hands us a file with an unknown extension —
  /// the OpenAI vision API treats unknown image types as JPEG, and
  /// LiteLLM mirrors that, so a wrong-but-best-guess label is far
  /// less harmful than refusing the attachment.
  final String mimeType;

  /// Original filename (no path). Surfaced only in the preview chip
  /// tooltip and in error messages; not sent to the server.
  final String name;

  /// Size shortcut for the preview chip caption.
  int get sizeBytes => bytes.length;

  /// Convert to the `image_url` data-URL form the send-message body
  /// expects (PRD §4.2): `data:image/<type>;base64,<payload>`.
  ///
  /// Kept on the value object so both [SendMessageService] and the
  /// optimistic-bubble code path render the same data URL — the
  /// optimistic bubble can show the image immediately while the
  /// real one is still in flight, and the dedup logic doesn't have
  /// to care whether the URL came from us or the server's echo.
  String toDataUrl() {
    final b64 = base64Encode(bytes);
    return 'data:$mimeType;base64,$b64';
  }
}

/// Public surface the composer talks to. Concrete platform impl is
/// [SystemImageAttachmentService] (below); tests inject their own.
abstract class ImageAttachmentService {
  /// Open the system camera UI. Returns null when the user cancels.
  /// Throws [ImageAttachmentException] on plugin / OS errors so the
  /// composer can show an inline error.
  Future<PickedAttachment?> pickFromCamera();

  /// Open the system photo library. Returns null when the user
  /// cancels.
  Future<PickedAttachment?> pickFromGallery();
}

/// Error wrapper so the composer doesn't have to catch
/// `PlatformException` directly. The message is suitable for a
/// SnackBar; the user has no way to act on a stack trace.
class ImageAttachmentException implements Exception {
  ImageAttachmentException(this.message);
  final String message;
  @override
  String toString() => 'ImageAttachmentException: $message';
}

/// Concrete impl backed by the `image_picker` plugin.
///
/// Kept tiny on purpose: the service is a translation layer between
/// the plugin's `XFile` shape and our internal [PickedAttachment].
/// Real I/O happens here; everything testable lives in
/// [PickedAttachment] / the composer.
class SystemImageAttachmentService implements ImageAttachmentService {
  SystemImageAttachmentService({ImagePicker? picker})
      : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  @override
  Future<PickedAttachment?> pickFromCamera() {
    return _pick(ImageSource.camera);
  }

  @override
  Future<PickedAttachment?> pickFromGallery() {
    return _pick(ImageSource.gallery);
  }

  Future<PickedAttachment?> _pick(ImageSource source) async {
    try {
      final xfile = await _picker.pickImage(source: source);
      if (xfile == null) return null;
      // `xfile.readAsBytes()` works on both iOS (where the path is a
      // sandboxed copy in tmp) and Android (where it may be a
      // content:// URI). Avoid `File(xfile.path).readAsBytesSync` —
      // content URIs aren't real filesystem paths.
      final bytes = await xfile.readAsBytes();
      return PickedAttachment(
        bytes: bytes,
        mimeType: _guessMimeType(xfile.name, xfile.mimeType),
        name: xfile.name,
      );
    } on FileSystemException catch (e) {
      throw ImageAttachmentException(
        'Could not read the picked image: ${e.message}',
      );
    } catch (e) {
      // PlatformException etc. all collapse here. We surface a
      // human-readable string; the underlying type is not actionable
      // for the user.
      throw ImageAttachmentException(
        "The picker couldn't return an image: $e",
      );
    }
  }

  /// Pick a mime type from (in order): the plugin's own hint, the
  /// file extension, then a safe default.
  static String _guessMimeType(String name, String? hint) {
    if (hint != null && hint.startsWith('image/')) {
      return hint.toLowerCase();
    }
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.heic')) return 'image/heic';
    if (lower.endsWith('.heif')) return 'image/heif';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    // Default to JPEG — the OpenAI vision endpoint treats unknown
    // image bytes as JPEG, so this is the safe fall-through.
    return 'image/jpeg';
  }
}

/// Riverpod-injectable singleton. Widget tests override this with a
/// deterministic fake; the prod app uses [SystemImageAttachmentService].
final imageAttachmentServiceProvider = Provider<ImageAttachmentService>((ref) {
  return SystemImageAttachmentService();
});
