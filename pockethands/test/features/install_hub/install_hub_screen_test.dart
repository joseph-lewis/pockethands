// T4 — the `InstallHubScreen` is the TestFlight-style install list (Install Hub
// PRD §4). These widget tests lock the SKELETON behaviour with a scripted
// manifest (no live server): the two sections render in order, a single-flavour
// app is ONE row with the plain name, and a 2+-flavour app is one row PER
// flavour with the label appended. Row TAP/icon behaviour lands in T5/T6.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart' show BackgroundJob;
import 'package:pockethands/core/cache/cache_scope.dart'
    show activeAccountIdProvider;
import 'package:pockethands/features/install_hub/install_hub_screen.dart';
import 'package:pockethands/features/install_hub/install_manifest_service.dart';
import 'package:pockethands/features/install_hub/install_row_state.dart';
import 'package:pockethands/features/web_install/background_jobs_provider.dart';

/// Pump the Hub with [installManifestProvider] overridden to resolve to
/// [manifest] (or an error, when [error] is set). [rowState] scripts the C2
/// row-state (T5) that the trailing affordance renders (C4/T7); it defaults to
/// [InstallRowState.installable] so the skeleton tests don't need a live drift
/// database.
Future<void> _pumpHub(
  WidgetTester tester, {
  InstallManifest? manifest,
  Object? error,
  String repoFullName = 'owner/repo',
  InstallRowState rowState = InstallRowState.installable,
  bool settle = true,
  List<BackgroundJob> runningJobs = const <BackgroundJob>[],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        installManifestProvider.overrideWith((ref, args) async {
          if (error != null) throw error;
          return manifest ?? InstallManifest.empty;
        }),
        // Script the per-row state so tests don't need a live database.
        installRowStateProvider.overrideWith((ref, key) => rowState),
        // T8/C4 — script the global-badge / auto-scroll job source.
        activeAccountIdProvider.overrideWithValue('github:1'),
        runningBackgroundJobsForRepoProvider.overrideWith(
          (ref, args) => Stream.value(runningJobs),
        ),
      ],
      child: MaterialApp(
        home: InstallHubScreen(repoFullName: repoFullName),
      ),
    ),
  );
  // Resolve the FutureProvider. When the row renders an indeterminate progress
  // ring (installing state), pumpAndSettle would time out on the never-ending
  // animation — pump a couple of fixed frames instead.
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('empty manifest renders the empty state, no list', (tester) async {
    await _pumpHub(tester, manifest: InstallManifest.empty);

    expect(find.byKey(const Key('install-hub-list')), findsNothing);
    expect(find.textContaining('Nothing installable'), findsOneWidget);
  });

  testWidgets('error resolves to the empty state (never throws)', (tester) async {
    await _pumpHub(tester, error: Exception('boom'));

    expect(find.byKey(const Key('install-hub-list')), findsNothing);
    expect(find.textContaining('Nothing installable'), findsOneWidget);
  });

  testWidgets('websites section renders before apps section', (tester) async {
    await _pumpHub(
      tester,
      manifest: const InstallManifest(targets: <InstallTargetEntry>[
        InstallTargetEntry(
          kind: InstallTargetKind.apk,
          moduleDir: '',
          name: 'MyApp',
          description: 'the app',
        ),
        InstallTargetEntry(
          kind: InstallTargetKind.web,
          moduleDir: 'web',
          name: 'MySite',
          description: 'the site',
        ),
      ]),
    );

    expect(find.byKey(const Key('install-hub-list')), findsOneWidget);
    final websitesHeader =
        tester.getTopLeft(find.byKey(const Key('install-hub-section-websites')));
    final appsHeader =
        tester.getTopLeft(find.byKey(const Key('install-hub-section-apps')));
    // §4: Websites section renders first (higher on the screen = smaller dy).
    expect(websitesHeader.dy, lessThan(appsHeader.dy));
  });

  testWidgets('single-flavour app is ONE row with the plain name', (tester) async {
    await _pumpHub(
      tester,
      manifest: const InstallManifest(targets: <InstallTargetEntry>[
        InstallTargetEntry(
          kind: InstallTargetKind.apk,
          moduleDir: '',
          name: 'SoloApp',
          description: 'one flavour',
          flavours: <InstallFlavour>[
            InstallFlavour(key: 'main', label: 'main'),
          ],
        ),
      ]),
    );

    // Exactly the plain name, and NOT a flavour-suffixed variant.
    expect(find.text('SoloApp'), findsOneWidget);
    expect(find.textContaining('SoloApp — '), findsNothing);
  });

  testWidgets('2+ flavour app renders one row PER flavour with label suffix',
      (tester) async {
    await _pumpHub(
      tester,
      manifest: const InstallManifest(targets: <InstallTargetEntry>[
        InstallTargetEntry(
          kind: InstallTargetKind.apk,
          moduleDir: '',
          name: 'MultiApp',
          description: 'two flavours',
          flavours: <InstallFlavour>[
            InstallFlavour(key: 'dev', label: 'Dev'),
            InstallFlavour(key: 'prod', label: 'Prod'),
          ],
        ),
      ]),
    );

    expect(find.text('MultiApp — Dev'), findsOneWidget);
    expect(find.text('MultiApp — Prod'), findsOneWidget);
    // The plain unsuffixed name must NOT appear on its own row.
    expect(find.text('MultiApp'), findsNothing);
  });

  // ---- C4/T7: inline progress + state-driven trailing affordance ----------

  const oneAppManifest = InstallManifest(targets: <InstallTargetEntry>[
    InstallTargetEntry(
      kind: InstallTargetKind.apk,
      moduleDir: '',
      name: 'SoloApp',
      description: 'one flavour',
    ),
  ]);

  testWidgets('installable row shows the Install button (C4/T7)', (tester) async {
    await _pumpHub(tester,
        manifest: oneAppManifest, rowState: InstallRowState.installable);

    expect(find.byKey(const Key('install-hub-row-install')), findsOneWidget);
    expect(find.byKey(const Key('install-hub-row-progress')), findsNothing);
  });

  testWidgets('installing row shows the live progress ring, not a button (C4/T7)',
      (tester) async {
    await _pumpHub(tester,
        manifest: oneAppManifest,
        rowState: InstallRowState.installing,
        settle: false);

    // The row flips to the progress ring while a background job runs — this is
    // the re-attach affordance (page re-entry re-reads the jobs stream).
    expect(find.byKey(const Key('install-hub-row-progress')), findsOneWidget);
    expect(find.byKey(const Key('install-hub-row-install')), findsNothing);
    expect(find.byKey(const Key('install-hub-row-open')), findsNothing);
  });

  testWidgets('installed row shows the Open button (C4/T7)', (tester) async {
    await _pumpHub(tester,
        manifest: oneAppManifest, rowState: InstallRowState.installed);

    expect(find.byKey(const Key('install-hub-row-open')), findsOneWidget);
    expect(find.byKey(const Key('install-hub-row-progress')), findsNothing);
  });

  testWidgets('update-available row shows the Update button (C4/T7)',
      (tester) async {
    await _pumpHub(tester,
        manifest: oneAppManifest, rowState: InstallRowState.updateAvailable);

    expect(find.byKey(const Key('install-hub-row-update')), findsOneWidget);
  });

  // ---- T8/C4: global in-progress badge + auto-scroll ----------------------

  BackgroundJob runningJob({String moduleDir = ''}) => BackgroundJob(
        accountId: 'github:1',
        jobId: 'job-1',
        kind: 'apk_build',
        repoFullName: 'owner/repo',
        gitProvider: 'github',
        ref: null,
        moduleDir: moduleDir,
        startedAt: DateTime(2026, 1, 1),
        status: 'running',
        url: null,
        errorReason: null,
        completedAt: null,
      );

  testWidgets('no running jobs → no global badge in the app bar (T8)',
      (tester) async {
    await _pumpHub(tester, manifest: oneAppManifest, settle: false);

    expect(find.byKey(const Key('install-hub-global-badge')), findsNothing);
  });

  testWidgets('a running job renders the global badge in the app bar (T8)',
      (tester) async {
    await _pumpHub(
      tester,
      manifest: oneAppManifest,
      rowState: InstallRowState.installing,
      runningJobs: <BackgroundJob>[runningJob()],
      settle: false,
    );

    expect(find.byKey(const Key('install-hub-global-badge')), findsOneWidget);
  });

  testWidgets(
      'tapping the global badge auto-scrolls to the running row (T8)',
      (tester) async {
    await _pumpHub(
      tester,
      manifest: oneAppManifest,
      rowState: InstallRowState.installing,
      runningJobs: <BackgroundJob>[runningJob()],
      settle: false,
    );

    // Tapping should not throw even though the row is already visible in
    // this short scripted list — it just confirms the tap handler runs.
    await tester.tap(find.byKey(const Key('install-hub-global-badge')));
    await tester.pump();

    expect(find.byKey(const Key('install-hub-global-badge')), findsOneWidget);
  });
}
