// BUGA-3 — the Install app-bar action itself must show an UNMISSABLE
// in-progress affordance when a web deploy for this repo is running in the
// BACKGROUND (sheet dismissed via BUGA-1). Driven by the persistent
// `runningBackgroundJobsForRepoProvider` (not the in-session
// `webInstallBuildingProvider`), so it's visible from anywhere in the project
// until the job completes, and tapping it re-opens the SAME running deploy.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/background_jobs_provider.dart';

void main() {
  testWidgets(
      'shows an unmissable background-deploy indicator instead of the '
      'normal Install/Open buttons when a web deploy is running in the '
      'background', (tester) async {
    final job = BackgroundJob(
      accountId: 'github:123',
      jobId: 'deploy_bg_1',
      kind: 'web_deploy',
      repoFullName: 'me/app',
      gitProvider: 'github',
      startedAt: DateTime(2026, 6, 12),
      status: 'running',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeAccountIdProvider.overrideWithValue('github:123'),
          runningBackgroundJobsForRepoProvider(
            (accountId: 'github:123', repoFullName: 'me/app'),
          ).overrideWith((ref) => Stream.value(<BackgroundJob>[job])),
        ],
        child: const MaterialApp(
          home: Scaffold(
            appBar: _TestAppBar(),
            body: SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pump();

    // The unmissable indicator is showing...
    expect(
      find.byKey(const ValueKey('web-background-deploy-indicator')),
      findsOneWidget,
    );
    expect(find.text('Deploying…'), findsOneWidget);
    // ...and the normal Install/Open buttons are NOT (the job dominates).
    expect(find.byKey(const ValueKey('web-install-button')), findsNothing);
    expect(find.byKey(const ValueKey('apk-install-button')), findsNothing);
  });
}

class _TestAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _TestAppBar();
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
  @override
  Widget build(BuildContext context) => AppBar(
        title: const Text('me/app'),
        actions: const [
          InstallAppBarAction(fullName: 'me/app', gitProvider: 'github'),
        ],
      );
}
