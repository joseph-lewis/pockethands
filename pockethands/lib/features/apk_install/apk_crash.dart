// apk_crash.dart — Post-Install Runtime-Crash model + classifier + seed
// (GoCode Post-Install Runtime-Crash Self-Heal Sub-PRD, T-RC1). This is the
// RUNTIME analog of apk_error_dialog.dart's build-failure plumbing: a pure,
// device-free crash value type + a SOLID no-false-alarm classifier + an AI seed
// builder, plus a pure logcat parser that pulls the FIRST fatal block
// attributable to the just-installed package out of a captured logcat dump.
//
// Everything here is pure Dart (no Flutter/material/router/channel imports) so
// it unit-tests with no emulator, adb, or live channel. The native capture
// (T-RC2) and the Dart watcher (T-RC3) feed these functions their input; the
// dialog + Send-to-AI wiring (T-RC4) consumes [classifyApkCrash] +
// [buildApkCrashSeed]. The seed reuses the same one-shot pendingIdeSeed →
// NewChatScreen path as the build-failure flow, but says REBUILD (not just
// reinstall) because a runtime fix changes source.

/// How confident we are about whether the just-installed package crashed.
///
/// - [detected]: an attributable fatal block was parsed from the log.
/// - [none]: the log was readable and contained no attributable fatal (the app
///   is fine, or any fatal belonged to another package) — NOT a crash.
/// - [unavailable]: log access was denied/ambiguous (locked-down device, no
///   READ_LOGS). We could NOT confirm a crash — the UI degrades to the soft
///   "couldn't auto-detect, tell us if it crashed" path. NEVER a false "no
///   crash" claim (PRD §3.1 graceful degrade).
enum ApkCrashAvailability { detected, none, unavailable }

/// The kind of attributable fatal the parser identified (PRD §3.3).
enum ApkCrashKind {
  /// A JVM `FATAL EXCEPTION` block (Flutter/Dart launch crash, Java/Kotlin
  /// uncaught exception, etc.).
  fatalException,

  /// A native `Fatal signal N` (SIGSEGV/SIGABRT/…) death of the target pid.
  nativeSignal,

  /// An `ANR in <package>` (application not responding) block.
  anr,
}

/// A pure, unit-testable runtime-crash report (PRD §1.1). The native side
/// (T-RC2) returns a map matching these fields; the Dart watcher (T-RC3) wraps
/// it. Holds only the attributable fatal block + a bounded tail — never the
/// whole system log (PRD §5 privacy).
class ApkCrashReport {
  const ApkCrashReport({
    required this.packageId,
    required this.availability,
    required this.capturedAt,
    this.crashKind,
    this.exceptionClass,
    this.topFrames = const <String>[],
    this.fileLine,
    this.logTail = '',
    this.pid,
  });

  /// The just-installed package this report is scoped to.
  final String packageId;

  /// Whether a crash was detected / not seen / unconfirmable.
  final ApkCrashAvailability availability;

  /// When the report was produced (the watch instant).
  final DateTime capturedAt;

  /// The attributable fatal's kind, when [availability] == detected.
  final ApkCrashKind? crashKind;

  /// The exception class / signal name (e.g. `java.lang.IllegalStateException`,
  /// `SIGSEGV (signal 11)`, `ANR`). Null when no fatal was attributed.
  final String? exceptionClass;

  /// The top stack frames of the attributable fatal (bounded — PRD §5).
  final List<String> topFrames;

  /// The first resolvable project `file:line` (e.g. `MainActivity.kt:42`), when
  /// a frame points at the target package's own source. Null otherwise.
  final String? fileLine;

  /// A bounded tail of the raw fatal block (for the dialog preview + the seed).
  final String logTail;

  /// The crashed process id, when parseable.
  final int? pid;

  /// A real, attributed fatal we can plausibly surface + send to AI.
  bool get isDetectedFatal =>
      availability == ApkCrashAvailability.detected &&
      exceptionClass != null &&
      exceptionClass!.isNotEmpty;

