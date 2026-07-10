// T-D6 — the Open-affordance metadata (Web-Install Dedup + Update PRD §3.3).
// When a repo has a live site, the web Open overflow menu surfaces the live
// site's metadata (URL + "Deployed <relative time>" + "Expires in N days") and a
// "Copy URL" action alongside the existing "Update". These tests lock that:
//   - the pure relative-time label helpers on WebSiteRecord (deployedAtLabel /
//     expiresInLabel) against a fixed `now`;
//   - the menu renders the URL/deployed/expires metadata + a Copy URL item;
//   - Copy URL writes the live URL to the clipboard and confirms with a snack.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/apk_install/installed_targets_providers.dart';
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
const _kUrl = 'https://mysite.jeltechsolutions.com';

const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: 'mysite',
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

/// A live (non-expired) site deployed 2 days ago, expiring in ~30 days. The
/// `+hours` buffers keep the truncating `inDays` arithmetic stable across the few
/// ms the test itself takes to run.
WebSiteRecord _liveSite() {
  final now = DateTime.now();
  return WebSiteRecord(
    slug: 'mysite',
    repo: _kAppName,
    url: _kUrl,
    createdAt: now.subtract(const Duration(days: 2, hours: 1)),
    expiresAt: now.add(const Duration(days: 30, hours: 1)),
  );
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
  // -------------------------------------------------------------------------
  // Pure label helpers (deterministic against a fixed `now`).
  // -------------------------------------------------------------------------
  group('WebSiteRecord relative-time labels', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1_700_000_000 * 1000);

    WebSiteRecord at({DateTime? created, DateTime? expires}) => WebSiteRecord(
          slug: 's',
          repo: 'a/b',
          createdAt: created,
          expiresAt: expires,
        );

    test('deployedAtLabel buckets seconds/minutes/hours/days', () {
      expect(at(created: now.subtract(const Duration(seconds: 5)))
          .deployedAtLabel(now), 'Deployed just now');
      expect(at(created: now.subtract(const Duration(minutes: 1)))
          .deployedAtLabel(now), 'Deployed 1 minute ago');
      expect(at(created: now.subtract(const Duration(minutes: 9)))
          .deployedAtLabel(now), 'Deployed 9 minutes ago');
      expect(at(created: now.subtract(const Duration(hours: 1)))
          .deployedAtLabel(now), 'Deployed 1 hour ago');
      expect(at(created: now.subtract(const Duration(hours: 5)))
          .deployedAtLabel(now), 'Deployed 5 hours ago');
      expect(at(created: now.subtract(const Duration(days: 3)))
          .deployedAtLabel(now), 'Deployed 3 days ago');
    });

    test('deployedAtLabel degrades when createdAt is absent', () {
      expect(at().deployedAtLabel(now), 'Deployed recently');
    });

    test('expiresInLabel reports remaining TTL, expired, or empty', () {
      expect(at(expires: now.add(const Duration(days: 30)))
          .expiresInLabel(now), 'Expires in 30 days');
      expect(at(expires: now.add(const Duration(days: 1)))
          .expiresInLabel(now), 'Expires in 1 day');
      expect(at(expires: now.add(const Duration(hours: 5)))
          .expiresInLabel(now), 'Expires in 5 hours');
      expect(at(expires: now.add(const Duration(minutes: 30)))
          .expiresInLabel(now), 'Expires soon');
      expect(at(expires: now.subtract(const Duration(days: 1)))
          .expiresInLabel(now), 'Expired');
      // No recorded expiry → no label.
      expect(at().expiresInLabel(now), '');
    });
  });

  // -------------------------------------------------------------------------
  // The Open menu metadata + Copy URL.
  // -------------------------------------------------------------------------
  const menuKey = ValueKey('web-open-menu');

  Future<void> pumpBar(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apkDetectServiceProvider.overrideWithValue(
            _FakeApkDetect(const ApkDetectResult.notInstallable('not android')),
          ),
          webDetectServiceProvider
              .overrideWithValue(_FakeWebDetect(_webInstallable)),
          webSitesProvider.overrideWith((ref) async => [_liveSite()]),
          // The real drift-backed provider requires a signed-in account +
          // live database; not available in this offline widget test. Force
          // "no on-device row" so `webInstalledUrlProvider` falls through to
          // the (overridden) server list above, per T-D6 A2 resolution order.
          liveInstalledTargetProvider(_kAppName)
              .overrideWith((ref) => Stream.value(null)),
          // `webDetectProvider` reads through `detectCacheStoreProvider`
          // (default impl hits real `SharedPreferences`, un-mocked in a bare
          // widget test → the FutureProvider never resolves and the whole
          // subtree stays stuck in its loading branch, hiding the Open menu).
          // Swap in the in-memory fake so the cache path resolves instantly.
          detectCacheStoreProvider
              .overrideWithValue(InMemoryDetectCacheStore()),
        ],
        child: const MaterialApp(
          home: Scaffold(appBar: _TestAppBar(), body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the Open menu surfaces URL + deployed-at + expires-in',
      (tester) async {
    await pumpBar(tester);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('web-site-meta')), findsOneWidget);
    expect(find.byKey(const ValueKey('web-site-meta-url')), findsOneWidget);
    expect(find.text(_kUrl), findsOneWidget);
    expect(find.text('Deployed 2 days ago'), findsOneWidget);
    expect(find.text('Expires in 30 days'), findsOneWidget);
  });

  testWidgets('Copy URL writes the live URL to the clipboard', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await pumpBar(tester);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    final copyItem = find.byKey(const ValueKey('web-copy-url-action'));
    expect(copyItem, findsOneWidget);
    await tester.tap(copyItem);
    await tester.pumpAndSettle();

    expect(copied, _kUrl);
    expect(find.text('Link copied'), findsOneWidget);
  });
}
