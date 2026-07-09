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
}