  /// No crash was seen, but the log WAS readable (do not alarm the user).
  factory ApkCrashReport.none({
    required String packageId,
    required DateTime capturedAt,
  }) =>
      ApkCrashReport(
        packageId: packageId,
        availability: ApkCrashAvailability.none,
        capturedAt: capturedAt,
      );

  /// Log access was denied/ambiguous — we could not confirm a crash (soft path,
  /// never a false "no crash"). PRD §3.1.
  factory ApkCrashReport.unavailable({
    required String packageId,
    required DateTime capturedAt,
    String logTail = '',
  }) =>
      ApkCrashReport(
        packageId: packageId,
        availability: ApkCrashAvailability.unavailable,
        capturedAt: capturedAt,
        logTail: logTail,
      );
}

/// The outcome of [classifyApkCrash] (PRD §3.3) — mirrors `isApkErrorAiFixable`
/// for the build flow but carries the crash kind + a stable dedupe signature.
class ApkCrashClassification {
  const ApkCrashClassification({
    required this.aiFixable,
    required this.kind,
    required this.signature,
  });

  /// True only for a real, attributed fatal with an exception class — gates
  /// whether GoCode auto-surfaces the HARD crash dialog + an AI seed. False for
  /// none/unavailable/empty (no false alarms; the soft path is a separate UX
  /// decision keyed off [kind] == 'unavailable').
  final bool aiFixable;

  /// One of: `fatal_exception` | `native_signal` | `anr` | `none` |
  /// `unavailable`.
  final String kind;

  /// A stable per-session dedupe key (exceptionClass + first frame/file:line) so
  /// the same crash does not re-prompt twice (PRD §3.3). Empty when no fatal.
  final String signature;
}

/// Classify a crash report into the AI-fixable gate + kind + signature
/// (PRD §3.3, the SOLID no-false-alarm rule). Null / none / unavailable / a
/// detected-but-classless report never count as an AI-fixable crash.
ApkCrashClassification classifyApkCrash(ApkCrashReport? report) {
  if (report == null) {
    return const ApkCrashClassification(
        aiFixable: false, kind: 'none', signature: '');
  }
  switch (report.availability) {
    case ApkCrashAvailability.unavailable:
      // Couldn't confirm — soft path only, never an auto hard-claim.
      return const ApkCrashClassification(
          aiFixable: false, kind: 'unavailable', signature: '');
    case ApkCrashAvailability.none:
      return const ApkCrashClassification(
          aiFixable: false, kind: 'none', signature: '');
    case ApkCrashAvailability.detected:
      if (!report.isDetectedFatal) {
        // Marked detected but no class attributed — treat as no-alarm.
        return const ApkCrashClassification(
            aiFixable: false, kind: 'none', signature: '');
      }
      final kind = _kindString(report.crashKind);
      final anchor = report.fileLine ??
          (report.topFrames.isNotEmpty ? report.topFrames.first.trim() : '');
      final signature = '${report.exceptionClass}|$anchor';
      return ApkCrashClassification(
          aiFixable: true, kind: kind, signature: signature);
  }
}

String _kindString(ApkCrashKind? kind) {
  switch (kind) {
    case ApkCrashKind.fatalException:
      return 'fatal_exception';
    case ApkCrashKind.nativeSignal:
      return 'native_signal';
    case ApkCrashKind.anr:
      return 'anr';
    case null:
      return 'fatal_exception';
  }
}

String _kindLabel(ApkCrashKind? kind) {
  switch (kind) {
    case ApkCrashKind.fatalException:
      return 'uncaught exception (FATAL EXCEPTION)';
    case ApkCrashKind.nativeSignal:
      return 'native crash (fatal signal)';
    case ApkCrashKind.anr:
      return 'ANR (application not responding)';
    case null:
      return 'runtime crash';
  }
}

/// Soft cap on how much logcat we inline into the seed (mirrors
/// [kApkErrorSeedMaxLogChars]); a tombstone/ANR can be long, so keep the TAIL
/// where the fatal lives.
const int kApkCrashSeedMaxLogChars = 6000;

