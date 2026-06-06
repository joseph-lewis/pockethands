// apk_crash_watcher.dart — Dart-side crash-watch wrapper + provider state
// (GoCode Post-Install Runtime-Crash Self-Heal Sub-PRD, T-RC3).
//
// This is the Flutter-side counterpart to the native crash-watch methods added
// to `MainActivity.kt`'s `gocode/apk_install` channel in T-RC2 (`startCrashWatch`
// / `stopCrashWatch` / `getLastCrash`). [ApkCrashWatcher] implements the
// arm-before-launch contract (PRD §3.2): it `startCrashWatch`es FIRST, THEN
// `openApp`s, so a sub-200ms launch crash is never missed. It self-stops at the
// watch-window end and re-polls on app resume (the user returning to GoCode
// after the target crashed). [apkLastCrashProvider] holds the latest
// [ApkCrashReport] per repo/package for the "crashed — fix?" row affordance
// (T-RC4 consumes it).
//
// The crash MODEL/classifier/seed (T-RC1, apk_crash.dart) and the native capture
// (T-RC2) are pure/native respectively; this file is the thin glue that wraps
// the channel and feeds the provider — no parsing or UI lives here.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'apk_crash.dart';
import 'apk_installer.dart';

/// Default launch-watch window (mirrors native `DEFAULT_CRASH_WINDOW_MS = 8s`,
/// PRD §3.2/§9). Long enough for a cold start + a launch crash, short enough not
/// to leave a `logcat` reader running.
const Duration kApkCrashWatchWindow = Duration(seconds: 8);

/// The crash-watch surface on the `gocode/apk_install` channel (T-RC2). Split
/// out from [ApkInstaller] so call-sites never touch a raw [MethodChannel] and
/// tests can inject a deterministic fake (same pattern as [ApkInstaller]).
abstract class ApkCrashChannel {
  /// Arm a scoped native `logcat` reader for [packageId] for [window]. The
  /// reader is spawned synchronously native-side so a subsequent `openApp` can't
  /// outrun it (arm-before-launch, PRD §3.2).
  Future<void> startCrashWatch(
    String packageId, {
    Duration window = kApkCrashWatchWindow,
  });

  /// Tear down the native reader. Idempotent.
  Future<void> stopCrashWatch();

  /// The latest crash report, deserialized from the native map, or `null` while
  /// the window is still open / nothing has been armed.
  Future<ApkCrashReport?> getLastCrash();
}

/// Production [ApkCrashChannel] backed by the native `gocode/apk_install`
/// MethodChannel (same channel the [ApkInstaller] uses; the crash methods were
/// added to it in T-RC2).
class MethodChannelApkCrashChannel implements ApkCrashChannel {
  MethodChannelApkCrashChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('gocode/apk_install');

  final MethodChannel _channel;

  @override
  Future<void> startCrashWatch(
    String packageId, {
    Duration window = kApkCrashWatchWindow,
  }) async {
    try {
      await _channel.invokeMethod<void>('startCrashWatch', {
        'packageId': packageId,
        'windowMs': window.inMilliseconds,
      });
    } on PlatformException catch (e) {
      throw ApkInstallException(
        e.message ?? 'startCrashWatch failed',
        code: e.code,
      );
    }
  }

  @override
  Future<void> stopCrashWatch() async {
    try {
      await _channel.invokeMethod<void>('stopCrashWatch');
    } on PlatformException catch (e) {
      throw ApkInstallException(
        e.message ?? 'stopCrashWatch failed',
        code: e.code,
      );
    }
  }

  @override
  Future<ApkCrashReport?> getLastCrash() async {
    try {
      final map =
          await _channel.invokeMapMethod<String, Object?>('getLastCrash');
      if (map == null) return null;
      return apkCrashReportFromMap(map);
    } on PlatformException catch (e) {
      throw ApkInstallException(
        e.message ?? 'getLastCrash failed',
        code: e.code,
      );
    }
  }
}

