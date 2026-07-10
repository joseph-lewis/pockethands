// T-W7 — the web "Send to AI" self-heal surface (GoCode Web App
// Build→Host→Install Sub-PRD §3.6). Mirrors the APK error-dialog tests: it locks
// the two pure decision points (is a failure AI-fixable? what does the seed
// carry?) plus the dialog's button contract, with no live server/device/router.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_error_dialog.dart';

WebDeployResult _failure({
  Map<String, String>? classified,
  String? stage,
  String? reason,
  String? logTail,
}) {
  return WebDeployResult(
    deployId: 'd1',
    status: WebDeployStage.error,
    errorStage: stage,
    errorReason: reason,
    logTail: logTail,
    classified: classified,
  );
}

void main() {
  group('isWebErrorAiFixable', () {
    test('true for a classified repo/setup error', () {
      expect(
        isWebErrorAiFixable(_failure(classified: {'kind': 'build_error'})),
        isTrue,
      );
      expect(
        isWebErrorAiFixable(_failure(classified: {'kind': 'missing_script'})),
        isTrue,
      );
    });

    test('false for an infra/operator kind (PRD §3.6 boundary)', () {
      for (final kind in kWebInfraErrorKinds) {
        expect(
          isWebErrorAiFixable(_failure(classified: {'kind': kind})),
          isFalse,
          reason: 'infra kind "$kind" must not be sent to the user AI',
        );
      }
    });

    test('needs_container_mode is an operator concern, not AI-fixable', () {
      expect(
        isWebErrorAiFixable(
          _failure(classified: {'kind': 'needs_container_mode'}),
        ),
        isFalse,
      );
    });

    test('false when unclassified, null, or not an error', () {
      expect(isWebErrorAiFixable(null), isFalse);
      expect(isWebErrorAiFixable(_failure()), isFalse);
      expect(isWebErrorAiFixable(_failure(classified: {'kind': ''})), isFalse);
      expect(
        isWebErrorAiFixable(
          const WebDeployResult(
            deployId: 'ok',
            status: WebDeployStage.ready,
            classified: {'kind': 'build_error'},
          ),
        ),
        isFalse,
      );
    });
  });

  group('buildWebErrorSeed', () {
    test(
      'carries repo, ref, module, stage, kind, hint, file:line, log tail',
      () {
        final seed = buildWebErrorSeed(
          repo: 'me/site',
          gitProvider: 'gitlab',
          ref: 'feature/x',
          moduleDir: 'apps/web',
          result: _failure(
            stage: 'building',
            classified: {
              'kind': 'build_error',
              'hint': 'Add a build script to package.json',
              'file': 'package.json',
              'line': '7',
            },
            logTail: 'npm ERR! missing script: build',
          ),
        );
        expect(seed, contains('me/site (gitlab)'));
        expect(seed, contains('feature/x'));
        expect(seed, contains('apps/web'));
        expect(seed, contains('Failed stage: building'));
        expect(seed, contains('build_error'));
        expect(seed, contains('Add a build script to package.json'));
        expect(seed, contains('package.json:7'));
        expect(seed, contains('npm ERR! missing script: build'));
        expect(seed.toLowerCase(), contains('install again'));
      },
    );

    test('falls back gracefully with no ref / module / classification', () {
      final seed = buildWebErrorSeed(
        repo: 'me/site',
        gitProvider: 'github',
        result: _failure(reason: 'boom'),
      );
      expect(seed, contains('(default branch)'));
      expect(seed, contains('(repo root)'));
      expect(seed, contains('Error kind: boom'));
    });

    test('truncates an oversized log tail and marks it', () {
      final huge = 'x' * (kWebErrorSeedMaxLogChars + 5000);
      final seed = buildWebErrorSeed(
        repo: 'me/site',
        gitProvider: 'github',
        result: _failure(classified: {'kind': 'build_error'}, logTail: huge),
      );
      expect(seed, contains('Build log (tail):'));
      final xs = 'x'.allMatches(seed).length;
      expect(xs, lessThan(kWebErrorSeedMaxLogChars + 100));
      expect(xs, greaterThan(kWebErrorSeedMaxLogChars - 100));
    });
  });

  group('web error Send to AI handoff', () {
    test(
      'feeds the forced failure seed into a repo-scoped ChatScreen handoff',
      () {
        final result = _failure(
          stage: 'building',
          classified: {
            'kind': 'build_error',
            'hint': 'Add a build script to package.json',
          },
          logTail: 'npm ERR! missing script: build',
        );
        final seed = buildWebErrorSeed(
          repo: 'me/site',
          gitProvider: 'github',
          ref: 'main',
          moduleDir: 'apps/web',
          result: result,
        );
        final handoff = buildWebErrorHandoff(
          repo: 'me/site',
          gitProvider: 'github',
          gitRef: 'main',
          seed: seed,
        );

        expect(handoff.repository, 'me/site');
        expect(handoff.gitProvider, 'github');
        expect(handoff.selectedBranch, 'main');
        expect(handoff.localTitleHint, 'Fix deploy error');
        expect(handoff.initialMessage, seed);
        expect(handoff.initialMessage, contains('Failed stage: building'));
        expect(handoff.initialMessage, contains('build_error'));
        expect(handoff.initialMessage, contains('Add a build script'));
        expect(
          handoff.initialMessage,
          contains('npm ERR! missing script: build'),
        );
      },
    );
  });

  group('WebBuildErrorDialog', () {
    Future<bool?> pumpAndChoose(
      WidgetTester tester, {
      required WebDeployResult result,
      required Key tapKey,
    }) async {
      bool? choice;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  choice = await showWebErrorDialog(context, result: result);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('web-error-dialog')), findsOneWidget);
      await tester.tap(find.byKey(tapKey));
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('renders the summary, cause, and both actions', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WebBuildErrorDialog(
              result: _failure(
                classified: {'kind': 'build_error', 'hint': 'fix the script'},
                logTail: 'npm ERR! missing script: build',
              ),
            ),
          ),
        ),
      );
      expect(find.text('Web build failed'), findsOneWidget);
      expect(find.textContaining('fix the script'), findsOneWidget);
      expect(find.textContaining('build_error'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('web-send-to-ai-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('web-error-close-button')),
        findsOneWidget,
      );
    });

    testWidgets('Send to AI resolves true', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        result: _failure(classified: {'kind': 'build_error'}),
        tapKey: const ValueKey('web-send-to-ai-button'),
      );
      expect(choice, isTrue);
    });

    testWidgets('Close resolves false', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        result: _failure(classified: {'kind': 'build_error'}),
        tapKey: const ValueKey('web-error-close-button'),
      );
      expect(choice, isFalse);
    });
  });
}