/// Build the seed first-message for the runtime-crash "Send to AI" self-heal
/// (PRD §3.5). Mirrors `buildApkErrorSeed` but frames the task as a RUNTIME
/// crash and tells the agent to REBUILD + reinstall (a source fix needs a fresh
/// APK — reinstalling the same build won't help). Pure + exposed so it
/// unit-tests with no router or live build. Works even for an unconfirmed
/// (unavailable) crash the user asserts — the agent will ask for detail.
String buildApkCrashSeed({
  required String repo,
  required String gitProvider,
  String? ref,
  String? moduleDir,
  required ApkCrashReport crash,
}) {
  final out = StringBuffer()
    ..writeln(
      'The GoCode-installed Android app CRASHED at runtime — it built and '
      'installed fine, but it dies when opened (a launch/early-runtime crash). '
      'Please read the relevant code, fix the runtime bug if you can, '
      'commit/push per my git settings, then tell me to REBUILD + reinstall '
      '(a source fix changes the code, so the APK must be rebuilt — '
      'reinstalling the same build will NOT help). If the fix needs secrets, '
      'native config, or device-specific setup you can\'t supply, say so '
      'clearly.',
    )
    ..writeln()
    ..writeln('Repo: $repo ($gitProvider)')
    ..writeln('Ref: ${(ref != null && ref.isNotEmpty) ? ref : '(default branch)'}')
    ..writeln(
      'Module: ${(moduleDir != null && moduleDir.isNotEmpty) ? moduleDir : '(repo root)'}',
    )
    ..writeln('Crash type: ${_kindLabel(crash.crashKind)}');

  if (crash.availability == ApkCrashAvailability.unavailable) {
    out.writeln(
      'Note: GoCode could NOT auto-capture the crash log on this device, so the '
      'details below may be empty — I am reporting that the app crashed; please '
      'ask me for what I saw if you need more.',
    );
  }

  final exceptionClass = crash.exceptionClass?.trim();
  out.writeln(
    'Exception: ${(exceptionClass != null && exceptionClass.isNotEmpty) ? exceptionClass : '(not captured)'}',
  );
  if (crash.fileLine != null && crash.fileLine!.trim().isNotEmpty) {
    out.writeln('Where: ${crash.fileLine!.trim()}');
  }
  if (crash.pid != null) out.writeln('PID: ${crash.pid}');

  if (crash.topFrames.isNotEmpty) {
    out
      ..writeln()
      ..writeln('Top frames:');
    for (final frame in crash.topFrames) {
      out.writeln(frame.trim());
    }
  }

  final log = crash.logTail.trim();
  if (log.isNotEmpty) {
    var tail = log;
    var truncated = false;
    if (tail.length > kApkCrashSeedMaxLogChars) {
      tail = tail.substring(tail.length - kApkCrashSeedMaxLogChars);
      truncated = true;
    }
    out
      ..writeln()
      ..writeln('Crash log${truncated ? ' (tail)' : ''}:')
      ..writeln('```')
      ..writeln(tail)
      ..writeln('```');
  }
  return out.toString().trim();
}

// ---------------------------------------------------------------------------
// Pure logcat parser (PRD §3.1/§3.3). Extracts the FIRST fatal block
// attributable to [packageId] from a captured logcat dump. Returns null when no
// attributable fatal is present (clean log OR a foreign-package fatal) — the
// caller maps that to ApkCrashReport.none. The "unavailable" (denied) case is
// the native layer's call, not the parser's: it never sees a denied log.
// ---------------------------------------------------------------------------

/// Max frames retained per crash (bounded for privacy + context — PRD §5).
const int _kMaxFrames = 14;

/// Max raw lines kept as the captured log tail.
const int _kMaxTailLines = 80;

final RegExp _briefPrefix =
    RegExp(r'^[VDIWEFA]/[^()]*\(\s*(\d+)\):\s?(.*)$');
