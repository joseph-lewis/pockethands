// T-RC1 — the pure runtime-crash model + classifier + seed + logcat parser
// (GoCode Post-Install Runtime-Crash Self-Heal Sub-PRD §3.1/§3.3/§3.5). These
// tests lock the three decision points (did the target package crash? is it
// AI-fixable? what does the seed carry?) against captured-style logcat fixtures,
// with no emulator, adb, device, or router — the full crash→SendToAI→fix loop
// is the deferred emulator/E2E step (T-RC2/T-RC4/T-RC6).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_crash.dart';

const String _pkg = 'com.example.crashy';
final DateTime _at = DateTime.utc(2026, 6, 6, 20, 39, 15);

/// A Flutter/JVM launch crash: `FATAL EXCEPTION` block attributed to [_pkg],
/// with a project frame (`MainActivity.kt:42`) resolvable for file:line.
const String _flutterCrashLog = '''
06-06 20:39:15.090  4567  4567 I ActivityManager: Start proc com.example.crashy
06-06 20:39:15.100  4567  4567 E AndroidRuntime: FATAL EXCEPTION: main
06-06 20:39:15.100  4567  4567 E AndroidRuntime: Process: com.example.crashy, PID: 4567
06-06 20:39:15.100  4567  4567 E AndroidRuntime: java.lang.IllegalStateException: Bad state: crashy boot failed
06-06 20:39:15.100  4567  4567 E AndroidRuntime: 	at android.app.ActivityThread.performLaunchActivity(ActivityThread.java:3782)
06-06 20:39:15.100  4567  4567 E AndroidRuntime: 	at com.example.crashy.MainActivity.onCreate(MainActivity.kt:42)
06-06 20:39:15.100  4567  4567 E AndroidRuntime: 	at com.example.crashy.Boot.init(Boot.kt:17)
''';

/// A native SIGSEGV death of [_pkg], with a tombstone DEBUG backtrace.
const String _nativeSignalLog = '''
06-06 20:39:16.200  4600  4600 F libc    : Fatal signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0 in tid 4600 (com.example.crashy), pid 4600 (com.example.crashy)
06-06 20:39:16.300  4600  4600 F DEBUG   : *** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
06-06 20:39:16.300  4600  4600 F DEBUG   : pid: 4600, tid: 4600, name: com.example.crashy  >>> com.example.crashy <<<
06-06 20:39:16.300  4600  4600 F DEBUG   : signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0
06-06 20:39:16.300  4600  4600 F DEBUG   :     #00 pc 0000000000012abc  /data/app/com.example.crashy/lib/arm64/libnative.so (crashy_boom+12)
06-06 20:39:16.300  4600  4600 F DEBUG   :     #01 pc 0000000000034def  /data/app/com.example.crashy/lib/arm64/libnative.so
''';

/// An `ANR in <pkg>` block attributed to [_pkg].
const String _anrLog = '''
06-06 20:39:17.000  1000  1010 E ActivityManager: ANR in com.example.crashy (com.example.crashy/.MainActivity)
06-06 20:39:17.000  1000  1010 E ActivityManager: PID: 4567
06-06 20:39:17.000  1000  1010 E ActivityManager: Reason: Input dispatching timed out
06-06 20:39:17.000  1000  1010 E ActivityManager: Load: 12.0 / 8.0 / 6.0
''';

/// A perfectly normal launch — no fatal anywhere.
const String _cleanLog = '''
06-06 20:39:15.090  4567  4567 I ActivityManager: Start proc com.example.crashy
06-06 20:39:15.200  4567  4567 I flutter : The Dart VM service is listening
06-06 20:39:15.400  4567  4567 I flutter : crashy is up and running
06-06 20:39:16.000  4567  4567 D InsetsController: show(...)
''';

/// A FATAL EXCEPTION belonging to a DIFFERENT package — must NOT attribute.
const String _foreignCrashLog = '''
06-06 20:39:15.100  9999  9999 E AndroidRuntime: FATAL EXCEPTION: main
06-06 20:39:15.100  9999  9999 E AndroidRuntime: Process: com.other.app, PID: 9999
06-06 20:39:15.100  9999  9999 E AndroidRuntime: java.lang.NullPointerException: not ours
06-06 20:39:15.100  9999  9999 E AndroidRuntime: 	at com.other.app.Thing.go(Thing.java:9)
''';

