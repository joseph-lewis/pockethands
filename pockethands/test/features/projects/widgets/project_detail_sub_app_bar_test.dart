// Widget tests for ProjectDetailSubAppBar (F8a + F8b + F8c).
//
// F8a: renders long project name without overflow error.
// F8b: Install/Open/Loading buttons render given mock provider values.
// F8c: settings IconButton + background-job CircularProgressIndicator.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/apk_installed_provider.dart';
import 'package:pockethands/features/projects/widgets/project_detail_sub_app_bar.dart';
import 'package:pockethands/features/web_install/background_jobs_provider.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const _fullName = 'owner/repo';
const _longName =
    'a-very-long-organization-name/a-very-long-repository-name-that-should-definitely-trigger-overflow-if-not-handled';

Widget _wrap(
  Widget child, {
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      home: Scaffold(
        appBar: AppBar(
          bottom: child is ProjectDetailSubAppBar ? child : null,
        ),
        body: const SizedBox(),
      ),
    ),
  );
}

// Minimal ApkDetectResult factory helpers.
ApkDetectResult _apkInstallable({String? packageId}) => ApkDetectResult(
      installable: true,
      packageId: packageId,
      candidates: const [],
    );

ApkDetectResult _apkNotInstallable() => const ApkDetectResult(
      installable: false,
      candidates: [],
      reason: 'no apk',
    );

WebDetectResult _webInstallable() => const WebDetectResult(
      installable: true,
    );

WebDetectResult _webNotInstallable() =>
    const WebDetectResult.notInstallable('no web');