final RegExp _threadTimePrefix = RegExp(
    r'^\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\.\d+\s+(\d+)\s+\d+\s+[VDIWEFA]\s+[^:]*:\s?(.*)$');
final RegExp _processLine =
    RegExp(r'Process:\s*([A-Za-z0-9_.]+),\s*PID:\s*(\d+)');
final RegExp _throwableLine =
    RegExp(r'^(Caused by:\s*)?([A-Za-z_$][A-Za-z0-9_$.]*(?:Exception|Error|Throwable))');
final RegExp _fatalSignalLine =
    RegExp(r'Fatal signal\s+(\d+)\s*\(([A-Z]+)\)');
final RegExp _anrLine = RegExp(r'^ANR in\s+([A-Za-z0-9_.]+)');
final RegExp _fileLineRe = RegExp(r'([A-Za-z0-9_]+\.(?:kt|java|dart)):(\d+)');
final RegExp _angleAttribution = RegExp(r'>>>\s*([A-Za-z0-9_.]+)\s*<<<');

/// Strip a logcat line's `LEVEL/Tag(pid):` or threadtime prefix to its payload.
/// Returns (pid?, payload). A line with no recognizable prefix is treated as
/// already-bare payload.
({int? pid, String payload}) _strip(String line) {
  final brief = _briefPrefix.firstMatch(line);
  if (brief != null) {
    return (pid: int.tryParse(brief.group(1)!), payload: brief.group(2)!);
  }
  final tt = _threadTimePrefix.firstMatch(line);
  if (tt != null) {
    return (pid: int.tryParse(tt.group(1)!), payload: tt.group(2)!);
  }
  return (pid: null, payload: line);
}

/// Parse the first fatal block attributable to [packageId]. See file header.
ApkCrashReport? parseFatalBlock(
  String logcat, {
  required String packageId,
  DateTime? capturedAt,
}) {
  final at = capturedAt ?? DateTime.now();
  final raw = logcat.split('\n');
  final payloads = <String>[];
  final pids = <int?>[];
  for (final line in raw) {
    final s = _strip(line);
    payloads.add(s.payload);
    pids.add(s.pid);
  }

  for (var i = 0; i < payloads.length; i++) {
    final p = payloads[i].trimRight();
    if (p.startsWith('FATAL EXCEPTION')) {
      final r = _parseJavaFatal(raw, payloads, pids, i, packageId, at);
      if (r != null) return r;
    } else if (p.contains('Fatal signal')) {
      final r = _parseNativeSignal(raw, payloads, pids, i, packageId, at);
      if (r != null) return r;
    } else if (_anrLine.hasMatch(p.trimLeft())) {
      final r = _parseAnr(raw, payloads, pids, i, packageId, at);
      if (r != null) return r;
    }
  }
  return null;
}

ApkCrashReport? _parseJavaFatal(
  List<String> raw,
  List<String> payloads,
  List<int?> pids,
  int start,
  String packageId,
  DateTime at,
) {
  final end = (start + 60).clamp(0, payloads.length);
  int? pid;
  var attributed = false;
  String? exceptionClass;
  final frames = <String>[];

  for (var i = start; i < end; i++) {
    final p = payloads[i].trim();
    final proc = _processLine.firstMatch(p);
    if (proc != null) {
      if (proc.group(1) == packageId) {
        attributed = true;
        pid = int.tryParse(proc.group(2)!);
      } else {
        // A FATAL block for a DIFFERENT package — not attributable to us.
        return null;
      }
      continue;
    }
    if (exceptionClass == null) {
      final thr = _throwableLine.firstMatch(p);
      if (thr != null && !p.startsWith('at ')) {
        exceptionClass = thr.group(2);
      }
    }
    if (p.startsWith('at ') && frames.length < _kMaxFrames) {
      frames.add(p);
    }
  }

  if (!attributed || exceptionClass == null) return null;
  return ApkCrashReport(
    packageId: packageId,
    availability: ApkCrashAvailability.detected,
    capturedAt: at,
    crashKind: ApkCrashKind.fatalException,
    exceptionClass: exceptionClass,
    topFrames: List<String>.unmodifiable(frames),
    fileLine: _firstProjectFileLine(frames, packageId),
    pid: pid,
    logTail: _tail(raw, start),
  );
}