/// Deserialize the native `getLastCrash` map into an [ApkCrashReport]. Pure +
/// exposed so it unit-tests with no channel. The shape matches the Kotlin
/// `detectedMap` / `noneMap` / `unavailableMap` builders in `MainActivity.kt`
/// (T-RC2): `packageId`, `availability`, `capturedAt` (epoch millis), `crashKind`
/// (`fatalException`|`nativeSignal`|`anr`), `exceptionClass`, `topFrames`,
/// `fileLine`, `logTail`, `pid`.
ApkCrashReport apkCrashReportFromMap(Map<String, Object?> map) {
  final packageId = (map['packageId'] as String?) ?? '';
  final availability = _availabilityFromString(map['availability'] as String?);
  final capturedAt = _dateTimeFromMillis(map['capturedAt']);
  final topFrames = (map['topFrames'] as List<Object?>?)
          ?.map((e) => e?.toString() ?? '')
          .where((e) => e.isNotEmpty)
          .toList(growable: false) ??
      const <String>[];
  final pidRaw = map['pid'];
  return ApkCrashReport(
    packageId: packageId,
    availability: availability,
    capturedAt: capturedAt,
    crashKind: _kindFromString(map['crashKind'] as String?),
    exceptionClass: map['exceptionClass'] as String?,
    topFrames: List<String>.unmodifiable(topFrames),
    fileLine: map['fileLine'] as String?,
    logTail: (map['logTail'] as String?) ?? '',
    pid: pidRaw is int ? pidRaw : (pidRaw is num ? pidRaw.toInt() : null),
  );
}

ApkCrashAvailability _availabilityFromString(String? value) {
  switch (value) {
    case 'detected':
      return ApkCrashAvailability.detected;
    case 'unavailable':
      return ApkCrashAvailability.unavailable;
    case 'none':
    default:
      return ApkCrashAvailability.none;
  }
}

ApkCrashKind? _kindFromString(String? value) {
  switch (value) {
    case 'fatalException':
      return ApkCrashKind.fatalException;
    case 'nativeSignal':
      return ApkCrashKind.nativeSignal;
    case 'anr':
      return ApkCrashKind.anr;
    default:
      return null;
  }
}

DateTime _dateTimeFromMillis(Object? millis) {
  if (millis is int) return DateTime.fromMillisecondsSinceEpoch(millis);
  if (millis is num) {
    return DateTime.fromMillisecondsSinceEpoch(millis.toInt());
  }
  return DateTime.now();
}

/// Wraps the crash-watch channel for one launch: arm → launch → poll → dispose
/// (PRD §3.2/§3.4). Construct one per Open/auto-launch, call [armAndLaunch],
/// [poll] on resume, and [dispose] when done. Always tears down the native
/// reader via `stopCrashWatch` in [dispose] (also self-disposes at window end).
///
/// Implements [WidgetsBindingObserver] so the host can register it to re-poll on
/// app resume (the user returning to GoCode after the target crashed). The UI
/// wiring (`WidgetsBinding.instance.addObserver`) lives in T-RC4; here we just
/// expose the observer hook so resume re-polls.
class ApkCrashWatcher with WidgetsBindingObserver {
  ApkCrashWatcher({
    required ApkInstaller installer,
    required ApkCrashChannel channel,
    Duration window = kApkCrashWatchWindow,
    void Function(ApkCrashReport report)? onReport,
  })  : _installer = installer,
        _channel = channel,
        _window = window,
        _onReport = onReport;

  final ApkInstaller _installer;
  final ApkCrashChannel _channel;
  final Duration _window;
  final void Function(ApkCrashReport report)? _onReport;

  bool _armed = false;
  bool _disposed = false;
  String? _packageId;
  Timer? _expiryTimer;

  /// The package currently being watched, or `null` if not armed.
  String? get watchedPackageId => _packageId;

  /// True between a successful [armAndLaunch] and [dispose]/window-expiry.
  bool get isArmed => _armed && !_disposed;