// ---------------------------------------------------------------------------
// Shared query keys (must match what the widget constructs internally)
// ---------------------------------------------------------------------------
const _apkQuery = ApkDetectQuery(repo: _fullName, gitProvider: 'github');
const _webQuery = WebDetectQuery(repo: _fullName, gitProvider: 'github');

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('ProjectDetailSubAppBar — F8a (name overflow)', () {
    testWidgets('renders long project name without overflow error',
        (tester) async {
      const longApkQuery = ApkDetectQuery(repo: _longName, gitProvider: 'github');
      const longWebQuery = WebDetectQuery(repo: _longName, gitProvider: 'github');
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _longName),
          overrides: [
            apkDetectProvider(longApkQuery)
                .overrideWith((_) async => _apkNotInstallable()),
            webDetectProvider(longWebQuery)
                .overrideWith((_) async => _webNotInstallable()),
          ],
        ),
      );

      expect(find.byType(ProjectDetailSubAppBar), findsOneWidget);
      expect(find.text(_longName), findsOneWidget);
      final subAppBar = tester.widget<ProjectDetailSubAppBar>(
        find.byType(ProjectDetailSubAppBar),
      );
      expect(subAppBar.preferredSize.height, equals(44));
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders short project name correctly', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: 'owner/repo'),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) async => _apkNotInstallable()),
            webDetectProvider(_webQuery)
                .overrideWith((_) async => _webNotInstallable()),
          ],
        ),
      );
      expect(find.byType(ProjectDetailSubAppBar), findsOneWidget);
      expect(find.text('owner/repo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('ProjectDetailSubAppBar — F8b (Install/Open/Loading buttons)', () {
    testWidgets('shows loading indicator while detect is in-flight',
        (tester) async {
      // Use Completers so no timer leaks after test teardown.
      final apkCompleter = Completer<ApkDetectResult>();
      final webCompleter = Completer<WebDetectResult>();

      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) => apkCompleter.future),
            webDetectProvider(_webQuery)
                .overrideWith((_) => webCompleter.future),
          ],
        ),
      );
      // Pump once — providers are still loading (completers not resolved).
      await tester.pump();

      expect(
        find.byKey(const ValueKey('sub-appbar-loading')),
        findsOneWidget,
        reason: 'Loading indicator should appear while detect is in-flight',
      );

      // Complete before teardown to avoid pending-timer assertion.
      apkCompleter.complete(_apkNotInstallable());
      webCompleter.complete(_webNotInstallable());
      await tester.pumpAndSettle();
    });

    testWidgets('shows Install button when APK is installable + not installed',
        (tester) async {
      const pkg = 'com.example.app';
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) async => _apkInstallable(packageId: pkg)),
            webDetectProvider(_webQuery)
                .overrideWith((_) async => _webNotInstallable()),
            apkInstalledProvider(pkg).overrideWith((_) async => false),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-android-install')),
        findsOneWidget,
        reason: 'Install button should appear when APK installable + not installed',
      );
      expect(find.text('Install'), findsOneWidget);
    });

    testWidgets('shows Open button when APK is installed', (tester) async {
      const pkg = 'com.example.app';
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) async => _apkInstallable(packageId: pkg)),
            webDetectProvider(_webQuery)
                .overrideWith((_) async => _webNotInstallable()),
            apkInstalledProvider(pkg).overrideWith((_) async => true),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-android-open')),
        findsOneWidget,
        reason: 'Open button should appear when APK is installed',
      );
      expect(find.text('Open'), findsOneWidget);
    });

    testWidgets('shows Open button when web is installable', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) async => _apkNotInstallable()),
            webDetectProvider(_webQuery)
                .overrideWith((_) async => _webInstallable()),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-web-open')),
        findsOneWidget,
        reason: 'Web Open button should appear when web is installable',
      );
      expect(find.text('Open'), findsOneWidget);
    });

    testWidgets('hides buttons when neither target is installable',
        (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: [
            apkDetectProvider(_apkQuery)
                .overrideWith((_) async => _apkNotInstallable()),
            webDetectProvider(_webQuery)
                .overrideWith((_) async => _webNotInstallable()),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-hidden')),
        findsOneWidget,
        reason: 'Widget should be hidden when neither target is installable',
      );
      expect(find.text('Install'), findsNothing);
      expect(find.text('Open'), findsNothing);
    });
  });

  group('ProjectDetailSubAppBar — F8c (settings button + job indicator)', () {
    // Helper overrides that suppress detect + account providers.
    List<Override> baseOverrides({
      String? accountId,
      List<BackgroundJob> jobs = const [],
    }) =>
        [
          apkDetectProvider(_apkQuery)
              .overrideWith((_) async => _apkNotInstallable()),
          webDetectProvider(_webQuery)
              .overrideWith((_) async => _webNotInstallable()),
          activeAccountIdProvider.overrideWithValue(accountId),
          runningBackgroundJobsForRepoProvider(
            (accountId: accountId, repoFullName: _fullName),
          ).overrideWith((_) => Stream.value(jobs)),
        ];

    testWidgets('settings IconButton is always visible', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: baseOverrides(),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-settings')),
        findsOneWidget,
        reason: 'Settings icon button should always be visible',
      );
    });

    testWidgets('job indicator hidden when no running jobs', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: baseOverrides(accountId: 'github:123', jobs: const []),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sub-appbar-job-indicator')),
        findsNothing,
        reason: 'Job indicator should be hidden when no jobs are running',
      );
    });

    testWidgets('job indicator visible when a background job is running',
        (tester) async {
      final fakeJob = BackgroundJob(
        accountId: 'github:123',
        jobId: 'job-abc',
        kind: 'web_deploy',
        repoFullName: _fullName,
        gitProvider: 'github',
        startedAt: DateTime(2024),
        status: 'running',
      );

      await tester.pumpWidget(
        _wrap(
          const ProjectDetailSubAppBar(fullName: _fullName),
          overrides: baseOverrides(
            accountId: 'github:123',
            jobs: [fakeJob],
          ),
        ),
      );
      // Use pump instead of pumpAndSettle: the CircularProgressIndicator
      // animates indefinitely, so pumpAndSettle would time out.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byKey(const ValueKey('sub-appbar-job-indicator')),
        findsOneWidget,
        reason: 'Job indicator should be visible when a job is running',
      );
    });
  });
}
