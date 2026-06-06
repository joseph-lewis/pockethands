// T-IA7 — the "Send to AI" self-heal surface (GoCode Build & Install APK
// Sub-PRD §3.6). These tests lock the two pure decision points (is a failure
// AI-fixable? what does the seed message carry?) plus the dialog's button
// contract, with no live server, device, or router — the full
// fail→SendToAI→fix loop is the manual/E2E verify step.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_build_service.dart';
import 'package:pockethands/features/apk_install/apk_error_dialog.dart';

ApkBuildResult _failure({
  Map<String, String>? classified,
  String? stage,
  String? reason,
  String? logTail,
}) {
  return ApkBuildResult(
    buildId: 'b1',
    status: ApkBuildStage.error,
    errorStage: stage,
    errorReason: reason,
    logTail: logTail,
    classified: classified,
  );
}

void main() {
  group('isApkErrorAiFixable', () {
    test('true for a classified repo/setup error', () {
      expect(
        isApkErrorAiFixable(_failure(classified: {'kind': 'compile_error'})),
        isTrue,
      );
      expect(
        isApkErrorAiFixable(
            _failure(classified: {'kind': 'gradle_version_mismatch'})),
        isTrue,
      );
    });

    test('false for an infra/operator kind (PRD §3.6 boundary)', () {
      for (final kind in kApkInfraErrorKinds) {
        expect(
          isApkErrorAiFixable(_failure(classified: {'kind': kind})),
          isFalse,
          reason: 'infra kind "$kind" must not be sent to the user AI',
        );
      }
    });

    test('false when unclassified, null, or not an error', () {
      expect(isApkErrorAiFixable(null), isFalse);
      expect(isApkErrorAiFixable(_failure()), isFalse);
      expect(isApkErrorAiFixable(_failure(classified: {'kind': ''})), isFalse);
      expect(
        isApkErrorAiFixable(const ApkBuildResult(
          buildId: 'ok',
          status: ApkBuildStage.ok,
          classified: {'kind': 'compile_error'},
        )),
        isFalse,
      );
    });
  });

  group('buildApkErrorSeed', () {
    test('carries repo, ref, module, stage, kind, hint, file:line, log tail',
        () {
      final seed = buildApkErrorSeed(
        repo: 'me/app',
        gitProvider: 'gitlab',
        ref: 'feature/x',
        moduleDir: 'apps/mobile',
        result: _failure(
          stage: 'building',
          classified: {
            'kind': 'gradle_version_mismatch',
            'hint': 'Bump the AGP plugin to 8.x',
            'file': 'android/build.gradle',
            'line': '12',
          },
          logTail: 'FAILURE: Build failed with an exception.',
        ),
      );
      expect(seed, contains('me/app (gitlab)'));
      expect(seed, contains('feature/x'));
      expect(seed, contains('apps/mobile'));
      expect(seed, contains('Failed stage: building'));
      expect(seed, contains('gradle_version_mismatch'));
      expect(seed, contains('Bump the AGP plugin to 8.x'));
      expect(seed, contains('android/build.gradle:12'));
      expect(seed, contains('FAILURE: Build failed with an exception.'));
      // It must ask the agent to fix-then-tell-the-user-to-reinstall.
      expect(seed.toLowerCase(), contains('install again'));
    });

    test('falls back gracefully with no ref / module / classification', () {
      final seed = buildApkErrorSeed(
        repo: 'me/app',
        gitProvider: 'github',
        result: _failure(reason: 'boom'),
      );
      expect(seed, contains('(default branch)'));
      expect(seed, contains('(repo root)'));
      expect(seed, contains('Error kind: boom'));
    });

    test('truncates an oversized log tail and marks it', () {
      final huge = 'x' * (kApkErrorSeedMaxLogChars + 5000);
      final seed = buildApkErrorSeed(
        repo: 'me/app',
        gitProvider: 'github',
        result: _failure(
          classified: {'kind': 'compile_error'},
          logTail: huge,
        ),
      );
      expect(seed, contains('Build log (tail):'));
      // The inlined log must be capped to the soft limit (the full 11k-char
      // log is never inlined whole; a few stray 'x' live in the boilerplate).
      final xs = 'x'.allMatches(seed).length;
      expect(xs, lessThan(kApkErrorSeedMaxLogChars + 100));
      expect(xs, greaterThan(kApkErrorSeedMaxLogChars - 100));
    });
  });

  group('ApkBuildErrorDialog', () {
    Future<bool?> pumpAndChoose(
      WidgetTester tester, {
      required ApkBuildResult result,
      required Key tapKey,
    }) async {
      bool? choice;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  choice = await showApkErrorDialog(context, result: result);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('apk-error-dialog')), findsOneWidget);
      await tester.tap(find.byKey(tapKey));
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('renders the summary, cause, and both actions', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ApkBuildErrorDialog(
              result: _failure(
                classified: {'kind': 'compile_error', 'hint': 'fix line 9'},
                logTail: 'error: missing semicolon',
              ),
            ),
          ),
        ),
      );
      expect(find.text('Build failed'), findsOneWidget);
      expect(find.textContaining('fix line 9'), findsOneWidget);
      expect(find.textContaining('compile_error'), findsOneWidget);
      expect(find.byKey(const ValueKey('apk-send-to-ai-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('apk-error-close-button')), findsOneWidget);
    });

    testWidgets('Send to AI resolves true', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        result: _failure(classified: {'kind': 'compile_error'}),
        tapKey: const ValueKey('apk-send-to-ai-button'),
      );
      expect(choice, isTrue);
    });

    testWidgets('Close resolves false', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        result: _failure(classified: {'kind': 'compile_error'}),
        tapKey: const ValueKey('apk-error-close-button'),
      );
      expect(choice, isFalse);
    });
  });
}
