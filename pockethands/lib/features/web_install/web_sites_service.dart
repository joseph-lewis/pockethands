// WebSitesService — the Flutter client for the caller's *persisted* web sites
// (Web-Install Dedup + Update PRD §3.1, T-D2 consuming the existing server
// endpoint `GET /api/v1/web/sites`). It is what makes "Install→Open" survive an
// app restart: instead of trusting an in-session-only flag, the client hydrates
// "is this repo already deployed?" from the server's owner-scoped site list.
//
// The exact wire shape this parses is documented (no guessing) in
// `docs/test-reports/2026-06-07-web-dedup/identity.md` §2 — read from the live
// server overlay (`web_registry.py` `WebSiteRecord.to_public()` +
// `web_deploy.py` `/sites` handler). Highlights that drive the parsing below:
//
//   * Envelope is `{"sites": [ ...records... ]}`.
//   * Keys are camelCase (`gitProvider`, `moduleDir`, `createdAt`, `expiresAt`)
//     EXCEPT the bare `repo`/`slug`/`url`/`kind`/`ref`.
//   * `createdAt`/`expiresAt` are epoch SECONDS as a float (not millis, not ISO).
//   * There is NO `status` field — presence in the list already implies "ready"
//     (the server only persists a record once a deploy reaches READY). "Expired"
//     is derived client-side from `expiresAt` (mirrors the server's own
//     `now >= expires_at ⇒ gone` check).
//
// Like `WebDetectService`, every failure mode (auth/network/parse/non-2xx)
// resolves to an EMPTY list rather than throwing — a broken probe must degrade to
// "not deployed → show Install", never surface a false "Open".

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';

/// One persisted web site owned by the caller, as returned by
/// `GET /api/v1/web/sites` (the server `WebSiteRecord.to_public()` shape). The
/// dedup join key is [repo] (`owner/name`) — the SAME normalized string the
/// detect/deploy flow already sends as `fullName`.
@immutable
class WebSiteRecord {
  const WebSiteRecord({
    required this.slug,
    required this.repo,
    this.gitProvider,
    this.ref,
    this.moduleDir,
    this.kind,
    this.createdAt,
    this.expiresAt,
    this.url,
  });

  /// The site slug (`<slug>.jeltechsolutions.com`). Reused on re-deploy.
  final String slug;

  /// The source repo identity in `owner/name` form — the dedup join key.
  final String repo;

  /// `github` | `gitlab` | … — present, but `repo` alone is today's join key.
  final String? gitProvider;

  /// The deployed git ref/branch, when recorded (nullable).
  final String? ref;

  /// The web app module dir within the repo (`''`/null = repo root).
  final String? moduleDir;

  /// The detected stack (`vite`/`static`/…), when recorded (nullable).
  final String? kind;

  /// When the site was (re)deployed. Parsed from epoch-seconds float; the
  /// 90-day TTL clock is reset on every re-deploy.
  final DateTime? createdAt;

  /// When the site is reaped (`createdAt + 90d`). Drives the expired→Install
  /// fallback (PRD §3.2 row 4).
  final DateTime? expiresAt;

  /// The live public URL — what "Open" visits (nullable on a malformed record).
  final String? url;

  /// `true` when the site is past its TTL at [now] — mirrors the server's own
  /// `now >= expires_at ⇒ gone` check (`web_registry.py` `live_record`). An
  /// expired site degrades to **Install** (PRD §3.2). A record with no
  /// `expiresAt` is treated as NOT expired (degrade gracefully on old records).
  bool isExpired(DateTime now) =>
      expiresAt != null && !now.isBefore(expiresAt!);

  /// `true` when the site is present AND not past its TTL — i.e. a real,
  /// openable site (PRD §3.2 "matching site, status ready" → Open).
  bool isLive(DateTime now) => !isExpired(now);

  /// Human "Deployed `<relative time>`" label (PRD §3.3) computed against [now]
  /// from [createdAt] — the 90-day TTL clock resets on every re-deploy, so this
  /// reads as "last deployed". Degrades gracefully to 'Deployed recently' when an
  /// old/partial record has no `createdAt`.
  String deployedAtLabel(DateTime now) {
    final at = createdAt;
    if (at == null) return 'Deployed recently';
    final d = now.difference(at);
    if (d.isNegative || d.inSeconds < 60) return 'Deployed just now';
    if (d.inMinutes < 60) {
      final m = d.inMinutes;
      return 'Deployed $m ${m == 1 ? 'minute' : 'minutes'} ago';
    }
    if (d.inHours < 24) {
      final h = d.inHours;
      return 'Deployed $h ${h == 1 ? 'hour' : 'hours'} ago';
    }
    final days = d.inDays;
    return 'Deployed $days ${days == 1 ? 'day' : 'days'} ago';
  }

  /// Human "Expires in N days" label (PRD §3.3) computed against [now] from
  /// [expiresAt] — the reason-to-Update hint. Empty string when there's no
  /// recorded expiry (old record); 'Expired' once past the TTL.
  String expiresInLabel(DateTime now) {
    final at = expiresAt;
    if (at == null) return '';
    if (!now.isBefore(at)) return 'Expired';
    final d = at.difference(now);
    if (d.inDays >= 1) {
      final days = d.inDays;
      return 'Expires in $days ${days == 1 ? 'day' : 'days'}';
    }
    if (d.inHours >= 1) {
      final h = d.inHours;
      return 'Expires in $h ${h == 1 ? 'hour' : 'hours'}';
    }
    return 'Expires soon';
  }

