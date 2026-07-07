// Tests for the mic button controller (tracker line "Mic button
// with cancel-on-swipe + lock-to-hands-free gestures (see §7.8)").
//
// Pure-Dart unit tests against fakes injected directly into the
// [MicButtonController] constructor — no Flutter widget tree, no
// Riverpod overrides, no plugin channels. Same fake-service
// pattern as iter-15 image-picker, iter-17 file-picker, iter-18
// clipboard, iter-19 share-intake, iter-21 @ autocomplete. The
// gesture-detector + overlay rendering live in widget code
// (`chat_screen.dart`); their gesture-callback wiring is exercised
// indirectly by hitting the same controller methods the widgets
// call.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/mic_button_controller.dart';
import 'package:pockethands/services/mic_button_service.dart';

/// Recording fake — captures every call so tests can assert
/// "stop was called once, cancel was called twice" without
/// reaching for `verify(...)`-style mocks.
class _FakeRecorder implements MicButtonService {
  int starts = 0;
  int stops = 0;
  int cancels = 0;
  Object? startError;
  Object? stopError;
  RecordedClip stopClip = RecordedClip(
    bytes: Uint8List.fromList([1, 2, 3]),
    mimeType: 'audio/aac',
    durationMs: 1500,
  );

  @override
  Future<void> start() async {
    starts++;
    if (startError != null) {
      final err = startError!;
      startError = null;
      throw err;
    }
  }

  @override
  Future<RecordedClip> stop() async {
    stops++;
    if (stopError != null) {
      final err = stopError!;
      stopError = null;
      throw err;
    }
    return stopClip;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

class _FakeTranscriber implements TranscriptionService {
  String result = 'hello world';
  Object? error;
  final List<RecordedClip> calls = [];

  @override
  Future<String> transcribe(RecordedClip clip) async {
    calls.add(clip);
    if (error != null) {
      final err = error!;
      error = null;
      throw err;
    }
    return result;
  }
}

class _FakeGate implements MicPermissionGate {
  bool grant = true;
  int requests = 0;

  @override
  Future<bool> request() async {
    requests++;
    return grant;
  }
}

class _FakeClock implements MicClock {
  int now = 0;

  @override
  int nowMs() => now;
}

class _FakeHaptics implements MicHaptics {
  int starts = 0;
  int thresholds = 0;
  int cancels = 0;
  int locks = 0;

  @override
  void recordStart() => starts++;

  @override
  void thresholdCrossed() => thresholds++;

  @override
  void cancelled() => cancels++;

  @override
  void locked() => locks++;
}

({
  MicButtonController controller,
  _FakeRecorder recorder,
  _FakeTranscriber transcriber,
  _FakeGate gate,
  _FakeClock clock,
  _FakeHaptics haptics,
}) _build({
  bool grantPermission = true,
  RecordedClip? stopClip,
  String? transcript,
}) {
  final recorder = _FakeRecorder();
  if (stopClip != null) recorder.stopClip = stopClip;
  final transcriber = _FakeTranscriber();
  if (transcript != null) transcriber.result = transcript;
  final gate = _FakeGate()..grant = grantPermission;
  final clock = _FakeClock();
  final haptics = _FakeHaptics();
  final controller = MicButtonController(
    recorder: recorder,
    transcriber: transcriber,
    gate: gate,
    clock: clock,
    haptics: haptics,
    tickInterval: const Duration(days: 1), // never auto-fires
  );
  return (
    controller: controller,
    recorder: recorder,
    transcriber: transcriber,
    gate: gate,
    clock: clock,
    haptics: haptics,
  );
}

void main() {
  group('initial state', () {
    test('starts idle with no error / no denial', () {
      final h = _build();
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.dx, 0.0);
      expect(h.controller.state.dy, 0.0);
      expect(h.controller.state.elapsedMs, 0);
      expect(h.controller.state.permissionDenied, isFalse);
      expect(h.controller.state.lastError, isNull);
      expect(h.controller.state.isActive, isFalse);
      h.controller.dispose();
    });
  });

  group('permission gate', () {
    test('denial blocks recording and emits permissionDenied effect',
        () async {
      final h = _build(grantPermission: false);
      await h.controller.onPressStart();
      expect(h.recorder.starts, 0);
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.permissionDenied, isTrue);
      expect(h.controller.emittedEffects, hasLength(1));
      expect(
        h.controller.emittedEffects.first,
        isA<MicEffectPermissionDenied>(),
      );
      h.controller.dispose();
    });

    test('grant transitions to recording and fires start haptic',
        () async {
      final h = _build();
      await h.controller.onPressStart();
      expect(h.recorder.starts, 1);
      expect(h.controller.state.phase, MicState.recording);
      expect(h.haptics.starts, 1);
      h.controller.dispose();
    });
  });

