// T-D4 — the web-target button STATE machine on `InstallAppBarAction`
// (Web-Install Dedup + Update PRD §3.2). `_buildWebOnly` renders one of four
// states off `webInstallStateProvider` (driven by `deployedSiteForRepo` + the
// in-flight deploy flag), NOT a server `status` field (the `/web/sites` shape has
// none — see identity.md §4). These widget tests lock each state with fakes (no
// live server/device):
//   - no live site            → "Install"
//   - a live (non-expired) site → "Open"
//   - an in-flight deploy      → disabled "Building…"
//   - an expired record        → "Install" + a subtle "expired" hint
//
// The Open/Building/Expired branches are forced by overriding the relevant
// derived providers so the test is deterministic and offline.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/web_sites_service.dart';

class _FakeApkDetect implements ApkDetectService {
  _FakeApkDetect(this.result);
  final ApkDetectResult result;
  @override
  Future<ApkDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      result;
}

class _FakeWebDetect implements WebDetectService {
  _FakeWebDetect(this.result);
  final WebDetectResult result;
  @override
  Future<WebDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      result;
}

const _kAppName = 'me/site';

const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: 'mysite',
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

Future<void> _pump(
  WidgetTester tester, {
  List<Override> extra = const [],
  // The Building state shows an indeterminate spinner that never settles, so its
  // test resolves the async detect/sites futures with explicit pumps instead.
  bool settle = true,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apkDetectServiceProvider.overrideWithValue(
          _FakeApkDetect(const ApkDetectResult.notInstallable('not android')),
        ),
        webDetectServiceProvider
            .overrideWithValue(_FakeWebDetect(_webInstallable)),
        // The apk/web detect providers read detectCacheStoreProvider, which
        // defaults to a SharedPreferences-backed store that isn't available in
        // widget tests — inject an in-memory store so the detect futures resolve.
        detectCacheStoreProvider.overrideWithValue(InMemoryDetectCacheStore()),
        // Default: no persisted server sites → "not deployed". Cases that need a
        // site override webSitesProvider or webInstalledUrlProvider below.
        webSitesProvider.overrideWith((ref) async => const <WebSiteRecord>[]),
        ...extra,
      ],
      child: const MaterialApp(
        home: Scaffold(
          appBar: _TestAppBar(),
          body: SizedBox.shrink(),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // Flush the async detect + sites futures without waiting on the spinner.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

class _TestAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _TestAppBar();
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
  @override
  Widget build(BuildContext context) => AppBar(
        title: const Text(_kAppName),
        actions: const [
          InstallAppBarAction(fullName: _kAppName, gitProvider: 'github'),
        ],
      );
}

void main() {
  const installKey = ValueKey('web-install-button');
  const openKey = ValueKey('web-open-button');
  const buildingKey = ValueKey('web-building-button');
  const expiredHintKey = ValueKey('web-expired-hint');

  testWidgets('install state — no live site shows Install (no expired hint)',
      (tester) async {
    await _pump(tester);
    expect(find.byKey(installKey), findsOneWidget);
    expect(find.byKey(openKey), findsNothing);
    expect(find.byKey(buildingKey), findsNothing);
    expect(find.byKey(expiredHintKey), findsNothing);
  });

  testWidgets('open state — a live site shows Open', (tester) async {
    await _pump(
      tester,
      extra: [
        webInstalledUrlProvider(_kAppName)
            .overrideWith((ref) => 'https://mysite.jeltechsolutions.com'),
      ],
    );
    expect(find.byKey(openKey), findsOneWidget);
    expect(find.byKey(installKey), findsNothing);
    expect(find.byKey(buildingKey), findsNothing);
  });

  testWidgets('building state — an in-flight deploy shows a disabled Building…',
      (tester) async {
    await _pump(
      tester,
      settle: false,
      extra: [
        webInstallBuildingProvider(_kAppName).overrideWith((ref) => true),
      ],
    );
    expect(find.byKey(buildingKey), findsOneWidget);
    expect(find.byKey(installKey), findsNothing);
    expect(find.byKey(openKey), findsNothing);
    // It must be disabled (no deploy is started by tapping a Building button).
    final button = tester.widget<TextButton>(find.byKey(buildingKey));
    expect(button.onPressed, isNull);
  });

  testWidgets('expired state — a past-TTL record shows Install + expired hint',
      (tester) async {
    final expiredSite = WebSiteRecord(
      slug: 'mysite',
      repo: _kAppName,
      url: 'https://mysite.jeltechsolutions.com',
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      // Far in the past → isExpired(now) == true.
      expiresAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );
    await _pump(
      tester,
      extra: [
        webSitesProvider.overrideWith((ref) async => [expiredSite]),
      ],
    );
    expect(find.byKey(installKey), findsOneWidget);
    expect(find.byKey(expiredHintKey), findsOneWidget);
    expect(find.byKey(openKey), findsNothing);
    expect(find.byKey(buildingKey), findsNothing);
  });
}