  /// Arm the native crash watch FIRST, THEN launch [packageId] — so a launch
  /// crash that fires before Dart could poll is still captured (PRD §3.2). The
  /// watcher self-disposes at the window end. Returns the `openApp` result
  /// (false if the package has no launcher entry). Throws [StateError] if reused
  /// after [dispose].
  Future<bool> armAndLaunch(String packageId) async {
    if (_disposed) {
      throw StateError('ApkCrashWatcher cannot be reused after dispose()');
    }
    await _channel.startCrashWatch(packageId, window: _window);
    _armed = true;
    _packageId = packageId;
    _scheduleExpiry();
    return _installer.openApp(packageId);
  }

  /// Poll the native side for the latest crash report. A detected or
  /// unavailable report is surfaced via the `onReport` callback (never a `none`
  /// report — no false "it crashed" alarm, PRD §3.3). Returns the raw report
  /// (including `none`) for callers that want it. No-op (returns null) when not
  /// armed or already disposed.
  Future<ApkCrashReport?> poll() async {
    if (!_armed || _disposed) return null;
    final report = await _channel.getLastCrash();
    if (report == null) return null;
    if (report.availability != ApkCrashAvailability.none) {
      _onReport?.call(report);
    }
    return report;
  }

  /// Re-poll on app resume (the user returning to GoCode after the target may
  /// have crashed). Other lifecycle states are ignored.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Fire-and-forget; poll() guards against not-armed/disposed.
      unawaited(poll());
    }
  }

  /// Tear down: cancel the expiry timer and stop the native reader. Idempotent.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _armed = false;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    await _channel.stopCrashWatch();
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = Timer(_window, () async {
      // One last poll to surface a crash that landed right at the window edge,
      // then tear down (the native reader self-stops at the same point).
      await poll();
      await dispose();
    });
  }
}

/// The (repo, package) key the [apkLastCrashProvider] family is scoped by — a
/// crash is recorded per installed app, mirroring `ApkDetectQuery`.
@immutable
class ApkCrashKey {
  const ApkCrashKey({
    required this.repo,
    required this.packageId,
    this.gitProvider = 'github',
  });

  final String repo;
  final String packageId;
  final String gitProvider;

  @override
  bool operator ==(Object other) =>
      other is ApkCrashKey &&
      other.repo == repo &&
      other.packageId == packageId &&
      other.gitProvider == gitProvider;

  @override
  int get hashCode => Object.hash(repo, packageId, gitProvider);

  @override
  String toString() =>
      'ApkCrashKey(repo: $repo, packageId: $packageId, gitProvider: $gitProvider)';
}

/// Holds the latest [ApkCrashReport] for one repo/package (or null). Set when a
/// crash surfaces; cleared on a fresh install/rebuild or an explicit dismiss
/// (T-RC4 drives both).
class ApkLastCrashNotifier extends StateNotifier<ApkCrashReport?> {
  ApkLastCrashNotifier() : super(null);

  /// Record the latest surfaced crash (the row affordance reads this).
  void record(ApkCrashReport report) => state = report;

  /// Clear the recorded crash (new install of a higher versionCode, or the user
  /// dismissed the "crashed — fix?" affordance).
  void clear() => state = null;
}

/// The latest crash per repo/package, for the "crashed — fix?" row affordance
/// (PRD §3.4). Keyed so each installed app tracks its own last crash.
final apkLastCrashProvider = StateNotifierProvider.family<ApkLastCrashNotifier,
    ApkCrashReport?, ApkCrashKey>(
  (ref, key) => ApkLastCrashNotifier(),
);

/// Builds a [MethodChannelApkCrashChannel] over the production channel —
/// overridden by tests to inject a fake (same pattern as [apkInstallerProvider]).
final apkCrashChannelProvider = Provider<ApkCrashChannel>((ref) {
  return MethodChannelApkCrashChannel();
});
