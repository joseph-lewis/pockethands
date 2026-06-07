// T-D3 — `webInstalledUrlProvider` is now DERIVED from the durable server list
// (`webSitesProvider`) with an in-session optimistic override, instead of the old
// in-session-only `StateProvider` that defaulted to `null` (the restart bug,
// Web-Install Dedup PRD §0/§3.1). These tests lock the resolution order:
//   1. optimistic in-session URL wins (instant Install→Open flip),
//   2. else the server list joined by repo (live site → its URL),
//   3. expired / no-match / still-loading → null (→ show Install, no false Open).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_sites_service.dart';

void main() {
  const repo = 'me/site';
  final now = DateTime.now();

  WebSiteRecord siteFor(String r, {required String url, DateTime? expiresAt}) =>
      WebSiteRecord(
        slug: 'mysite',
        repo: r,
        url: url,
        expiresAt: expiresAt,
      );

  ProviderContainer containerWith(List<WebSiteRecord> sites) {
    final c = ProviderContainer(
      overrides: [
        webSitesProvider.overrideWith((ref) async => sites),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('derives the URL from the server list once the fetch resolves '
      '(persists across a restart)', () async {
    final c = containerWith([
      siteFor(repo,
          url: 'https://mysite.jeltechsolutions.com',
          expiresAt: now.add(const Duration(days: 30))),
    ]);
    await c.read(webSitesProvider.future);
    expect(c.read(webInstalledUrlProvider(repo)),
        'https://mysite.jeltechsolutions.com');
  });

  test('returns null for a repo with no server site (→ Install)', () async {
    final c = containerWith(const []);
    await c.read(webSitesProvider.future);
    expect(c.read(webInstalledUrlProvider(repo)), isNull);
  });

  test('an expired server site degrades to null (→ Install, PRD §3.2 row 4)',
      () async {
    final c = containerWith([
      siteFor(repo,
          url: 'https://old.jeltechsolutions.com',
          expiresAt: now.subtract(const Duration(days: 1))),
    ]);
    await c.read(webSitesProvider.future);
    expect(c.read(webInstalledUrlProvider(repo)), isNull);
  });

  test('a site with no url degrades to null', () async {
    final c = containerWith([
      WebSiteRecord(
        slug: 'mysite',
        repo: repo,
        url: null,
        expiresAt: now.add(const Duration(days: 30)),
      ),
    ]);
    await c.read(webSitesProvider.future);
    expect(c.read(webInstalledUrlProvider(repo)), isNull);
  });

  test('the in-session optimistic URL wins instantly (no fetch needed)',
      () async {
    final c = containerWith(const []);
    c.read(webInstalledUrlOptimisticProvider(repo).notifier).state =
        'https://fresh.jeltechsolutions.com';
    expect(c.read(webInstalledUrlProvider(repo)),
        'https://fresh.jeltechsolutions.com');
  });

  test('optimistic URL overrides the server list when both are present',
      () async {
    final c = containerWith([
      siteFor(repo,
          url: 'https://server.jeltechsolutions.com',
          expiresAt: now.add(const Duration(days: 30))),
    ]);
    await c.read(webSitesProvider.future);
    c.read(webInstalledUrlOptimisticProvider(repo).notifier).state =
        'https://optimistic.jeltechsolutions.com';
    expect(c.read(webInstalledUrlProvider(repo)),
        'https://optimistic.jeltechsolutions.com');
  });

  test('before the server list resolves, falls back to null (cold start shows '
      'Install, not a false Open)', () {
    final c = containerWith([
      siteFor(repo,
          url: 'https://mysite.jeltechsolutions.com',
          expiresAt: now.add(const Duration(days: 30))),
    ]);
    // No await — webSitesProvider is still AsyncLoading.
    expect(c.read(webInstalledUrlProvider(repo)), isNull);
  });

  test('only the matching repo joins; another repo stays null', () async {
    final c = containerWith([
      siteFor('someone/other',
          url: 'https://other.jeltechsolutions.com',
          expiresAt: now.add(const Duration(days: 30))),
    ]);
    await c.read(webSitesProvider.future);
    expect(c.read(webInstalledUrlProvider(repo)), isNull);
  });
}