ApkCrashReport? _parseNativeSignal(
  List<String> raw,
  List<String> payloads,
  List<int?> pids,
  int start,
  String packageId,
  DateTime at,
) {
  final end = (start + 60).clamp(0, payloads.length);
  final signalMatch = _fatalSignalLine.firstMatch(payloads[start]);
  if (signalMatch == null) return null;

  var attributed = false;
  int? pid = pids[start];
  final frames = <String>[];

  for (var i = start; i < end; i++) {
    final p = payloads[i].trim();
    if (!attributed) {
      final angle = _angleAttribution.firstMatch(p);
      if (angle != null && angle.group(1) == packageId) {
        attributed = true;
      } else if (p.contains('($packageId)') || p.contains(' $packageId ')) {
        attributed = true;
      }
    }
    final pidMatch = RegExp(r'\bpid:\s*(\d+)').firstMatch(p);
    if (pidMatch != null) pid = int.tryParse(pidMatch.group(1)!);
    if (p.startsWith('#') && frames.length < _kMaxFrames) {
      frames.add(p);
    }
  }

  if (!attributed) return null;
  final signal = 'signal ${signalMatch.group(1)} (${signalMatch.group(2)})';
  return ApkCrashReport(
    packageId: packageId,
    availability: ApkCrashAvailability.detected,
    capturedAt: at,
    crashKind: ApkCrashKind.nativeSignal,
    exceptionClass: signal,
    topFrames: List<String>.unmodifiable(frames),
    fileLine: _firstProjectFileLine(frames, packageId),
    pid: pid,
    logTail: _tail(raw, start),
  );
}

ApkCrashReport? _parseAnr(
  List<String> raw,
  List<String> payloads,
  List<int?> pids,
  int start,
  String packageId,
  DateTime at,
) {
  final anr = _anrLine.firstMatch(payloads[start].trim());
  if (anr == null || anr.group(1) != packageId) return null;

  final end = (start + 20).clamp(0, payloads.length);
  int? pid;
  String? reason;
  for (var i = start; i < end; i++) {
    final p = payloads[i].trim();
    final pidMatch = RegExp(r'^PID:\s*(\d+)').firstMatch(p);
    if (pidMatch != null) pid = int.tryParse(pidMatch.group(1)!);
    final reasonMatch = RegExp(r'^Reason:\s*(.+)$').firstMatch(p);
    if (reasonMatch != null) reason ??= reasonMatch.group(1)!.trim();
  }

  return ApkCrashReport(
    packageId: packageId,
    availability: ApkCrashAvailability.detected,
    capturedAt: at,
    crashKind: ApkCrashKind.anr,
    exceptionClass: reason != null && reason.isNotEmpty ? 'ANR: $reason' : 'ANR',
    topFrames: const <String>[],
    fileLine: null,
    pid: pid,
    logTail: _tail(raw, start),
  );
}

/// First frame that points at the target package's own source (or any Dart
/// frame), reduced to `file.ext:line`. Null when no project frame resolves.
String? _firstProjectFileLine(List<String> frames, String packageId) {
  String? fallback;
  for (final frame in frames) {
    final m = _fileLineRe.firstMatch(frame);
    if (m == null) continue;
    final fileLine = '${m.group(1)}:${m.group(2)}';
    final isProject = frame.contains(packageId) ||
        frame.contains('package:') ||
        frame.contains('.dart');
    if (isProject) return fileLine;
    fallback ??= fileLine;
  }
  return fallback;
}

/// A bounded raw-line tail of the fatal block, starting at the anchor.
String _tail(List<String> raw, int start) {
  final end = (start + _kMaxTailLines).clamp(0, raw.length);
  return raw.sublist(start, end).join('\n').trim();
}
