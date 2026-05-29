// MicButtonService — abstraction over "record a short voice clip
// then turn it into composer text" for the chat composer's mic
// button (PRD §7.4 "Mic button (right of text field) → hold to
// record, releases to transcribe via speech_to_text and insert
// into the text field" + §7.8 "Voice input — cancel-on-swipe (M7)"
// + tracker line "Mic button with cancel-on-swipe + lock-to-hands-
// free gestures (see §7.8)").
//
// What this service does:
//   - Exposes a tiny three-method interface (`start`, `stop`,
//     `cancel`) the [MicButtonController] state machine drives. The
//     controller owns ALL the gesture / threshold / haptics logic;
//     this service only knows about audio bytes and transcription
//     strings.
//   - Exposes [TranscriptionService] as a separate interface so
//     transcription can be swapped (Apple `speech_to_text` on iOS,
//     Android's `SpeechRecognizer` on Android, a server-side
//     Whisper endpoint later) without touching the recording layer.
//   - Provides a stub [SystemMicButtonService] / [SystemTranscriptionService]
//     pair that returns empty clips / empty transcriptions on
//     every platform. This mirrors the precedent set by
//     [SystemClipboardImageService] (iter-18) and
//     [SystemShareIntakeService] (iter-19): the production-side
//     plugin (`record` / `flutter_sound` / `speech_to_text`) needs
//     platform-build prerequisites the Ralph sandbox can't satisfy
//     (microphone permission handlers + native libs), so this iter
//     ships the FULL abstraction surface + the FULL gesture state
//     machine + the FULL composer wiring, but the on-device
//     recording is a no-op until a follow-up iter (one that runs
//     on a Mac / Linux box with Xcode + Android SDK) swaps in the
//     real impl.
//
// What this service does NOT do (deliberate scope cuts):
//   - The gesture state machine. That's [MicButtonController] in
//     `features/conversations/mic_button_controller.dart`. We keep
//     the service surface (start/stop/cancel) the smallest plausible
//     thing so the state machine can be exhaustively unit-tested
//     against a deterministic fake without touching this file.
//   - Permission UX. The controller calls a [MicPermissionGate] to
//     ask for `RECORD_AUDIO` / `NSMicrophoneUsageDescription` on
//     first press; the gate is a separate provider so widget tests
//     can pre-grant or pre-deny without going through the system
//     permission sheet.
//   - Audio compression / encoding negotiation. The real impl will
//     pick a low-bitrate AAC / Opus on-device; the stub returns
//     empty bytes so no encoding decision is necessary here.
//   - Server-side transcription (Whisper, etc). The transcription
//     interface is locally-typed; an on-device transcriber is the
//     v1 plan per PRD §7.4 ("transcribe via `speech_to_text`").
//
// Why three interfaces in one file (and not one each per file):
//   - They're all tiny (≤4 methods each), tightly coupled by the
//     mic flow's lifecycle (`gate.request() → service.start() →
//     service.stop() → transcription.transcribe(clip) → append`),
//     and used together by one caller (the controller). Splitting
//     them into three files would scatter the same conceptual unit
//     across the tree without buying any isolation.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';
import '../core/server/server_config.dart';
import 'server_transcription_service.dart';

/// Value type for one finished recording. The controller passes
/// this verbatim to [TranscriptionService.transcribe] and only
/// reads the duration for the UI overlay's "ack — recorded N s"
/// receipt. The bytes are opaque to the controller.
class RecordedClip {
  const RecordedClip({
    required this.bytes,
    required this.mimeType,
    required this.durationMs,
  });

  /// Raw audio bytes in [mimeType] format. Empty when produced by
  /// [SystemMicButtonService] (the stub on every platform until
  /// the real plugin is wired in).
  final Uint8List bytes;

  /// MIME of the recorded audio — typically `audio/aac` (iOS) or
  /// `audio/ogg; codecs=opus` (Android). The stub returns
  /// `audio/aac` for stability; tests can construct any value.
  final String mimeType;

  /// Wall-clock length of the recording, in milliseconds. Used by
  /// the overlay to display "0:03" / "0:12" elapsed times.
  /// Independent of bytes.length because the bytes might be empty
  /// (stub) but the elapsed timer is real (driven by the
  /// controller).
  final int durationMs;

  /// True for the typical "user cancelled before any audio worth
  /// transcribing was captured" case — surfaced so the controller
  /// can suppress the "Couldn't catch that" SnackBar when the
  /// clip is empty by design (vs. transcription returning empty).
  bool get isEmpty => bytes.isEmpty && durationMs == 0;
}

/// Error wrapper so the composer can show a SnackBar with a
/// readable message without having to catch `PlatformException`
/// or `record`'s own error types directly. Same pattern as
/// [ImageAttachmentException] / [ClipboardImageException].
class MicButtonException implements Exception {
  MicButtonException(this.message);
  final String message;
  @override
  String toString() => 'MicButtonException: $message';
}

/// Public surface the controller talks to.
abstract class MicButtonService {
  /// Begin a recording session. Returns once the recorder is
  /// actively capturing (or throws [MicButtonException] if the
  /// platform refused, e.g. mic in use by another app).
  Future<void> start();

  /// Stop the current recording and return the captured clip. The
  /// caller is responsible for routing the clip to transcription
  /// (or discarding it). Returns a [RecordedClip] with empty bytes
  /// if no session was active (defensive — the controller's state
  /// machine should never call this in [MicState.idle], but the
  /// service tolerates it rather than throwing).
  Future<RecordedClip> stop();

