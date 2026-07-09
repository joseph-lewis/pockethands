// T-D8 — Final E2E for the Web-Install Dedup + Update PRD.
//
// This is the stitched, end-to-end proof of the whole feature, run entirely in
// the widget harness (no live server/emulator/credentials — the real manual
// relaunch on a device is deferred per the standing unattended-OAuth rule and
// documented honestly in docs/test-reports/2026-06-07-web-dedup/REPORT.md). The
// individual legs already have focused coverage (parsing/join in
// web_sites_service_test, button states in web_install_button_states_test, the
// Update menu in web_update_action_test, multi-target in
// install_multi_target_persistent_test). What was NOT yet proven is the FULL
// user journey across an app restart:
//
//   1. A fresh launch with no persisted site shows **Install** (the honest
//      starting state — no false "Open").
//   2. Deploying a site persists it server-side; the button flips to **Open**
//      in-session (optimistic).
//   3. **Kill + relaunch** (simulated by tearing the whole ProviderScope down —
//      a brand-new ProviderContainer with ZERO carried-over in-session state —
//      and pumping a fresh one that re-fetches the SAME server store) STILL
//      shows **Open**, not Install. This is the literal bug from PRD §0 ("after
//      an app restart a previously-deployed site shows Install again") and the
//      headline acceptance criterion (§5.1).
//   4. With no deploy, the same relaunch shows **Install** — i.e. step 3's Open
//      comes from the durable server list, not a faked flag (negative control).
//   5. After a relaunch into Open, tapping **Update** redeploys to the SAME
//      slug/URL and resets the 90-day TTL → the shown expiry is refreshed
//      (acceptance §5.2).
//
// The "server" is modelled as a mutable in-memory store of WebSiteRecords. The
// fake build service mutates it exactly as the real server would: a deploy
// reuses the same slug and resets `createdAt`/`expiresAt` to now/now+90d
// (web_registry.py `_persist_site_record`). webSitesProvider re-fetches from
// that store on every (re)launch, so a fresh container hydrates persisted state.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/web_opener.dart';
import 'package:pockethands/features/web_install/git_connection_service.dart';
import 'package:pockethands/features/web_install/web_sites_service.dart';

const _kAppName = 'me/site';
const _kSlug = 'mysite';
const _kUrl = 'https://mysite.jeltechsolutions.com';

// Web-only repo (Android leg stays out of the picture for this E2E). The detect
// suggestion matches the deployed slug so the URL is stable across deploy →
// relaunch → update (the slug-reuse contract, PRD §1).
const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: _kSlug,
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

class _FakeApkDetect implements ApkDetectService {
  @override
  Future<ApkDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      const ApkDetectResult.notInstallable('not android');
}

class _FakeWebDetect implements WebDetectService {
  @override
  Future<WebDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      _webInstallable;
}

/// The "server": a mutable list of the caller's persisted sites. The fake build
/// service mutates this on a successful deploy (slug reuse + 90-day TTL reset),
/// and webSitesProvider re-fetches a copy of it on every (re)launch.
class _Server {
  final List<WebSiteRecord> store = <WebSiteRecord>[];
  int fetches = 0;

  List<WebSiteRecord> fetch() {
    fetches++;
    return List<WebSiteRecord>.of(store);
  }

  /// Model a deploy/redeploy for [_kAppName]: same slug, refreshed clock — the
  /// server reuses the slug and resets the 90-day window (`_persist_site_record`).
  void persist({required DateTime now}) {
    store.removeWhere((s) => s.repo == _kAppName);
    store.add(WebSiteRecord(
      slug: _kSlug,
      repo: _kAppName,
      url: _kUrl,
      createdAt: now,
      expiresAt: now.add(const Duration(days: 90)),
    ));
  }
}

/// A [WebBuildService] that never touches the network: it drives the sheet to a
/// successful `ready` and, as a side effect of the deploy, persists the record
/// into [_Server] just like the real server would.
class _StoreBackedBuildService extends WebBuildService {
  _StoreBackedBuildService(this.server) : super(dio: Dio());

  final _Server server;
  String? capturedSlug;
  int startCalls = 0;

  static const _ready = <String, dynamic>{
    'deployId': 'd1',
    'status': 'ready',
    'slug': _kSlug,
    'url': _kUrl,
  };

