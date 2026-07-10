// BUGA-1c — widget test: reopening WebBuildSheet with a `resumeDeployId`
// resumes the in-flight deploy instead of starting a fresh one (PRD web build
// sheet §2.2/§3.6). Reuses the never-emitting-stream fake pattern from the
// BUGA-1b lesson (see guardrails.md) so the sheet stays in `building` phase
// for the whole test — only bounded `pump()` loops, never `pumpAndSettle()`,
// because the sheet's elapsed-time `Timer.periodic(1s)` ticker never lets
// `pumpAndSettle()` converge.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_build_sheet.dart';

/// A [WebBuildService] whose `streamDeploy()` never emits (keeps the sheet in
/// `building` phase forever) and whose `startDeploy()` fails the test if
/// called — resuming must NOT start a fresh deploy.
class _ResumeSpyWebBuildService extends WebBuildService {
  _ResumeSpyWebBuildService() : super(dio: Dio());

  bool startDeployCalled = false;
  String? streamedDeployId;
  final StreamController<WebDeployEvent> _controller =
      StreamController<WebDeployEvent>.broadcast();

  @override
  Future<WebDeployHandle> startDeploy({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
  }) async {
    startDeployCalled = true;
    return const WebDeployHandle(deployId: 'should-not-be-used', slug: 's');
  }

  @override
  Stream<WebDeployEvent> streamDeploy({
    required String baseUrl,
    required String deployId,
  }) {
    streamedDeployId = deployId;
    return _controller.stream;
  }

  void dispose() {
    unawaited(_controller.close());
  }
}

Future<void> _pumpBounded(WidgetTester tester, {int times = 10}) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// BUGA-2 — a [WebBuildService] whose `streamDeploy()` never emits (models a
/// wedged server that produces zero SSE events, stage OR heartbeat, forever)
/// so the sheet's 120s stall timer is the only thing that can move it out of
/// `building`.
class _NeverEmittingWebBuildService extends WebBuildService {
  _NeverEmittingWebBuildService() : super(dio: Dio());

  final StreamController<WebDeployEvent> _controller =
      StreamController<WebDeployEvent>.broadcast();

  @override
  Future<WebDeployHandle> startDeploy({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
  }) async => const WebDeployHandle(deployId: 'stall-deploy-1', slug: 's');

  @override
  Stream<WebDeployEvent> streamDeploy({
    required String baseUrl,
    required String deployId,
  }) => _controller.stream;

  void dispose() {
    unawaited(_controller.close());
  }
}

void main() {
  testWidgets(
    'reopening with resumeDeployId resumes the in-flight deploy '
    '(no fresh startDeploy call, streamDeploy uses the resumed id)',
    (tester) async {
      final fake = _ResumeSpyWebBuildService();
      addTearDown(fake.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            webBuildServiceProvider.overrideWithValue(fake),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: WebBuildSheet(
                repo: 'me/site',
                gitProvider: 'github',
                resumeDeployId: 'resumed-deploy-123',
              ),
            ),
          ),
        ),
      );

      // Let the post-frame `_run()` callback fire and settle into `building`.
      await _pumpBounded(tester);

      expect(fake.startDeployCalled, isFalse,
          reason: 'resuming must not start a brand-new deploy');
      expect(fake.streamedDeployId, 'resumed-deploy-123');

      // Sheet should be showing the building UI (the elapsed timer key is
      // only present once _deployId/_phase are set past the initial spinner).
      expect(find.byKey(const ValueKey('web-build-timer')), findsOneWidget);
    },
  );

  testWidgets(
    'BUGA-2: no SSE events for 120s flips to the failure card '
    '("stopped responding")',
    (tester) async {
      final fake = _NeverEmittingWebBuildService();
      addTearDown(fake.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            webBuildServiceProvider.overrideWithValue(fake),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: WebBuildSheet(
                repo: 'me/site',
                gitProvider: 'github',
              ),
            ),
          ),
        ),
      );

      await _pumpBounded(tester);
      expect(find.byKey(const ValueKey('web-build-stages')), findsOneWidget);

      // Elapse well past the 120s stall window in one shot — flutter_test's
      // binding runs inside a fake-async zone so this fires the stall Timer
      // without a real 2-minute wall-clock wait.
      await tester.pump(const Duration(seconds: 130));
      await _pumpBounded(tester);

      expect(find.byKey(const ValueKey('web-build-failure')), findsOneWidget);
      expect(find.textContaining('stopped responding'), findsOneWidget);
    },
  );

  testWidgets(
    'BUGA-2: tapping Cancel while building closes the sheet immediately '
    'with a cancelled outcome',
    (tester) async {
      final fake = _NeverEmittingWebBuildService();
      addTearDown(fake.dispose);
      WebDeployOutcome? popped;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            webBuildServiceProvider.overrideWithValue(fake),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    popped = await Navigator.of(context).push<WebDeployOutcome>(
                      MaterialPageRoute(
                        builder: (_) => const WebBuildSheet(
                          repo: 'me/site',
                          gitProvider: 'github',
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await _pumpBounded(tester);
      expect(find.byKey(const ValueKey('web-build-stages')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('web-cancel-button')));
      await _pumpBounded(tester);

      expect(popped, isNotNull);
      expect(popped!.success, isFalse);
      expect(popped!.message, 'Cancelled');
    },
  );
}