  group('recorder start error', () {
    test('exception surfaces as MicEffectError and stays idle',
        () async {
      final h = _build();
      h.recorder.startError = MicButtonException('mic in use');
      await h.controller.onPressStart();
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.lastError, 'mic in use');
      expect(h.controller.emittedEffects, hasLength(1));
      final e = h.controller.emittedEffects.first as MicEffectError;
      expect(e.message, 'mic in use');
      h.controller.dispose();
    });
  });

  group('cancel-on-swipe', () {
    test('move just shy of threshold stays recording', () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: kMicCancelThresholdDx + 1, dy: 0);
      expect(h.controller.state.phase, MicState.recording);
      expect(h.controller.state.isCancelArmed, isFalse);
      expect(h.haptics.thresholds, 0);
      h.controller.dispose();
    });

    test('move past threshold arms cancel and fires threshold haptic',
        () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: kMicCancelThresholdDx, dy: 0);
      expect(h.controller.state.phase, MicState.cancelArmed);
      expect(h.controller.state.isCancelArmed, isTrue);
      expect(h.haptics.thresholds, 1);
      // Another move further left doesn't re-fire the haptic.
      h.controller.onPressMove(dx: kMicCancelThresholdDx - 50, dy: 0);
      expect(h.haptics.thresholds, 1);
      h.controller.dispose();
    });

    test('release while armed cancels recording (no transcription)',
        () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: kMicCancelThresholdDx - 10, dy: 0);
      await h.controller.onPressRelease();
      expect(h.recorder.cancels, 1);
      expect(h.recorder.stops, 0);
      expect(h.transcriber.calls, isEmpty);
      expect(h.controller.state.phase, MicState.idle);
      expect(h.haptics.cancels, 1);
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectCancelled>(),
      );
      h.controller.dispose();
    });

    test('move back inside threshold re-disarms cancel', () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: kMicCancelThresholdDx - 10, dy: 0);
      expect(h.controller.state.phase, MicState.cancelArmed);
      h.controller.onPressMove(dx: kMicCancelThresholdDx + 10, dy: 0);
      expect(h.controller.state.phase, MicState.recording);
      h.controller.dispose();
    });
  });

  group('lock-to-hands-free', () {
    test('move past lock threshold engages lock and fires lock haptic',
        () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: 0, dy: kMicLockThresholdDy - 10);
      expect(h.controller.state.phase, MicState.lockedHandsFree);
      expect(h.haptics.locks, 1);
      // Further moves don't transition back to recording.
      h.controller.onPressMove(dx: 0, dy: 0);
      expect(h.controller.state.phase, MicState.lockedHandsFree);
      h.controller.dispose();
    });

    test('release while locked does NOT stop the recording', () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: 0, dy: kMicLockThresholdDy - 10);
      await h.controller.onPressRelease();
      // Still locked, still recording on the recorder.
      expect(h.controller.state.phase, MicState.lockedHandsFree);
      expect(h.recorder.stops, 0);
      h.controller.dispose();
    });

    test('Stop tap in locked mode transcribes + emits append', () async {
      final h = _build(transcript: 'hello brother');
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: 0, dy: kMicLockThresholdDy - 10);
      await h.controller.onStopLockedTap();
      expect(h.recorder.stops, 1);
      expect(h.transcriber.calls, hasLength(1));
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.lastTranscription, 'hello brother');
      final append =
          h.controller.emittedEffects.last as MicEffectAppendTranscription;
      expect(append.text, 'hello brother');
      h.controller.dispose();
    });

    test('Cancel tap in locked mode discards (no transcription)',
        () async {
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: 0, dy: kMicLockThresholdDy - 10);
      await h.controller.onCancelLockedTap();
      expect(h.recorder.cancels, 1);
      expect(h.recorder.stops, 0);
      expect(h.transcriber.calls, isEmpty);
      expect(h.controller.state.phase, MicState.idle);
      expect(h.haptics.cancels, 1);
      h.controller.dispose();
    });

    test('Stop / Cancel taps no-op when not in locked mode', () async {
      final h = _build();
      await h.controller.onStopLockedTap();
      await h.controller.onCancelLockedTap();
      expect(h.recorder.starts, 0);
      expect(h.recorder.stops, 0);
      expect(h.recorder.cancels, 0);
      h.controller.dispose();
    });

    test('lock takes priority over cancel when both thresholds crossed',
        () async {
      // PRD §7.8 reads the lock action as the more committal one;
      // calibration choice mirrored in the state machine.
      final h = _build();
      await h.controller.onPressStart();
      h.controller.onPressMove(
        dx: kMicCancelThresholdDx - 10,
        dy: kMicLockThresholdDy - 10,
      );
      expect(h.controller.state.phase, MicState.lockedHandsFree);
      h.controller.dispose();
    });
  });

  group('release transcribes and appends', () {
    test('non-empty transcription emits append effect', () async {
      final h = _build(transcript: 'create a new tracker entry');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(h.recorder.stops, 1);
      expect(h.transcriber.calls, hasLength(1));
      final append =
          h.controller.emittedEffects.last as MicEffectAppendTranscription;
      expect(append.text, 'create a new tracker entry');
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.lastTranscription,
          'create a new tracker entry');
    });

    test('empty clip emits empty-transcription effect (no transcribe call)',
        () async {
      final h = _build(
        stopClip: RecordedClip(
          bytes: Uint8List(0),
          mimeType: 'audio/aac',
          durationMs: 0,
        ),
      );
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(h.recorder.stops, 1);
      expect(h.transcriber.calls, isEmpty);
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectEmptyTranscription>(),
      );
      expect(h.controller.state.phase, MicState.idle);
      h.controller.dispose();
    });

    test('empty transcription string emits empty effect (clip had bytes)',
        () async {
      final h = _build(transcript: '   ');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(h.transcriber.calls, hasLength(1));
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectEmptyTranscription>(),
      );
      h.controller.dispose();
    });

    test('transcribe exception surfaces as MicEffectError', () async {
      final h = _build();
      h.transcriber.error = MicButtonException('whisper unavailable');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      final err = h.controller.emittedEffects.last as MicEffectError;
      expect(err.message, 'whisper unavailable');
      expect(h.controller.state.phase, MicState.idle);
      h.controller.dispose();
    });

    test('recorder stop exception surfaces as MicEffectError', () async {
      final h = _build();
      h.recorder.stopError = MicButtonException('recorder dead');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      final err = h.controller.emittedEffects.last as MicEffectError;
      expect(err.message, 'recorder dead');
      expect(h.controller.state.phase, MicState.idle);
      h.controller.dispose();
    });

    test('trims whitespace from transcription before appending', () async {
      final h = _build(transcript: '   hi there\n');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      final append =
          h.controller.emittedEffects.last as MicEffectAppendTranscription;
      expect(append.text, 'hi there');
      h.controller.dispose();
    });
  });

  group('elapsed-time ticker', () {
    test('debugTickFromClock advances elapsedMs while recording', () async {
      final h = _build();
      h.clock.now = 1000;
      await h.controller.onPressStart();
      expect(h.controller.state.elapsedMs, 0);
      h.clock.now = 1500;
      h.controller.debugTickFromClock();
      expect(h.controller.state.elapsedMs, 500);
      h.clock.now = 4000;
      h.controller.debugTickFromClock();
      expect(h.controller.state.elapsedMs, 3000);
      h.controller.dispose();
    });

    test('debugTickFromClock no-ops once back to idle', () async {
      final h = _build();
      h.clock.now = 1000;
      await h.controller.onPressStart();
      h.controller.onPressMove(dx: kMicCancelThresholdDx - 10, dy: 0);
      await h.controller.onPressRelease();
      expect(h.controller.state.phase, MicState.idle);
      h.clock.now = 10000;
      h.controller.debugTickFromClock();
      expect(h.controller.state.elapsedMs, 0);
      h.controller.dispose();
    });
  });

  group('idempotency / re-entry', () {
    test('onPressStart while already recording is a no-op', () async {
      final h = _build();
      await h.controller.onPressStart();
      expect(h.recorder.starts, 1);
      await h.controller.onPressStart();
      expect(h.recorder.starts, 1);
      h.controller.dispose();
    });

    test('onPressRelease while idle is a no-op', () async {
      final h = _build();
      await h.controller.onPressRelease();
      expect(h.recorder.stops, 0);
      expect(h.recorder.cancels, 0);
      expect(h.controller.emittedEffects, isEmpty);
      h.controller.dispose();
    });
  });

  group('onEffect sink', () {
    test('registered callback receives effects in order', () async {
      final h = _build(transcript: 'note one');
      final collected = <MicEffect>[];
      h.controller.onEffect = collected.add;
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(collected.last, isA<MicEffectAppendTranscription>());
      expect(
        (collected.last as MicEffectAppendTranscription).text,
        'note one',
      );
      h.controller.dispose();
    });
  });

  group('clearError', () {
    test('drops lastError without changing phase', () async {
      final h = _build();
      h.recorder.startError = MicButtonException('boom');
      await h.controller.onPressStart();
      expect(h.controller.state.lastError, 'boom');
      h.controller.clearError();
      expect(h.controller.state.lastError, isNull);
      expect(h.controller.state.phase, MicState.idle);
      h.controller.dispose();
    });
  });

  group('SystemMicButtonService stub behaviour', () {
    test('start / cancel are no-ops; stop returns empty clip', () async {
      const svc = SystemMicButtonService();
      await svc.start();
      await svc.cancel();
      final clip = await svc.stop();
      expect(clip.bytes, isEmpty);
      expect(clip.durationMs, 0);
      expect(clip.isEmpty, isTrue);
    });

    test('SystemTranscriptionService returns empty string for every clip',
        () async {
      const t = SystemTranscriptionService();
      final out = await t.transcribe(
        RecordedClip(
          bytes: Uint8List.fromList([1, 2]),
          mimeType: 'audio/aac',
          durationMs: 1000,
        ),
      );
      expect(out, '');
    });

    test('SystemMicPermissionGate returns false (denied) by default',
        () async {
      const g = SystemMicPermissionGate();
      expect(await g.request(), isFalse);
    });
  });

  group('full integration via stub services', () {
    test('press → release with stubs lands in empty-transcription branch',
        () async {
      // Wires the SystemMic services directly into the controller
      // to confirm the production stub configuration takes a press
      // → release through the empty-transcription path (PRD §7.8
      // "If transcription fails or returns empty, show a non-
      // blocking snackbar — never throw away the user's existing
      // typed text"). The denied gate would normally block this;
      // we use a granting fake here so we can probe the rest of
      // the stack.
      final gate = _FakeGate()..grant = true;
      final controller = MicButtonController(
        recorder: const SystemMicButtonService(),
        transcriber: const SystemTranscriptionService(),
        gate: gate,
        clock: _FakeClock(),
        haptics: _FakeHaptics(),
        tickInterval: const Duration(days: 1),
      );
      await controller.onPressStart();
      expect(controller.state.phase, MicState.recording);
      await controller.onPressRelease();
      expect(controller.state.phase, MicState.idle);
      expect(
        controller.emittedEffects.last,
        isA<MicEffectEmptyTranscription>(),
      );
      controller.dispose();
    });
  });

  // Acceptance criterion (tracker §7): "On permission-denied / empty /
  // network failure, the user's typed text is NEVER discarded; a
  // non-blocking SnackBar shows instead."
  //
  // The composer mutates its text field ONLY when the controller emits
  // [MicEffectAppendTranscription] (chat_screen.dart `_handleEffect`).
  // Every other effect ([MicEffectEmptyTranscription],
  // [MicEffectPermissionDenied], [MicEffectError]) is surfaced as a
  // non-blocking SnackBar and leaves the existing composer text alone.
  // So the load-bearing invariant for "typed text is never discarded"
  // is: on EVERY failure mode the controller emits a SnackBar-class
  // effect and NEVER an append effect. These tests pin that invariant
  // so a future refactor can't sneak an empty/error string into the
  // composer's insert path.
  group('failure paths never discard typed text (acceptance §7)', () {
    // SnackBar-class effects = everything the composer surfaces without
    // touching the text field. An append is the ONLY text mutation.
    bool isSnackBarEffect(MicEffect e) =>
        e is MicEffectEmptyTranscription ||
        e is MicEffectPermissionDenied ||
        e is MicEffectError;

    void expectNoAppendAndShowsSnackBar(MicButtonController c) {
      // Never asks the composer to insert text → typed text intact.
      expect(
        c.emittedEffects.whereType<MicEffectAppendTranscription>(),
        isEmpty,
        reason: 'failure path must not append to / overwrite composer text',
      );
      // `lastTranscription` is the only state field that feeds text to
      // the composer; it must stay empty on a failure path.
      expect(c.state.lastTranscription, isEmpty);
      // Something user-visible (a SnackBar) was emitted instead.
      expect(
        c.emittedEffects.any(isSnackBarEffect),
        isTrue,
        reason: 'failure path must surface a non-blocking SnackBar',
      );
    }

    test('permission denied: SnackBar, no append', () async {
      final h = _build(grantPermission: false);
      await h.controller.onPressStart();
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectPermissionDenied>(),
      );
      expectNoAppendAndShowsSnackBar(h.controller);
    });

    test('recorder start failure (plugin/network): SnackBar, no append',
        () async {
      final h = _build();
      h.recorder.startError = MicButtonException('mic busy');
      await h.controller.onPressStart();
      expect(h.controller.emittedEffects.last, isA<MicEffectError>());
      expectNoAppendAndShowsSnackBar(h.controller);
    });

    test('empty clip (nothing captured): SnackBar, no append', () async {
      final h = _build(
        stopClip: RecordedClip(
          bytes: Uint8List(0),
          mimeType: 'audio/aac',
          durationMs: 0,
        ),
      );
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectEmptyTranscription>(),
      );
      expectNoAppendAndShowsSnackBar(h.controller);
    });

    test('empty transcription (silence): SnackBar, no append', () async {
      final h = _build(transcript: '   ');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectEmptyTranscription>(),
      );
      expectNoAppendAndShowsSnackBar(h.controller);
    });

    test('transcriber network failure: SnackBar, no append', () async {
      final h = _build();
      h.transcriber.error = MicButtonException('network unreachable');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(h.controller.emittedEffects.last, isA<MicEffectError>());
      expectNoAppendAndShowsSnackBar(h.controller);
    });

    test('recorder stop failure: SnackBar, no append', () async {
      final h = _build();
      h.recorder.stopError = MicButtonException('recorder died');
      await h.controller.onPressStart();
      await h.controller.onPressRelease();
      expect(h.controller.emittedEffects.last, isA<MicEffectError>());
      expectNoAppendAndShowsSnackBar(h.controller);
    });
  });

  group('tap-to-toggle (Wispr-style)', () {
    test('first tap from idle starts recording in hands-free', () async {
      final h = _build();
      await h.controller.onToggleTap();
      expect(h.recorder.starts, 1);
      expect(h.controller.state.phase, MicState.lockedHandsFree);
      expect(h.haptics.starts, 1);
      expect(h.controller.state.isActive, isTrue);
      h.controller.dispose();
    });

    test('permission denial blocks tap-start, emits denied effect',
        () async {
      final h = _build(grantPermission: false);
      await h.controller.onToggleTap();
      expect(h.recorder.starts, 0);
      expect(h.controller.state.phase, MicState.idle);
      expect(h.controller.state.permissionDenied, isTrue);
      expect(
        h.controller.emittedEffects.last,
        isA<MicEffectPermissionDenied>(),
      );
      h.controller.dispose();
    });

    test('second tap stops + transcribes + appends', () async {
      final h = _build(transcript: 'tap dictated text');
      await h.controller.onToggleTap(); // start
      await h.controller.onToggleTap(); // stop
      expect(h.recorder.stops, 1);
      expect(h.transcriber.calls, hasLength(1));
      expect(h.controller.state.phase, MicState.idle);
      expect(
        h.controller.emittedEffects.whereType<MicEffectAppendTranscription>(),
        hasLength(1),
      );
      expect(h.controller.state.lastTranscription, 'tap dictated text');
      h.controller.dispose();
    });

    test('tap is ignored while transcribing (no double take)', () async {
      final h = _build();
      await h.controller.onToggleTap(); // start (hands-free)
      // Drive into transcribing then assert a tap during it is a no-op.
      // We simulate by checking that a second+third tap only stop once.
      final fut = h.controller.onToggleTap(); // stop → transcribe
      await h.controller.onToggleTap(); // racing tap during/after
      await fut;
      expect(h.recorder.stops, 1, reason: 'only one stop for one take');
      h.controller.dispose();
    });
  });
}