  /// Parse one record from the `/sites` array. Returns `null` (and the caller
  /// drops it) only when the entry can't yield a usable join — i.e. it isn't a
  /// map or is missing the `repo`/`slug` keys. Every other field is optional and
  /// parsed defensively so an old/partial record never throws.
  static WebSiteRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final repo = raw['repo'];
    final slug = raw['slug'];
    if (repo is! String || repo.isEmpty) return null;
    if (slug is! String || slug.isEmpty) return null;
    return WebSiteRecord(
      slug: slug,
      repo: repo,
      gitProvider: raw['gitProvider'] as String?,
      ref: raw['ref'] as String?,
      moduleDir: raw['moduleDir'] as String?,
      kind: raw['kind'] as String?,
      createdAt: _epochSecToDate(raw['createdAt']),
      expiresAt: _epochSecToDate(raw['expiresAt']),
      url: raw['url'] as String?,
    );
  }

  /// Convert an epoch-SECONDS value (float or int, per the server shape) to a
  /// local [DateTime]. Returns `null` for an absent/non-numeric value.
  static DateTime? _epochSecToDate(Object? v) {
    if (v is! num) return null;
    return DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
  }

  @override
  bool operator ==(Object other) =>
      other is WebSiteRecord &&
      other.slug == slug &&
      other.repo == repo &&
      other.gitProvider == gitProvider &&
      other.ref == ref &&
      other.moduleDir == moduleDir &&
      other.kind == kind &&
      other.createdAt == createdAt &&
      other.expiresAt == expiresAt &&
      other.url == url;

  @override
  int get hashCode => Object.hash(
        slug,
        repo,
        gitProvider,
        ref,
        moduleDir,
        kind,
        createdAt,
        expiresAt,
        url,
      );

  @override
  String toString() => 'WebSiteRecord($repo → $slug, url: $url)';
}

/// The dedup lookup (PRD §3.1 "derived lookup `deployedSiteForRepo`"). A pure
/// join over the fetched list so it is trivially unit-testable without Riverpod:
/// returns the matching record by exact `repo == fullName` equality (both sides
/// are the same normalized `owner/name`), or `null` when none matches.
///
/// Expiry is intentionally NOT filtered here — the join answers "does the server
/// have a site record for this repo?"; the caller decides Open vs Install via
/// [WebSiteRecord.isExpired] (PRD §3.2 keeps the expired site visible enough to
/// hint "expired, re-deploy"). The server is already owner-scoped, so a record
/// that isn't the caller's is simply never in the list (== no-match).
extension WebSitesLookup on List<WebSiteRecord> {
  WebSiteRecord? deployedSiteForRepo(String fullName) {
    for (final site in this) {
      if (site.repo == fullName) return site;
    }
    return null;
  }
}

/// The sites client. Production wires it with [authenticatedDioProvider]; tests
/// inject a `Dio` carrying a scripted `HttpClientAdapter`.
class WebSitesService {
  WebSitesService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Fetch the caller's owned web sites from `GET /api/v1/web/sites`. NEVER
  /// throws — any auth/network/parse/non-2xx failure resolves to an EMPTY list
  /// so a broken probe degrades to "not deployed → Install" rather than a false
  /// "Open" (the same SOLID requirement as [WebDetectService.detect]).
  Future<List<WebSiteRecord>> listSites({required String baseUrl}) async {
    final url = '$baseUrl/api/v1/web/sites';
    try {
      final resp = await _dio.get<dynamic>(
        url,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return _parseSites(resp.data);
      }
      return const <WebSiteRecord>[];
    } on DioException {
      return const <WebSiteRecord>[];
    } catch (_) {
      return const <WebSiteRecord>[];
    }
  }

  /// Decode the `{"sites": [...]}` envelope into records, dropping any malformed
  /// entry. `static` + exposed so it can be unit-tested against a synthetic body
  /// with no live server (T-D2 parsing coverage).
  static List<WebSiteRecord> _parseSites(Object? body) {
    final sites = body is Map ? body['sites'] : null;
    if (sites is! List) return const <WebSiteRecord>[];
    final out = <WebSiteRecord>[];
    for (final entry in sites) {
      final parsed = WebSiteRecord.fromJson(entry);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  /// Test seam for [_parseSites] (kept private to the library otherwise).
  @visibleForTesting
  static List<WebSiteRecord> parseSitesForTest(Object? body) =>
      _parseSites(body);
}

/// Riverpod-injectable sites client — overridden in tests with a fake `Dio`.
final webSitesServiceProvider = Provider<WebSitesService>((ref) {
  return WebSitesService(dio: ref.watch(authenticatedDioProvider));
});

/// Cached, reactive list of the caller's persisted web sites — the durable
/// source of truth for web "is-deployed?" (PRD §3.1). Fetches once on first read
/// and survives an app restart (the next launch re-fetches). A successful
/// deploy/update can call `ref.invalidate(webSitesProvider)` to refresh
/// immediately so the button flips Install→Open without a restart.
final webSitesProvider = FutureProvider<List<WebSiteRecord>>((ref) async {
  final service = ref.watch(webSitesServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  return service.listSites(baseUrl: baseUrl);
});
