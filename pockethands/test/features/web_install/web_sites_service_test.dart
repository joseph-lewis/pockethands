// T-D2 — pure-function coverage for the persisted-sites client (Web-Install
// Dedup + Update PRD §3.1). These headless, no-network units lock:
//   * parsing the `GET /api/v1/web/sites` wire shape (camelCase keys, epoch-
//     seconds floats, nullable/old records) — per identity.md §2,
//   * the dedup join `deployedSiteForRepo(fullName)` (match / no-match /
//     expired / wrong-owner-not-present),
//   * the never-throw degradation of `listSites` (a broken probe → empty list →
//     "Install", never a false "Open").
// The full live hydrate is the emulator E2E step (T-D8).

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_sites_service.dart';

/// A scripted [HttpClientAdapter] that returns one canned response for every
/// request — enough to exercise [WebSitesService.listSites] with no live server.
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter({this.statusCode = 200, this.body, this.throwError = false});

  final int statusCode;
  final Object? body;
  final bool throwError;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (throwError) {
      throw DioException(requestOptions: options, message: 'boom');
    }
    final encoded = utf8.encode(body == null ? '' : jsonEncode(body));
    return ResponseBody.fromBytes(
      encoded,
      statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

WebSitesService _service({
  int statusCode = 200,
  Object? body,
  bool throwError = false,
}) {
  final dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
    ..httpClientAdapter = _ScriptedAdapter(
      statusCode: statusCode,
      body: body,
      throwError: throwError,
    );
  return WebSitesService(dio: dio);
}

/// Build a record JSON in the exact server shape (identity.md §2).
Map<String, dynamic> _siteJson({
  required String repo,
  String slug = 'my-app',
  String? url = 'https://my-app.jeltechsolutions.com',
  double? createdAt = 1717761600.0,
  double? expiresAt = 1725537600.0,
}) =>
    <String, dynamic>{
      'slug': slug,
      'repo': repo,
      'gitProvider': 'github',
      'ref': 'main',
      'moduleDir': '',
      'kind': 'vite',
      'createdAt': createdAt,
      'expiresAt': expiresAt,
      'url': url,
    };

void main() {
  group('WebSiteRecord.fromJson', () {
    test('decodes the full camelCase server shape with epoch-seconds floats', () {
      final r = WebSiteRecord.fromJson(_siteJson(repo: 'owner/name'));
      expect(r, isNotNull);
      expect(r!.slug, 'my-app');
      expect(r.repo, 'owner/name');
      expect(r.gitProvider, 'github');
      expect(r.ref, 'main');
      expect(r.kind, 'vite');
      expect(r.url, 'https://my-app.jeltechsolutions.com');
      // 1717761600s == 2024-06-07T12:00:00Z; parsed as epoch SECONDS, not millis.
      expect(r.createdAt,
          DateTime.fromMillisecondsSinceEpoch(1717761600 * 1000));
      expect(r.expiresAt,
          DateTime.fromMillisecondsSinceEpoch(1725537600 * 1000));
    });

    test('parses an int epoch (not just float) and integer seconds', () {
      final r = WebSiteRecord.fromJson(<String, dynamic>{
        'slug': 's',
        'repo': 'o/r',
        'createdAt': 1700000000, // int, not float
      });
      expect(r, isNotNull);
      expect(r!.createdAt,
          DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000));
    });

    test('tolerates an old/partial record — missing optional fields stay null',
        () {
      final r = WebSiteRecord.fromJson(<String, dynamic>{
        'slug': 's',
        'repo': 'o/r',
        // no gitProvider / ref / createdAt / expiresAt / url
      });
      expect(r, isNotNull);
      expect(r!.gitProvider, isNull);
      expect(r.ref, isNull);
      expect(r.createdAt, isNull);
      expect(r.expiresAt, isNull);
      expect(r.url, isNull);
    });

    test('returns null when repo or slug is missing/empty (unusable join)', () {
      expect(WebSiteRecord.fromJson(<String, dynamic>{'slug': 's'}), isNull);
      expect(WebSiteRecord.fromJson(<String, dynamic>{'repo': 'o/r'}), isNull);
      expect(
          WebSiteRecord.fromJson(
              <String, dynamic>{'repo': '', 'slug': 's'}),
          isNull);
      expect(WebSiteRecord.fromJson('not a map'), isNull);
      expect(WebSiteRecord.fromJson(null), isNull);
    });
  });

  group('WebSiteRecord.isExpired / isLive', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1720000000 * 1000);

    test('live when expiresAt is in the future', () {
      final r = WebSiteRecord.fromJson(
          _siteJson(repo: 'o/r', expiresAt: 1725537600.0))!;
      expect(r.isExpired(now), isFalse);
      expect(r.isLive(now), isTrue);
    });

    test('expired when now is at/after expiresAt', () {
      final r = WebSiteRecord.fromJson(
          _siteJson(repo: 'o/r', expiresAt: 1710000000.0))!;
      expect(r.isExpired(now), isTrue);
      expect(r.isLive(now), isFalse);
    });

    test('no expiresAt degrades gracefully to NOT expired', () {
      final r = WebSiteRecord.fromJson(
          _siteJson(repo: 'o/r', expiresAt: null))!;
      expect(r.isExpired(now), isFalse);
    });
  });

  group('deployedSiteForRepo (the dedup join)', () {
    final sites = <WebSiteRecord>[
      WebSiteRecord.fromJson(_siteJson(repo: 'alice/blog', slug: 'blog'))!,
      WebSiteRecord.fromJson(
          _siteJson(repo: 'alice/shop', slug: 'shop', expiresAt: 1710000000.0))!,
    ];

    test('match — returns the record whose repo == fullName', () {
      final hit = sites.deployedSiteForRepo('alice/blog');
      expect(hit, isNotNull);
      expect(hit!.slug, 'blog');
    });

    test('no-match — an unknown repo returns null', () {
      expect(sites.deployedSiteForRepo('alice/unknown'), isNull);
      expect(<WebSiteRecord>[].deployedSiteForRepo('alice/blog'), isNull);
    });

    test('expired — the join still returns the record; caller checks expiry', () {
      final now = DateTime.fromMillisecondsSinceEpoch(1720000000 * 1000);
      final hit = sites.deployedSiteForRepo('alice/shop');
      expect(hit, isNotNull);
      // join is by repo only; the EXPIRED status drives the Install fallback.
      expect(hit!.isExpired(now), isTrue);
    });

    test('wrong-owner — server never returns it, so it is simply not in the list',
        () {
      // The endpoint is owner-scoped; another user's site never reaches the
      // client. We model that as "absent" → no-match (no client-side filter).
      expect(sites.deployedSiteForRepo('bob/secret'), isNull);
    });

    test('exact owner/name equality — no partial/substring match', () {
      expect(sites.deployedSiteForRepo('alice/blo'), isNull);
      expect(sites.deployedSiteForRepo('blog'), isNull);
    });
  });

  group('WebSitesService.parseSitesForTest (envelope)', () {
    test('decodes the {"sites": [...]} envelope and drops malformed entries', () {
      final parsed = WebSitesService.parseSitesForTest(<String, dynamic>{
        'sites': <dynamic>[
          _siteJson(repo: 'a/b'),
          <String, dynamic>{'slug': 'no-repo'}, // dropped (no repo)
          'garbage', // dropped (not a map)
          _siteJson(repo: 'c/d', slug: 'cd'),
        ],
      });
      expect(parsed, hasLength(2));
      expect(parsed.map((s) => s.repo), <String>['a/b', 'c/d']);
    });

    test('a body without a sites list yields an empty list', () {
      expect(WebSitesService.parseSitesForTest(<String, dynamic>{}), isEmpty);
      expect(WebSitesService.parseSitesForTest('nope'), isEmpty);
      expect(
          WebSitesService.parseSitesForTest(
              <String, dynamic>{'sites': 'not-a-list'}),
          isEmpty);
    });
  });

  group('WebSitesService.listSites (never throws — degrades to empty)', () {
    test('happy path parses the envelope', () async {
      final svc = _service(body: <String, dynamic>{
        'sites': <dynamic>[_siteJson(repo: 'a/b')],
      });
      final sites = await svc.listSites(baseUrl: 'https://example.test');
      expect(sites, hasLength(1));
      expect(sites.single.repo, 'a/b');
    });

    test('a non-2xx resolves to empty (→ Install, not a false Open)', () async {
      final svc = _service(statusCode: 401, body: <String, dynamic>{});
      expect(await svc.listSites(baseUrl: 'https://example.test'), isEmpty);
    });

    test('a network error resolves to empty', () async {
      final svc = _service(throwError: true);
      expect(await svc.listSites(baseUrl: 'https://example.test'), isEmpty);
    });
  });
}
