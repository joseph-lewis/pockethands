import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/projects/project_detail_screen.dart';
import 'package:pockethands/features/web_install/background_jobs_provider.dart';

void main() {
  testWidgets('background-job indicator shows and reopens by job id',
      (tester) async {
    final job = BackgroundJob(
      accountId: 'github:123',
      jobId: 'deploy_123',
      kind: 'web_deploy',
      repoFullName: 'owner/repo',
      gitProvider: 'github',
      startedAt: DateTime(2026, 6, 12),
      status: 'running',
    );

    BackgroundJob? reopenedJob;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeAccountIdProvider.overrideWithValue('github:123'),
          runningBackgroundJobsForRepoProvider(
            (accountId: 'github:123', repoFullName: 'owner/repo'),
          ).overrideWith((ref) => Stream.value(<BackgroundJob>[job])),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: BackgroundJobIndicator(
              repoFullName: 'owner/repo',
              gitProvider: 'github',
              reopenJob: (_, job) async {
                reopenedJob = job;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('background-job-indicator')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('background-job-indicator')));
    await tester.pump();

    expect(reopenedJob?.jobId, 'deploy_123');
    expect(reopenedJob?.kind, 'web_deploy');
  });
}
