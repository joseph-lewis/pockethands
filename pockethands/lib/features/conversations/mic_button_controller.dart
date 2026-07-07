// MicButtonController — pure-Dart state machine for the chat
// composer's mic button (PRD §7.4 "🎤 Mic button (right of text
// field) → hold to record, releases to transcribe" + PRD §7.8
// "Voice input — cancel-on-swipe (M7)" + tracker line "Mic button
// with cancel-on-swipe + lock-to-hands-free gestures").
//
// State machine (mirrors the PRD §7.8 paragraph one-to-one):
//
//   ┌─────────┐  pressStart       ┌────────────────┐
//   │  idle   │ ───────────────▶  │   recording    │
//   │         │                   │ (elapsed, dx)  │
//   └─────────┘                   └────────────────┘
//        ▲                          │   │   │   │
//        │  cancel                  │   │   │   │
//        │ ◀────── slide-left ──────┘   │   │   │
//        │         past kCancelDx       │   │   │
//        │                              │   │   │
//        │     locked-stop  ┌───────────┘   │   │
//        │                  ▼               │   │
//        │           ┌─────────────┐        │   │
//        │           │ lockedHands │ ◀──── slide-up past kLockDy
//        │           │  Free       │        │
//        │           └─────────────┘        │
//        │                  │               │
//        │      stopTap     │               │
//        │ ◀───  (transcribe + append) ◀────┘
//        │
//        │       release-in-original-spot  (transcribe + append)
//        └──────────────────────────────────────────
//
// State-mutating call-sites (the composer's GestureDetector + the
// overlay's stop button are the only producers):
//
//   onPressStart(Offset)        — finger down, switch to recording
//   onPressMove(Offset)         — finger drag; updates dx/dy + may
//                                 transition to canceled/lockedHandsFree
//   onPressRelease()            — finger up; if recording → transcribe
//                                 and append; if cancel-zone → discard
//                                 (idempotent if already locked or idle)
//   onStopLockedTap()           — only valid in lockedHandsFree;
//                                 transcribe + append
//   onCancelLockedTap()         — only valid in lockedHandsFree;
//                                 discard
//
// Why pure Dart (no Flutter import beyond `Offset` from
// `dart:ui`/`flutter/material`): all the threshold math and state
// transitions run as deterministic unit tests in
// `test/mic_button_controller_test.dart`. The composer wires a
// `GestureDetector`/`Listener` to call these methods; the
// controller never reaches back into widgets.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/mic_button_service.dart';

/// Horizontal-drag threshold (logical pixels) past which the
/// gesture switches from "still recording" to "cancel on release".
/// Negative because the cancel direction is LEFT. Calibrated per
/// PRD §7.8 ("Slide finger left past a '← Slide to cancel'
/// hint"). Exported so widget tests can drive the drag past it
/// without hard-coding 64.0 in two places.
const double kMicCancelThresholdDx = -64.0;

/// Vertical-drag threshold (logical pixels) past which the gesture
/// switches from "still recording" to "locked hands-free mode".
/// Negative because the lock direction is UP. Calibrated per
/// PRD §7.8 ("Slide finger up to 'lock' recording → hands-free
/// mode"). Same export rationale as `kMicCancelThresholdDx`.
const double kMicLockThresholdDy = -64.0;

/// Five-way enum the composer / overlay switch on. The "canceled"
/// and "sending" terminal states are short-lived: the controller
/// reverts to `idle` once it has fired the cancel discard or the
/// transcribe-and-append.
enum MicState {
  /// No active recording. The mic button is visible in the
  /// composer's trailing slot when there's no text / attachments /
  /// files staged.
  idle,

  /// Press-and-hold has started a recording. The overlay above the
  /// composer renders the timer + "← Slide to cancel" + "↑ Lock"
  /// hints. The user's finger is somewhere in the cancel/lock
  /// hint zone; controller is tracking dx/dy.
  recording,

  /// Drag has moved past `kMicCancelThresholdDx` (or
  /// `kMicLockThresholdDy` — whichever first). The overlay shows
  /// a red "Release to cancel" affordance; releasing here discards
  /// the clip and snaps back to `idle`.
  cancelArmed,