  /// Discard the current recording without producing a clip. Used
  /// by the controller's "slide-left to cancel" path. Idempotent.
  Future<void> cancel();
}

/// Production stub. Returns empty clips on every platform until
/// the real plugin (PRD §7.4 names `speech_to_text`; the recorder
/// half is typically `record` or `flutter_sound`) is wired in by
/// a follow-up iter. See file-header comment for why.
class SystemMicButtonService implements MicButtonService {
  const SystemMicButtonService();

  @override
  Future<void> start() async {
    // TODO(pockethands): swap in `record` or `flutter_sound`-backed
    // recording once the build host has the iOS / Android platform
    // SDKs to compile the plugin. Reference flow:
    //
    //   final recorder = AudioRecorder();
    //   await recorder.start(
    //     const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000),
    //     path: '${tmpDir.path}/clip.m4a',
    //   );
    //
    // Until then we no-op so the gesture / overlay flow still
    // exercises end-to-end in widget tests (the user sees the
    // overlay, releases the button, gets an empty transcription
    // SnackBar — never a crash).
  }

  @override
  Future<RecordedClip> stop() async {
    return RecordedClip(
      bytes: Uint8List(0),
      mimeType: 'audio/aac',
      durationMs: 0,
    );
  }

  @override
  Future<void> cancel() async {
    // No bytes captured by the stub → nothing to discard.
  }
}

/// Transcription side of the mic flow. Separate interface because
/// on-device `speech_to_text` may not be wired in even when a real
/// recorder is (and vice versa for a future server-side Whisper).
abstract class TranscriptionService {
  /// Turn an audio [clip] into text. Returns empty string when the
  /// recogniser couldn't make out any words; throws
  /// [MicButtonException] for plugin / network errors so the
  /// controller can show a "Couldn't catch that" SnackBar without
  /// discarding the user's existing composer text.
  Future<String> transcribe(RecordedClip clip);
}

/// Production stub — returns empty string for every clip. The
/// real impl on iOS / Android will call `speech_to_text`'s
/// listen-once flow against the recorded bytes; until that's wired
/// in, the controller still drives the full state machine, the
/// overlay still animates, the haptics still fire, and the
/// SnackBar "Couldn't catch that — try again" surfaces on release
/// so users know transcription isn't online yet.
class SystemTranscriptionService implements TranscriptionService {
  const SystemTranscriptionService();

  @override
  Future<String> transcribe(RecordedClip clip) async {
    // TODO(pockethands): wire `speech_to_text` here. Reference:
    //
    //   final stt = SpeechToText();
    //   await stt.initialize();
    //   final result = await stt.recognize(clip.bytes,
    //       locale: Platform.localeName);
    //   return result.transcript;
    //
    // Stubbed to '' so the controller's empty-transcription branch
    // (PRD §7.8 "If transcription fails or returns empty, show a
    // non-blocking snackbar — never throw away the user's existing
    // typed text") is exercised on every release in this build.
    return '';
  }
}

/// Permission gate so widget tests can pre-grant / pre-deny mic
/// access without going through the system permission sheet. The
/// real impl on-device will call `permission_handler` (or the
/// platform channels directly) and surface a Settings deep-link
/// on permanent denial (PRD §9 "Mic permission denied: Show
/// inline 'Tap to enable mic' with one-tap settings deep link").
abstract class MicPermissionGate {
  /// Ask the user (or the OS-cached previous answer) whether mic
  /// access is granted. Returns true when recording can proceed.
  /// On denial, the implementation is responsible for showing the
  /// Settings deep-link affordance — the controller just sees the
  /// boolean.
  Future<bool> request();
}

/// Production stub. Returns false on every call so the controller's
/// denied-path is exercised in this build. A follow-up iter swaps
/// in the real `permission_handler`-backed impl that requests
/// `Permission.microphone` and returns true on grant.
class SystemMicPermissionGate implements MicPermissionGate {
  const SystemMicPermissionGate();

  @override
  Future<bool> request() async {
    // TODO(pockethands): replace with
    //   final status = await Permission.microphone.request();
    //   return status.isGranted;
    // Until then, the controller will show the denied SnackBar on
    // every press; tests inject a granting gate via Riverpod
    // override.
    return false;
  }
}

/// Riverpod-injectable singletons — overridden by widget tests to
/// inject deterministic fakes (same pattern as
/// `imageAttachmentServiceProvider` / `clipboardImageServiceProvider`).
final micButtonServiceProvider = Provider<MicButtonService>((ref) {
  return const SystemMicButtonService();
});

/// Defaults to the real [ServerTranscriptionService] (POSTs the clip
/// to the server-side Whisper endpoint), built on
/// [authenticatedDioProvider] so the JWT is attached, and the active
/// account's base URL ([serverConfigProvider]) — same wiring as
/// [mcpCatalogServiceProvider]. Widget tests inject a deterministic
/// fake via override (the recording / permission seams gate the path,
/// so a test that never grants the mic never reaches this). The
/// [SystemTranscriptionService] stub above is kept as a fallback for
/// tests that want an always-empty transcriber without a real Dio.
final transcriptionServiceProvider = Provider<TranscriptionService>((ref) {
  return ServerTranscriptionService(
    dio: ref.watch(authenticatedDioProvider),
    baseUrl: ref.watch(serverConfigProvider).baseUrl,
  );
});

final micPermissionGateProvider = Provider<MicPermissionGate>((ref) {
  return const SystemMicPermissionGate();
});
