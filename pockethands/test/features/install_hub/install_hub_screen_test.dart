// T4 — the `InstallHubScreen` is the TestFlight-style install list (Install Hub
// PRD §4). These widget tests lock the SKELETON behaviour with a scripted
// manifest (no live server): the two sections render in order, a single-flavour
// app is ONE row with the plain name, and a 2+-flavour app is one row PER
// flavour with the label appended. Row TAP/icon behaviour lands in T5/T6.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/install_hub/install_hub_screen.dart';
import 'package:pockethands/features/install_hub/install_manifest_service.dart';

/// Pump the Hub with [installManifestProvider] overridden to resolve to
/// [manifest] (or an error, when [error] is set).
Future<void> _pumpHub(
  WidgetTester tester, {
  InstallManifest? manifest,
  Object? error,
  String repoFullName = 'owner/repo',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        installManifestProvider.overrideWith((ref, args) async {
          if (error != null) throw error;
          return manifest ?? InstallManifest.empty;
        }),
      ],
      child: MaterialApp(
        home: InstallHubScreen(repoFullName: repoFullName),
      ),
    ),
  );
  // Resolve the FutureProvider.
  await tester.pumpAndSettle();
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
}