  /// User locked the recording by sliding up past
  /// `kMicLockThresholdDy`. Finger has lifted; the composer swaps
  /// for a "Recording… [Stop] [Cancel]" bar. Stays here until the
  /// user taps Stop (transcribe+append) or Cancel (discard).
  lockedHandsFree,

  /// Brief terminal state while [TranscriptionService.transcribe]
  /// is in flight. The composer disables the text field during
  /// this window so two simultaneous mic presses can't race. The
  /// controller exits to `idle` once the future resolves.
  transcribing,
}

/// Immutable state object. The controller's StateNotifier emits a
/// fresh instance on every transition; widgets watch and rebuild.
@immutable
class MicButtonState {
  const MicButtonState({
    this.phase = MicState.idle,
    this.dx = 0.0,
    this.dy = 0.0,
    this.elapsedMs = 0,
    this.lastTranscription = '',
    this.lastError,
    this.permissionDenied = false,
  });

  /// The current state machine phase.
  final MicState phase;

  /// Horizontal drag delta from the press-start position. Negative
  /// means the finger has moved LEFT. Reset to 0 on idle.
  final double dx;

  /// Vertical drag delta from the press-start position. Negative
  /// means the finger has moved UP. Reset to 0 on idle.
  final double dy;

  /// Wall-clock elapsed time since the recording started, in
  /// milliseconds. The overlay formats this as "0:03" / "0:12".
  /// Driven by an internal Ticker / Timer in the controller; reset
  /// to 0 on idle.
  final int elapsedMs;

  /// The most recent non-empty transcription that was appended to
  /// the composer. Surfaced so widget tests can pin "did the
  /// release actually produce text?" without inspecting the
  /// composer's controller state.
  final String lastTranscription;

  /// Transient error from the recorder or transcriber. Cleared by
  /// [MicButtonController.clearError] after the SnackBar fires.
  final String? lastError;

  /// True when the user denied mic permission on the most recent
  /// press. The composer renders a "Tap to enable mic" affordance
  /// (PRD §9) when this is set; cleared the next time the user
  /// successfully grants permission.
  final bool permissionDenied;

  /// True when the controller is in any state past `idle`.
  /// Convenience for the composer's "swap send button for mic /
  /// hide text field" logic.
  bool get isActive =>
      phase != MicState.idle && phase != MicState.transcribing;

  /// True when releasing the finger right now would cancel the
  /// recording (i.e. drag past either threshold). Drives the
  /// overlay's "Release to cancel" copy swap.
  bool get isCancelArmed => phase == MicState.cancelArmed;

  MicButtonState copyWith({
    MicState? phase,
    double? dx,
    double? dy,
    int? elapsedMs,
    String? lastTranscription,
    String? lastError,
    bool clearError = false,
    bool? permissionDenied,
  }) {
    return MicButtonState(
      phase: phase ?? this.phase,
      dx: dx ?? this.dx,
      dy: dy ?? this.dy,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      lastTranscription: lastTranscription ?? this.lastTranscription,
      lastError: clearError ? null : (lastError ?? this.lastError),
      permissionDenied: permissionDenied ?? this.permissionDenied,
    );
  }
}

/// Side-effect emitted by the controller for the composer to act
/// on. Returning these out of the gesture handlers (instead of
/// reaching into a Riverpod ref for the [ComposerController])
/// keeps the unit tests pure-Dart — the test inspects the emitted
/// effect rather than spinning up a chat-screen widget tree.
sealed class MicEffect {
  const MicEffect();
}

/// Transcription succeeded; append [text] to the composer's
/// existing text. PRD §7.8: "text is **appended** to the existing
/// composer text (not replaced) so you can dictate additions."
class MicEffectAppendTranscription extends MicEffect {
  const MicEffectAppendTranscription(this.text);
  final String text;
}