void main() {
  group('parseFatalBlock — Flutter/JVM FATAL EXCEPTION', () {
    test('attributes a launch crash and extracts class + file:line + pid', () {
      final r = parseFatalBlock(_flutterCrashLog, packageId: _pkg, capturedAt: _at);
      expect(r, isNotNull);
      expect(r!.availability, ApkCrashAvailability.detected);
      expect(r.crashKind, ApkCrashKind.fatalException);
      expect(r.exceptionClass, 'java.lang.IllegalStateException');
      expect(r.fileLine, 'MainActivity.kt:42');
      expect(r.pid, 4567);
      expect(r.packageId, _pkg);
      expect(r.isDetectedFatal, isTrue);
      expect(r.topFrames, isNotEmpty);
      expect(r.logTail, contains('FATAL EXCEPTION'));
    });
  });

  group('parseFatalBlock — native signal', () {
    test('attributes a SIGSEGV death of the target pid', () {
      final r = parseFatalBlock(_nativeSignalLog, packageId: _pkg, capturedAt: _at);
      expect(r, isNotNull);
      expect(r!.crashKind, ApkCrashKind.nativeSignal);
      expect(r.exceptionClass, 'signal 11 (SIGSEGV)');
      expect(r.pid, 4600);
      expect(r.fileLine, isNull); // no source frame in a native tombstone
      expect(r.topFrames.where((f) => f.startsWith('#')), isNotEmpty);
    });
  });

  group('parseFatalBlock — ANR', () {
    test('attributes an ANR in the target package', () {
      final r = parseFatalBlock(_anrLog, packageId: _pkg, capturedAt: _at);
      expect(r, isNotNull);
      expect(r!.crashKind, ApkCrashKind.anr);
      expect(r.exceptionClass, contains('ANR'));
      expect(r.exceptionClass, contains('Input dispatching timed out'));
      expect(r.pid, 4567);
    });
  });

  group('parseFatalBlock — no-crash cases (SOLID, no false alarms)', () {
    test('clean log → null (caller maps to none)', () {
      expect(parseFatalBlock(_cleanLog, packageId: _pkg, capturedAt: _at), isNull);
    });

    test('foreign-package fatal → null (not attributable)', () {
      expect(
        parseFatalBlock(_foreignCrashLog, packageId: _pkg, capturedAt: _at),
        isNull,
      );
    });

    test('empty log → null', () {
      expect(parseFatalBlock('', packageId: _pkg, capturedAt: _at), isNull);
    });
  });

  group('classifyApkCrash — gates infra-vs-repo (PRD §3.3)', () {
    test('detected Flutter crash → aiFixable with signature', () {
      final r = parseFatalBlock(_flutterCrashLog, packageId: _pkg, capturedAt: _at);
      final c = classifyApkCrash(r);
      expect(c.aiFixable, isTrue);
      expect(c.kind, 'fatal_exception');
      expect(c.signature, contains('java.lang.IllegalStateException'));
      expect(c.signature, contains('MainActivity.kt:42'));
    });

    test('detected native signal → aiFixable, native_signal kind', () {
      final c = classifyApkCrash(
          parseFatalBlock(_nativeSignalLog, packageId: _pkg, capturedAt: _at));
      expect(c.aiFixable, isTrue);
      expect(c.kind, 'native_signal');
    });

    test('detected ANR → aiFixable, anr kind', () {
      final c = classifyApkCrash(
          parseFatalBlock(_anrLog, packageId: _pkg, capturedAt: _at));
      expect(c.aiFixable, isTrue);
      expect(c.kind, 'anr');
    });

    test('null / none → not aiFixable, none kind, empty signature', () {
      for (final r in <ApkCrashReport?>[
        null,
        ApkCrashReport.none(packageId: _pkg, capturedAt: _at),
      ]) {
        final c = classifyApkCrash(r);
        expect(c.aiFixable, isFalse);
        expect(c.kind, 'none');
        expect(c.signature, isEmpty);
      }
    });

    test('denied → unavailable (soft path, not aiFixable, never a hard claim)',
        () {
      final c = classifyApkCrash(
          ApkCrashReport.unavailable(packageId: _pkg, capturedAt: _at));
      expect(c.aiFixable, isFalse);
      expect(c.kind, 'unavailable');
    });
  });

  group('buildApkCrashSeed — runtime self-heal seed (PRD §3.5)', () {
    test('carries class + file:line + tail and says rebuild + reinstall', () {
      final r = parseFatalBlock(_flutterCrashLog, packageId: _pkg, capturedAt: _at)!;
      final seed = buildApkCrashSeed(
        repo: 'me/crashy',
        gitProvider: 'github',
        ref: 'main',
        moduleDir: 'app',
        crash: r,
      );
      expect(seed, contains('me/crashy (github)'));
      expect(seed, contains('Ref: main'));
      expect(seed, contains('java.lang.IllegalStateException'));
      expect(seed, contains('MainActivity.kt:42'));
      expect(seed, contains('FATAL EXCEPTION')); // the log tail rode along
      // REBUILD, not just reinstall — a source fix needs a fresh APK.
      expect(seed.toLowerCase(), contains('rebuild'));
      expect(seed.toLowerCase(), contains('reinstall'));
      expect(seed.toLowerCase(), contains('crashed at runtime'));
    });

    test('caps an oversized log tail to the last kApkCrashSeedMaxLogChars', () {
      final big = StringBuffer()
        ..writeln(
            '06-06 20:39:15.100  4567  4567 E AndroidRuntime: FATAL EXCEPTION: main')
        ..writeln(
            '06-06 20:39:15.100  4567  4567 E AndroidRuntime: Process: $_pkg, PID: 4567')
        ..writeln(
            '06-06 20:39:15.100  4567  4567 E AndroidRuntime: java.lang.IllegalStateException: boom');
      for (var i = 0; i < 4000; i++) {
        big.writeln(
            '06-06 20:39:15.100  4567  4567 E AndroidRuntime: 	at com.example.crashy.Frame$i.run(Frame.kt:$i)');
      }
      final r = parseFatalBlock(big.toString(), packageId: _pkg, capturedAt: _at)!;
      final seed = buildApkCrashSeed(
        repo: 'me/crashy',
        gitProvider: 'github',
        crash: r,
      );
      // The seed body + the capped tail stay bounded (tail ≤ cap + framing).
      expect(seed.length, lessThan(kApkCrashSeedMaxLogChars + 4000));
    });

    test('unavailable crash still seeds a usable message (user asserts crash)',
        () {
      final seed = buildApkCrashSeed(
        repo: 'me/crashy',
        gitProvider: 'github',
        crash: ApkCrashReport.unavailable(packageId: _pkg, capturedAt: _at),
      );
      expect(seed.toLowerCase(), contains('could not auto-capture'));
      expect(seed.toLowerCase(), contains('rebuild'));
    });
  });

  // T-E5 (PRD §2.5 runtime-crash) — REAL logcat, not a synthetic fixture. The
  // fixture below is a verbatim `adb -s emulator-5554 logcat -b crash -d` dump
  // captured 2026-06-07 from a genuine on-device FATAL EXCEPTION (a real
  // `am crash` against com.android.settings on the live emulator-5554). It locks
  // the parser against the REAL Android threadtime crash-buffer format — proving
  // no drift between parseFatalBlock and what a real device emits (the exact
  // shape the native getLastCrash channel returns). See
  // docs/test-reports/2026-06-06-apk-real-e2e/T-E5-error-and-crash.md.
  group('parseFatalBlock — REAL adb logcat -b crash (T-E5, no parser drift)', () {
    const realPkg = 'com.android.settings';
    final realLog = File(
      'test/features/apk_install/fixtures/'
      'real_logcat_crash_emulator5554.txt',
    ).readAsStringSync();

    test('parses a real device crash buffer: class + pid attributed', () {
      final r = parseFatalBlock(realLog, packageId: realPkg, capturedAt: _at);
      expect(r, isNotNull, reason: 'real FATAL EXCEPTION must be detected');
      expect(r!.availability, ApkCrashAvailability.detected);
      expect(r.crashKind, ApkCrashKind.fatalException);
      expect(r.exceptionClass,
          'android.app.RemoteServiceException\$CrashedByAdbException');
      expect(r.pid, 9399);
      expect(r.topFrames, isNotEmpty);
    });

    test('classifies the real crash as AI-fixable with a signature', () {
      final c = classifyApkCrash(
          parseFatalBlock(realLog, packageId: realPkg, capturedAt: _at));
      expect(c.aiFixable, isTrue);
      expect(c.kind, 'fatal_exception');
      expect(c.signature, isNotEmpty);
    });

    test('a real crash for a DIFFERENT package is not attributed', () {
      // Same real dump, but asked about an unrelated package → no false alarm.
      expect(
        parseFatalBlock(realLog, packageId: 'com.example.notus', capturedAt: _at),
        isNull,
      );
    });
  });
}
