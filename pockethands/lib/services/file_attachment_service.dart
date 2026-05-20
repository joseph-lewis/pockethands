// FileAttachmentService — thin abstraction over `file_picker` for
// the chat composer's + button (PRD §6.1 "Image / file picker:
// `image_picker` + `file_picker`" + §7.4 "Composer: + button (left)
// → bottom sheet: … / File from device / …").
//
// What this service does:
//   - Exposes a single `pickFile()` method that opens the system
//     file picker (Document UI on Android, UIDocumentPickerViewController
//     on iOS) and returns a [PickedFile] wrapping the picked file's
//     bytes + filename + mime type, or null when the user cancelled.
//   - Reads the picked file's bytes off disk so the
//     [FileUploadService] can POST them to the sandbox as a binary
//     payload (PRD §2 "Sandbox file-upload endpoint via agent_server").
//
// What this service does NOT do (deliberate scope cuts — explicit
// per the tracker's M7 split):
//   - The actual HTTP upload to the sandbox. That's
//     [FileUploadService] in `features/conversations/`. We keep the
//     picker abstraction here in `services/` (alongside its sibling
//     [ImageAttachmentService]) and let the upload concern live next
//     to the other conversation-scoped services so the chat code
//     reads top-to-bottom: pick → upload → insert chip → send.
//   - Image-only files (those are handled by [ImageAttachmentService]
//     via the "Photo from camera" / "Photo from library" rows).
//     The user reaching for "File from device" can still pick an
//     image — `file_picker` returns whatever path the OS gave us —
//     but the composer treats every picked file the same way
//     (upload to sandbox, insert path chip). This is the simpler
//     and more honest model.
//   - File size caps. Real OpenHands deployments cap request bodies
//     at nginx (PRD §3.4 sets `client_max_body_size 50M`). The picker
//     itself imposes no limit; the upload service surfaces a friendly
//     error if the server returns 413.
//
// Why the abstraction (not just calling `FilePicker.platform` inline):
//   - Widget tests run under `flutter test` on a host with no
//     document-picker plugin registered. The composer resolves the
//     service via Riverpod (`fileAttachmentServiceProvider`) and
//     tests override it with a deterministic fake that returns a
//     pre-cooked [PickedFile]. Same pattern used for
//     `imageAttachmentServiceProvider`, `apiClientProvider`, etc.

import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A picked file ready to be uploaded to the sandbox. Immutable
/// value type — the composer holds a list of these in its state
/// until upload completes / fails / is cancelled.
@immutable
class PickedFile {
  const PickedFile({
    required this.bytes,
    required this.name,
    this.mimeType,
  });

  /// Raw file bytes — sent verbatim in the multipart upload.
  final Uint8List bytes;

  /// Original filename (no path). Surfaced in the preview chip and
  /// forwarded to the server in the multipart `filename` parameter
  /// so the sandbox writes the file under the same name.
  final String name;

  /// IANA mime type when the OS supplied one. May be null — the
  /// upload service falls back to `application/octet-stream` and
  /// the sandbox treats unknown types as opaque bytes.
  final String? mimeType;

  /// Size shortcut for the preview chip subtitle.
  int get sizeBytes => bytes.length;

  /// Pretty size for the preview chip (e.g. "12 KB", "3.4 MB").
  String get prettySize {
    final n = sizeBytes;
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
    if (n < 1024 * 1024 * 1024) {
      return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(n / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Public surface the composer talks to. Concrete platform impl is
/// [SystemFileAttachmentService] (below); tests inject their own.
abstract class FileAttachmentService {
  /// Open the system file picker. Returns null when the user
  /// cancels. Throws [FileAttachmentException] on plugin / OS
  /// errors so the composer can show an inline error.
  Future<PickedFile?> pickFile();
}

/// Error wrapper so the composer doesn't have to catch
/// `PlatformException` directly. The message is suitable for a
/// SnackBar; the user has no way to act on a stack trace.
class FileAttachmentException implements Exception {
  FileAttachmentException(this.message);
  final String message;
  @override
  String toString() => 'FileAttachmentException: $message';
}

/// Concrete impl backed by the `file_picker` plugin. Kept tiny on
/// purpose — the service is a translation layer between
/// `file_picker`'s `PlatformFile` shape and our internal
/// [PickedFile]. Real I/O happens here; everything testable lives
/// in [PickedFile] and the composer.
class SystemFileAttachmentService implements FileAttachmentService {
  SystemFileAttachmentService();

  @override
  Future<PickedFile?> pickFile() async {
    try {
      // Pull bytes into memory rather than relying on a `path` — on
      // Android the `content://` URI returned by the OS isn't a real
      // filesystem path, and on web there is no filesystem at all.
      // `withData: true` makes `file_picker` populate `.bytes` for
      // every platform.
      final result = await fp.FilePicker.platform.pickFiles(
        allowMultiple: false,
        withData: true,
      );
      if (result == null) return null;
      if (result.files.isEmpty) return null;
      final f = result.files.first;
      final bytes = f.bytes;
      if (bytes == null) {
        throw FileAttachmentException(
          "Could not read the picked file's bytes.",
        );
      }
      return PickedFile(
        bytes: bytes,
        name: f.name,
        // `file_picker`'s `PlatformFile` doesn't carry a mime type
        // hint on all platforms — we forward what's available and
        // the upload service guesses from the extension when null.
        mimeType: null,
      );
    } on FileAttachmentException {
      rethrow;
    } catch (e) {
      // PlatformException etc. all collapse here. We surface a
      // human-readable string; the underlying type is not actionable
      // for the user.
      throw FileAttachmentException(
        "The picker couldn't return a file: $e",
      );
    }
  }
}

/// Riverpod-injectable singleton. Widget tests override this with a
/// deterministic fake; the prod app uses [SystemFileAttachmentService].
final fileAttachmentServiceProvider = Provider<FileAttachmentService>((ref) {
  return SystemFileAttachmentService();
});