/// Transcription returned empty (mic captured silence, or stub
/// service has no transcriber wired in). The composer shows a
/// "Couldn't catch that — try again" SnackBar without altering
/// any existing text or attachments. (PRD §7.8 "If transcription
/// fails or returns empty, show a non-blocking snackbar — never
/// throw away the user's existing typed text".)
class MicEffectEmptyTranscription extends MicEffect {
  const MicEffectEmptyTranscription();
}

/// Mic permission was denied. The composer shows a "Tap to enable
/// mic" affordance with a Settings deep-link (PRD §9 mic-permission
/// edge case). The state's [MicButtonState.permissionDenied] is
/// also set so the persistent hint persists past the SnackBar.
class MicEffectPermissionDenied extends MicEffect {
  const MicEffectPermissionDenied();
}

/// Recorder or transcriber threw. The composer shows the wrapped
/// message via SnackBar; the controller returns to idle.
class MicEffectError extends MicEffect {
  const MicEffectError(this.message);
  final String message;
}

/// User cancelled (slide past threshold + release, or Cancel tap
/// in locked mode). No SnackBar — the cancel haptic and overlay
/// disappearance are the receipt. Surfaced as an effect for
/// symmetry / testability (so tests can assert "yes, we cancelled
/// and didn't transcribe").
class MicEffectCancelled extends MicEffect {
  const MicEffectCancelled();
}

/// Pluggable clock so tests can drive the elapsed-time timer
/// without sleeping wall-clock seconds. Production uses
/// [SystemMicClock]; tests inject a `FakeMicClock` that advances
/// in steps.
abstract class MicClock {
  /// Returns the current monotonic timestamp in milliseconds.
  int nowMs();
}

/// Production clock backed by [DateTime.now]. Good enough for the
/// overlay's 100ms-resolution "0:03" / "0:12" display.
class SystemMicClock implements MicClock {
  const SystemMicClock();

  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;
}

/// Pluggable haptic surface so tests can assert "did we fire the
/// `selectionClick` haptic on lock?" without binding to a real
/// device. Production uses [SystemMicHaptics] which delegates to
/// Flutter's [HapticFeedback]; tests inject a recording stub.
abstract class MicHaptics {
  /// Fired on initial press → recording transition. Lightest
  /// haptic so it doesn't compete with the keyboard's own click.
  void recordStart();

  /// Fired when the drag first crosses either threshold into
  /// `cancelArmed` (so the user knows their cancel/lock is now
  /// armed). Heavier than [recordStart].
  void thresholdCrossed();

  /// Fired when the user releases / taps Cancel and the recording
  /// is discarded. Distinct pattern so the user can tell "I just
  /// cancelled" from "I just sent" by touch alone.
  void cancelled();

  /// Fired on lock-engaged transition (`recording` →
  /// `lockedHandsFree`). Distinct from [thresholdCrossed] so the
  /// user can tell "I'm now armed-to-cancel" from "I just locked
  /// to hands-free".
  void locked();
}

/// Production haptics — thin wrapper around [HapticFeedback].
class SystemMicHaptics implements MicHaptics {
  const SystemMicHaptics();

  @override
  void recordStart() {
    // `selectionClick` is the lightest tactile click on iOS and
    // Android — appropriate for "just started recording".
    HapticFeedback.selectionClick();
  }

  @override
  void thresholdCrossed() {
    HapticFeedback.lightImpact();
  }

  @override
  void cancelled() {
    HapticFeedback.mediumImpact();
  }

  @override
  void locked() {
    HapticFeedback.mediumImpact();
  }
}

/// The state machine itself. Owns the recorder, transcriber, and
/// permission gate; emits state + side-effect events.
///
/// Why StateNotifier and not Riverpod 2's AsyncNotifier: the
/// state isn't async-loaded (it's gesture-driven), and we want
/// crisp synchronous transitions for the gesture handlers. The
/// async work (transcription) is awaited internally; the state
/// machine resumes when it resolves.
class MicButtonController extends StateNotifier<MicButtonState> {
  MicButtonController({
    required MicButtonService recorder,
    required TranscriptionService transcriber,
    required MicPermissionGate gate,
    MicClock clock = const SystemMicClock(),
    MicHaptics haptics = const SystemMicHaptics(),
    double cancelThresholdDx = kMicCancelThresholdDx,
    double lockThresholdDy = kMicLockThresholdDy,
    Duration tickInterval = const Duration(milliseconds: 100),
    void Function(MicEffect effect)? onEffect,
  })  : _recorder = recorder,
        _transcriber = transcriber,
        _gate = gate,
        _clock = clock,
        _haptics = haptics,
        _cancelDx = cancelThresholdDx,
        _lockDy = lockThresholdDy,
        _tickInterval = tickInterval,
        _onEffect = onEffect,
        super(const MicButtonState());