  @override
  Future<WebDeployHandle> startDeploy({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
  }) async {
    startCalls++;
    capturedSlug = slug;
    // The deploy reaches the server → the record is (re)persisted with a fresh
    // TTL. DateTime.now() is the deploy instant (the TTL clock the server resets).
    server.persist(now: DateTime.now());
    return const WebDeployHandle(deployId: 'd1', slug: _kSlug);
  }

  @override
  Stream<WebDeployEvent> streamDeploy({
    required String baseUrl,
    required String deployId,
  }) async* {
    yield WebDeployEvent.fromSse('ready', _ready);
  }

  @override
  Future<WebDeployResult> getResult({
    required String baseUrl,
    required String deployId,
  }) async =>
      WebDeployResult.fromJson(_ready);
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

/// Keeps webSitesProvider continuously watched so an invalidate→refetch lands
/// deterministically even while the app-bar action stops watching mid-deploy.
class _SitesProbe extends ConsumerWidget {
  const _SitesProbe();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(webSitesProvider);
    return const SizedBox.shrink();
  }
}

/// Pump a FRESH app "launch": a brand-new ProviderScope (hence a new
/// ProviderContainer with no in-session optimistic state) that hydrates the web
/// dedup state from [server]'s current store. The unique key forces Flutter to
/// discard any prior scope's element + container — a faithful kill+relaunch.
Future<void> _launch(
  WidgetTester tester,
  _Server server, {
  required _StoreBackedBuildService build,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        apkDetectServiceProvider.overrideWithValue(_FakeApkDetect()),
        webDetectServiceProvider.overrideWithValue(_FakeWebDetect()),
        detectCacheStoreProvider.overrideWithValue(InMemoryDetectCacheStore()),
        webBuildServiceProvider.overrideWithValue(build),
        webSitesProvider.overrideWith((ref) async => server.fetch()),
        // The web Open menu now reads auto-deploy status (T-G9); stub it offline.
        gitConnectionsProvider.overrideWith((ref) async => const <GitConnection>[]),
        // Keep the post-deploy Add-to-Home-Screen coach offline + trivial.
        webSiteOpenerProvider.overrideWithValue((context, url) async => true),
      ],
      child: const MaterialApp(
        home: Scaffold(appBar: _TestAppBar(), body: _SitesProbe()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Simulate the OS killing the app: fully unmount the tree so the prior
/// ProviderContainer (and all its in-session state) is disposed.
Future<void> _kill(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// Drive a (re)deploy sheet to success starting from a tap on [trigger], then
/// dismiss the post-deploy A2HS coach so no route/timer outlives the step.
Future<void> _deployViaSheet(WidgetTester tester, Finder trigger) async {
  await tester.tap(trigger);
  // Let the sheet open and the (fake) deploy reach `ready`. The sheet runs a 1s
  // ticker, so step manually rather than settle.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  await tester.tap(find.byKey(const ValueKey('web-build-done-button')));
  await tester.pumpAndSettle();
  final close = find.byKey(const ValueKey('web-a2hs-close-button'));
  if (close.evaluate().isNotEmpty) {
    await tester.tap(close);
    await tester.pumpAndSettle();
  }
}

/// Read the "Expires in N days" integer from the currently-open Open menu's
/// metadata block (-1 if the label has no day count).
int _expiresDays(WidgetTester tester) {
  final widget =
      tester.widget<Text>(find.byKey(const ValueKey('web-site-meta-expires')));
  final match = RegExp(r'(\d+)').firstMatch(widget.data ?? '');
  return match == null ? -1 : int.parse(match.group(1)!);
}

String _metaUrl(WidgetTester tester) {
  final widget =
      tester.widget<Text>(find.byKey(const ValueKey('web-site-meta-url')));
  return widget.data ?? '';
}

void main() {
  const webInstallKey = ValueKey('web-install-button');
  const webOpenKey = ValueKey('web-open-button');
  const webMenuKey = ValueKey('web-open-menu');
  const webUpdateItemKey = ValueKey('web-update-action');

  testWidgets(
      'deploy → kill + relaunch → still Open (the PRD §0 bug is fixed across '
      'an app restart)', (tester) async {
    final server = _Server();
    final build = _StoreBackedBuildService(server);

    // Launch 1 — nothing deployed yet → honest Install, no Open.
    await _launch(tester, server, build: build);
    expect(find.byKey(webInstallKey), findsOneWidget);
    expect(find.byKey(webOpenKey), findsNothing);

    // Deploy the site (real Install→deploy sheet; the fake server persists it).
    await _deployViaSheet(tester, find.byKey(webInstallKey));
    expect(build.startCalls, 1);
    expect(server.store, hasLength(1));
    // In-session optimistic flip → Open now.
    expect(find.byKey(webOpenKey), findsOneWidget);
    expect(find.byKey(webInstallKey), findsNothing);

    // Kill the app (dispose the container + all in-session state)…
    await _kill(tester);
    // …and relaunch fresh. The ONLY source of dedup state now is the server
    // store, re-fetched by a brand-new container. Old code (in-session null)
    // would show Install here — the bug. New code shows Open.
    await _launch(tester, server, build: build);
    expect(find.byKey(webOpenKey), findsOneWidget,
        reason: 'a persisted site must survive an app restart as Open');
    expect(find.byKey(webInstallKey), findsNothing);
  });

  testWidgets(
      'no deploy → kill + relaunch → still Install (Open comes from the server '
      'list, not a faked flag)', (tester) async {
    final server = _Server();
    final build = _StoreBackedBuildService(server);

    await _launch(tester, server, build: build);
    expect(find.byKey(webInstallKey), findsOneWidget);

    await _kill(tester);
    await _launch(tester, server, build: build);

    // Negative control: with an empty server store, no relaunch can manufacture
    // an Open. Proves the Open in the prior test is genuinely hydrated state.
    expect(find.byKey(webInstallKey), findsOneWidget);
    expect(find.byKey(webOpenKey), findsNothing);
  });

  testWidgets(
      'relaunch into Open → Update redeploys to the SAME url + refreshed expiry '
      '(acceptance §5.2)', (tester) async {
    final server = _Server();
    final build = _StoreBackedBuildService(server);

    // Seed a site deployed "in a prior session" with a deliberately SHORT
    // remaining TTL, so a successful Update (which resets to 90d) is unambiguous.
    final seededNow = DateTime.now();
    server.store.add(WebSiteRecord(
      slug: _kSlug,
      repo: _kAppName,
      url: _kUrl,
      createdAt: seededNow.subtract(const Duration(days: 80)),
      expiresAt: seededNow.add(const Duration(days: 10)),
    ));

    // Fresh launch hydrates Open from the persisted record (the restart path).
    await _launch(tester, server, build: build);
    expect(find.byKey(webOpenKey), findsOneWidget);

    // Open the menu and capture the pre-update URL + expiry.
    await tester.tap(find.byKey(webMenuKey));
    await tester.pumpAndSettle();
    final urlBefore = _metaUrl(tester);
    final daysBefore = _expiresDays(tester);
    expect(urlBefore, _kUrl);
    expect(daysBefore, lessThanOrEqualTo(10),
        reason: 'seeded site has ~10 days left before the Update');

    // Tap Update → same deploy path, pinned to the existing slug.
    await _deployViaSheet(tester, find.byKey(webUpdateItemKey));
    expect(build.startCalls, 1);
    expect(build.capturedSlug, _kSlug,
        reason: 'Update must redeploy the EXISTING slug, not a fresh one');
    // The server still has exactly one record for this repo (slug reused).
    expect(server.store, hasLength(1));
    expect(server.store.single.slug, _kSlug);

    // Still Open, same URL — and the menu now shows the refreshed expiry.
    expect(find.byKey(webOpenKey), findsOneWidget);
    await tester.tap(find.byKey(webMenuKey));
    await tester.pumpAndSettle();
    final urlAfter = _metaUrl(tester);
    final daysAfter = _expiresDays(tester);
    expect(urlAfter, urlBefore, reason: 'redeploy keeps the same live URL');
    expect(daysAfter, greaterThan(daysBefore),
        reason: 'the 90-day TTL is reset on Update → expiry moves out');
    expect(daysAfter, greaterThanOrEqualTo(80),
        reason: 'a fresh 90-day window after Update');

    // Close the menu so no overlay outlives the test.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });
}