  final MicButtonService _recorder;
  final TranscriptionService _transcriber;
  final MicPermissionGate _gate;
  final MicClock _clock;
  final MicHaptics _haptics;
  final double _cancelDx;
  final double _lockDy;
  final Duration _tickInterval;

  /// Optional sink for [MicEffect]s. The composer registers a
  /// callback that translates each effect into a SnackBar or a
  /// composer-text mutation. Null in unit tests that just want to
  /// drain effects by polling [emittedEffects].
  void Function(MicEffect effect)? _onEffect;

  /// Mirror of every effect the controller has emitted, in order.
  /// Used by unit tests to assert the full effect sequence (vs.
  /// just the final state). Live also when `_onEffect` is set so
  /// tests can choose either surface.
  final List<MicEffect> emittedEffects = <MicEffect>[];

  /// Wall-clock timestamp the press started at. Used by [_tick] to
  /// compute the running elapsed-ms field on every interval.
  int _startedAtMs = 0;

  /// Internal ticker that bumps `state.elapsedMs` on every
  /// `_tickInterval`. Null when no recording is active.
  Timer? _ticker;

  /// Disposed flag so a late-resolving transcription future
  /// doesn't try to mutate state after the controller has been
  /// torn down (e.g. user navigated away mid-transcribe).
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }

  /// Register / replace the side-effect sink. The composer calls
  /// this once in `initState`; tests can leave it unset and read
  /// [emittedEffects] directly.
  set onEffect(void Function(MicEffect effect)? sink) {
    _onEffect = sink;
  }

  void _emit(MicEffect effect) {
    emittedEffects.add(effect);
    _onEffect?.call(effect);
  }

  /// Begin the press-and-hold flow. The gate is queried first; on
  /// denial we never start the recorder (saves a permission-sheet
  /// flicker on every press).
  Future<void> onPressStart() async {
    if (_disposed) return;
    if (state.phase != MicState.idle) return;
    final granted = await _gate.request();
    if (_disposed) return;
    if (!granted) {
      state = state.copyWith(permissionDenied: true);
      _emit(const MicEffectPermissionDenied());
      return;
    }
    try {
      await _recorder.start();
    } on MicButtonException catch (e) {
      if (_disposed) return;
      state = state.copyWith(lastError: e.message);
      _emit(MicEffectError(e.message));
      return;
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(lastError: e.toString());
      _emit(MicEffectError(e.toString()));
      return;
    }
    if (_disposed) {
      // Tear-down raced with start; cancel quietly.
      unawaited(_recorder.cancel());
      return;
    }
    _startedAtMs = _clock.nowMs();
    state = MicButtonState(
      phase: MicState.recording,
      elapsedMs: 0,
      // Carry permissionDenied=false forward — a successful grant
      // clears any prior denial hint.
    );
    _haptics.recordStart();
    _startTicker();
  }

  /// Tap-to-toggle entry point (PRD §7.4 "tap to start / tap to
  /// stop", Wispr-style). A quick tap on the mic button routes
  /// here instead of [onPressStart] so users who tap rather than
  /// press-and-hold still get voice input. Semantics:
  ///
  ///   idle            → request permission, start recorder, and
  ///                     jump straight to [MicState.lockedHandsFree]
  ///                     so the overlay shows tappable Stop / Cancel
  ///                     buttons (a tap can't hold, so hands-free is
  ///                     the only coherent target state).
  ///   recording /     → stop + transcribe + append (a second tap
  ///   cancelArmed /     ends the take, mirroring tap-to-stop).
  ///   lockedHandsFree
  ///   transcribing    → ignored (a take is already finishing).
  ///
  /// Reuses the exact start / stop / transcribe internals as the
  /// press-and-hold path so there is one recording lifecycle, not
  /// two — the only difference is the resting phase + which haptic
  /// fires.
  Future<void> onToggleTap() async {
    if (_disposed) return;
    final phase = state.phase;
    if (phase == MicState.transcribing) return;
    if (phase == MicState.recording ||
        phase == MicState.cancelArmed ||
        phase == MicState.lockedHandsFree) {
      // Second tap → finish the take.
      await _stopAndTranscribe();
      return;
    }
    // First tap → start. Mirror onPressStart's gate + start guards.
    final granted = await _gate.request();
    if (_disposed) return;
    if (!granted) {
      state = state.copyWith(permissionDenied: true);
      _emit(const MicEffectPermissionDenied());
      return;
    }
    try {
      await _recorder.start();
    } on MicButtonException catch (e) {
      if (_disposed) return;
      state = state.copyWith(lastError: e.message);
      _emit(MicEffectError(e.message));
      return;
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(lastError: e.toString());
      _emit(MicEffectError(e.toString()));
      return;
    }
    if (_disposed) {
      unawaited(_recorder.cancel());
      return;
    }
    _startedAtMs = _clock.nowMs();
    // Tap mode rests in lockedHandsFree (no finger held) so the
    // overlay surfaces explicit Stop / Cancel tap targets.
    state = const MicButtonState(
      phase: MicState.lockedHandsFree,
      elapsedMs: 0,
    );
    _haptics.recordStart();
    _startTicker();
  }

  /// Update the drag delta. Drives the cancel/lock threshold
  /// transitions. No effect when not currently in `recording` or
  /// `cancelArmed` (e.g. fired late after a lock).
  void onPressMove({required double dx, required double dy}) {
    if (_disposed) return;
    if (state.phase != MicState.recording &&
        state.phase != MicState.cancelArmed) {
      return;
    }
    // Lock first: an upward swipe past `_lockDy` always engages
    // lock, even if the user also drifted left of `_cancelDx` on
    // the way up. Calibrated to feel right per PRD §7.8 (the lock
    // hint is the more committal action; cancel is "I want OUT").
    if (dy <= _lockDy) {
      _engageLock(dx: dx, dy: dy);
      return;
    }
    final wasArmed = state.phase == MicState.cancelArmed;
    final armedNow = dx <= _cancelDx;
    state = state.copyWith(
      phase: armedNow ? MicState.cancelArmed : MicState.recording,
      dx: dx,
      dy: dy,
    );
    if (armedNow && !wasArmed) {
      _haptics.thresholdCrossed();
    }
  }

  /// Finger lifted. In `recording` → transcribe and append. In
  /// `cancelArmed` → discard. In `lockedHandsFree` → no-op (the
  /// user has to tap the floating Stop or Cancel button).
  Future<void> onPressRelease() async {
    if (_disposed) return;
    final phase = state.phase;
    if (phase == MicState.lockedHandsFree) return;
    if (phase == MicState.cancelArmed) {
      await _discardAndIdle();
      _emit(const MicEffectCancelled());
      _haptics.cancelled();
      return;
    }
    if (phase == MicState.recording) {
      await _stopAndTranscribe();
      return;
    }
    // Idle / transcribing → ignore.
  }

  /// User tapped Stop in the locked-hands-free overlay. Transcribe
  /// + append, then back to idle.
  Future<void> onStopLockedTap() async {
    if (_disposed) return;
    if (state.phase != MicState.lockedHandsFree) return;
    await _stopAndTranscribe();
  }

  /// User tapped Cancel in the locked-hands-free overlay. Discard
  /// + back to idle. No transcription, no append, no SnackBar.
  Future<void> onCancelLockedTap() async {
    if (_disposed) return;
    if (state.phase != MicState.lockedHandsFree) return;
    await _discardAndIdle();
    _emit(const MicEffectCancelled());
    _haptics.cancelled();
  }

  /// Drop the most recent transient error from state once the
  /// composer has surfaced it via SnackBar.
  void clearError() {
    if (_disposed) return;
    state = state.copyWith(clearError: true);
  }

  /// Reset to the initial state — used by widget tests between
  /// scenarios and by the composer's "user navigated away"
  /// teardown path.
  void resetForTest() {
    _ticker?.cancel();
    _ticker = null;
    _startedAtMs = 0;
    emittedEffects.clear();
    state = const MicButtonState();
  }

  // ─── internal ────────────────────────────────────────────────

  void _engageLock({required double dx, required double dy}) {
    state = state.copyWith(
      phase: MicState.lockedHandsFree,
      dx: dx,
      dy: dy,
    );
    _haptics.locked();
  }

  Future<void> _stopAndTranscribe() async {
    _ticker?.cancel();
    _ticker = null;
    state = state.copyWith(phase: MicState.transcribing);
    RecordedClip clip;
    try {
      clip = await _recorder.stop();
    } on MicButtonException catch (e) {
      if (_disposed) return;
      state = const MicButtonState();
      _emit(MicEffectError(e.message));
      return;
    } catch (e) {
      if (_disposed) return;
      state = const MicButtonState();
      _emit(MicEffectError(e.toString()));
      return;
    }
    if (_disposed) return;
    if (clip.isEmpty) {
      state = const MicButtonState();
      _emit(const MicEffectEmptyTranscription());
      return;
    }
    String text;
    try {
      text = await _transcriber.transcribe(clip);
    } on MicButtonException catch (e) {
      if (_disposed) return;
      state = const MicButtonState();
      _emit(MicEffectError(e.message));
      return;
    } catch (e) {
      if (_disposed) return;
      state = const MicButtonState();
      _emit(MicEffectError(e.toString()));
      return;
    }
    if (_disposed) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      state = const MicButtonState();
      _emit(const MicEffectEmptyTranscription());
      return;
    }
    state = MicButtonState(lastTranscription: trimmed);
    _emit(MicEffectAppendTranscription(trimmed));
  }

  Future<void> _discardAndIdle() async {
    _ticker?.cancel();
    _ticker = null;
    try {
      await _recorder.cancel();
    } catch (_) {
      // Swallow — cancel is best-effort and the UI doesn't need to
      // know if the recorder lied about its current state.
    }
    if (_disposed) return;
    state = const MicButtonState();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(_tickInterval, (_) {
      if (_disposed) return;
      final phase = state.phase;
      if (phase != MicState.recording &&
          phase != MicState.cancelArmed &&
          phase != MicState.lockedHandsFree) {
        _ticker?.cancel();
        _ticker = null;
        return;
      }
      final now = _clock.nowMs();
      state = state.copyWith(elapsedMs: now - _startedAtMs);
    });
  }

  /// Compute one tick of elapsed-ms WITHOUT relying on a real
  /// timer. Used by unit tests that drive the clock forward and
  /// want to assert "after 1.2s of recording, elapsedMs == 1200".
  /// Calling this from production code is harmless but redundant
  /// (the [_startTicker] loop already does it).
  @visibleForTesting
  void debugTickFromClock() {
    if (_disposed) return;
    final phase = state.phase;
    if (phase != MicState.recording &&
        phase != MicState.cancelArmed &&
        phase != MicState.lockedHandsFree) {
      return;
    }
    final now = _clock.nowMs();
    state = state.copyWith(elapsedMs: now - _startedAtMs);
  }
}

/// Riverpod provider — one controller instance per (conversationId)
/// so cross-chat presses don't clobber each other (autoDispose so
/// it tears down when the chat closes). Same family + autoDispose
/// pattern as the composer / @-autocomplete controllers.
final micButtonControllerProvider = AutoDisposeStateNotifierProvider.family<
    MicButtonController, MicButtonState, String>((ref, conversationId) {
  return MicButtonController(
    recorder: ref.watch(micButtonServiceProvider),
    transcriber: ref.watch(transcriptionServiceProvider(conversationId)),
    gate: ref.watch(micPermissionGateProvider),
  );
});
