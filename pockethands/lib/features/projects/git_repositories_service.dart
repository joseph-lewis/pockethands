// Thin client for `GET /api/v1/git/repositories/search` (PRD §4.6).
//
// The endpoint is auth-gated: the auth interceptor attaches the active
// account's JWT and the OpenHands server uses that user's stored GitHub
// OAuth token to enumerate visible repos (PRD §3.6, §4.6). Different
// signed-in users → different repo lists; that isolation is enforced
// server-side and we just render whatever the server returns.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import 'repositories_repository.dart';
import 'repository.dart';

/// Outcome of a [GitRepositoriesService.search] call. Pulled out into
/// a value type so the UI can distinguish "auth expired" (401) from
/// "no repos matched" (empty list) without inspecting `DioException`.
sealed class GitRepositoriesResult {
  const GitRepositoriesResult();
}

class GitRepositoriesOk extends GitRepositoriesResult {
  const GitRepositoriesOk(this.items, {this.nextPageId});
  final List<Repository> items;

  /// Opaque cursor for the next page, or `null` when this is the last
  /// page. [searchAllPages] walks this until it's `null` so callers see
  /// every repo, not just the server's first page.
  final String? nextPageId;
}

class GitRepositoriesUnauthorized extends GitRepositoriesResult {
  const GitRepositoriesUnauthorized();
}

/// The app JWT is valid (so the user is signed in) but the server
/// returned **403** — it could not read this provider's repositories
/// because the user's provider OAuth token is missing / not connected
/// server-side (T-6, PRD §T-6). This is distinct from
/// [GitRepositoriesUnauthorized] (401 = expired session): here the fix
/// is to reconnect the provider, NOT to sign in again. [provider] is the
/// linked-provider kind the search was scoped to (e.g. `'github'`,
/// `'gitlab'`), or `null` when the request omitted the param.
class GitRepositoriesProviderNotConnected extends GitRepositoriesResult {
  const GitRepositoriesProviderNotConnected(this.provider);
  final String? provider;
}

class GitRepositoriesError extends GitRepositoriesResult {
  const GitRepositoriesError(this.message);
  final String message;
}

class GitRepositoriesService {
  GitRepositoriesService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/git/repositories/search?provider=<p>&query=<q>`.
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]). [query] is the user's search text;
  /// when empty the server returns the user's recent / pinned repos
  /// (current OpenHands behaviour). [provider] is the linked-provider
  /// kind (e.g. `'github'`, `'gitlab'`); when `null` the param is
  /// omitted and the server applies its own default (GitHub today).
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GitRepositoriesError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/git/repositories/search';
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: <String, dynamic>{
          'provider': ?provider,
          if (query.trim().isNotEmpty) 'query': query.trim(),
          // Ask for the server's max page size (it clamps to ≤100) so we
          // need the fewest round-trips to enumerate everything.
          'limit': limit,
          // Opaque cursor from the previous page's `next_page_id`.
          'page_id': ?pageId,
        },
        cancelToken: cancelToken,
        options: Options(
          // Inspect the status code ourselves so 401 maps cleanly to
          // `Unauthorized` (the auth interceptor will also fire and
          // bounce the user back to onboarding, but we still want a
          // typed result for tests / non-router callers).
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      // Split 401 from 403 (T-6): 401 = the app JWT expired → sign in
      // again; 403 = JWT fine but the provider OAuth token is missing /
      // can't read repos → reconnect the provider. Conflating them shows
      // a misleading "session expired" right after a valid login.
      if (code == 401) {
        return const GitRepositoriesUnauthorized();
      }
      if (code == 403) {
        return GitRepositoriesProviderNotConnected(provider);
      }
      if (code < 200 || code >= 300) {
        return GitRepositoriesError('Server replied with HTTP $code.');
      }
      final page = Repository.pageFromJson(response.data);
      return GitRepositoriesOk(page.items, nextPageId: page.nextPageId);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        // Swallow cancellations — the caller initiated them.
        return const GitRepositoriesOk(<Repository>[]);
      }
      return GitRepositoriesError(_humanize(e));
    } catch (e) {
      return GitRepositoriesError(e.toString());
    }
  }

  /// Walks EVERY page of a single-provider search, following the
  /// server's opaque `next_page_id` cursor until it's exhausted, and
  /// returns the concatenated rows.
  ///
  /// Why this exists: `/git/repositories/search` is paginated and caps
  /// each page at `limit ≤ 100`. The old single-shot [search] only ever
  /// fetched page 1, so a user with >100 repos on a provider (or the
  /// merged GitHub+GitLab list) saw a truncated count (the "stuck at
  /// ~60 projects" bug). This loops so the Projects list and the home
  /// "N projects" count are complete.
  ///
  /// Safety: capped at [maxPages] (default 50 → up to 5000 repos) so a
  /// server that ever returned a non-terminating cursor can't spin
  /// forever. A non-OK page (401/403/error/cancel) stops the walk and
  /// returns whatever was accumulated so far (partial > nothing).
  /// Duplicate `full_name`s across pages are de-duplicated defensively.
  Future<List<Repository>> searchAllPages({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    int maxPages = 50,
    CancelToken? cancelToken,
  }) async {
    final out = <Repository>[];
    final seen = <String>{};
    String? pageId;
    var pages = 0;
    while (pages < maxPages) {
      final result = await search(
        baseUrl: baseUrl,
        query: query,
        provider: provider,
        limit: limit,
        pageId: pageId,
        cancelToken: cancelToken,
      );
      if (result is! GitRepositoriesOk) {
        // 401 / 403 / error / cancel — stop and keep what we have.
        if (out.isEmpty) {
          // Propagate the typed failure when we got nothing at all, so a
          // single-provider caller can still distinguish 401 vs 403.
          return _rethrowableEmpty(result, out);
        }
        // A FAILURE PART-WAY THROUGH (page 2+) means the returned list is
        // INCOMPLETE — we keep the partial set (better than nothing; the
        // home count auto-refreshes) but log loudly so an undercount has a
        // breadcrumb rather than looking like a successful complete fetch.
        // (Sentinel a2egq88u: a swallowed late-page failure must not be
        // indistinguishable from success.)
        debugPrint(
          'searchAllPages: ${provider ?? "(default)"} pagination stopped '
          'early after page $pages with a ${result.runtimeType}; returning '
          '${out.length} partial repo(s) — list may be INCOMPLETE.',
        );
        break;
      }
      for (final r in result.items) {
        if (seen.add(r.fullName)) out.add(r);
      }
      pages++;
      final next = result.nextPageId;
      if (next == null || next.isEmpty) break;
      pageId = next;
    }
    return out;
  }

  // When the very first page failed we have no rows; the fan-out caller
  // (`searchAllLinkedProviders`) only wants the merged rows, so an empty
  // list is the right answer there. Kept as a seam so a future
  // single-provider paginating caller could surface the typed failure.
  List<Repository> _rethrowableEmpty(
    GitRepositoriesResult failure,
    List<Repository> acc,
  ) {
    switch (failure) {
      case GitRepositoriesUnauthorized():
        debugPrint('searchAllPages: unauthorized on first page');
      case GitRepositoriesProviderNotConnected():
        debugPrint('searchAllPages: provider not connected on first page');
      case GitRepositoriesError(:final message):
        debugPrint('searchAllPages: error on first page: $message');
      case GitRepositoriesOk():
        break;
    }
    return acc;
  }

  /// Fans out [searchAllPages] across every linked provider in
  /// [providers] in parallel and concatenates the successful results.
  /// One provider's 401/error never aborts the others — failed providers
  /// contribute zero rows. Each provider is fully paginated (all pages).
  ///
  /// Repos keep their per-row `gitProvider` field (decoded from the
  /// server payload, see [Repository.fromJson]) so callers can group
  /// or badge by provider after the merge.
  Future<List<Repository>> searchAllLinkedProviders({
    required String baseUrl,
    required List<String> providers,
    required String query,
    CancelToken? cancelToken,
  }) async {
    if (providers.isEmpty) return const <Repository>[];
    // Each provider walks ALL its pages (searchAllPages) in parallel, so
    // the merged list is complete across GitHub + GitLab, not capped at
    // the first page of each. A provider that fails contributes [].
    final perProvider = await Future.wait(
      providers.map(
        (p) => searchAllPages(
          baseUrl: baseUrl,
          query: query,
          provider: p,
          cancelToken: cancelToken,
        ),
      ),
    );
    // De-duplicate, keyed on (provider, fullName) — NOT fullName alone.
    // `owner/repo` is not globally unique: a GitHub repo and a GitLab repo
    // can legitimately share the same `owner/repo` while being distinct.
    // Keying on the pair keeps both (so GitLab repos are never hidden by a
    // GitHub name collision — the whole point of this fix) while still
    // collapsing genuine intra-provider duplicates that slipped past the
    // per-provider de-dup in [searchAllPages].
    final merged = <Repository>[];
    final seen = <String>{};
    for (final rows in perProvider) {
      for (final r in rows) {
        if (seen.add('${r.gitProvider}\u0000${r.fullName}')) merged.add(r);
      }
    }
    return merged;
  }

  static String _humanize(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Connection timed out. Check Tailscale is up and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Is Tailscale connected?';
      case DioExceptionType.cancel:
        return 'Request cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so requests automatically carry the
/// active account's JWT.
final gitRepositoriesServiceProvider = Provider<GitRepositoriesService>((ref) {
  return GitRepositoriesService(dio: ref.watch(authenticatedDioProvider));
});

/// Parameters for [gitRepositoriesSearchProvider]. We use a value type
/// (`==` + `hashCode`) so Riverpod can de-duplicate identical queries
/// — typing the same character twice in the search bar shouldn't fire
/// a second HTTP request.
@immutable
class GitRepositoriesQuery {
  const GitRepositoriesQuery({
    required this.baseUrl,
    this.query = '',
    this.provider,
  });
  final String baseUrl;
  final String query;

  /// Optional `?provider=` filter forwarded to the server. `null` omits
  /// the param so the server falls back to its own default (GitHub
  /// today). Non-null pins the search to a single linked provider, used
  /// by the provider-filter chips on `ProjectListScreen` (T-GL-F8).
  final String? provider;

  @override
  bool operator ==(Object other) =>
      other is GitRepositoriesQuery &&
      other.baseUrl == baseUrl &&
      other.query == query &&
      other.provider == provider;

  @override
  int get hashCode => Object.hash(baseUrl, query, provider);
}

/// Async family provider — the ProjectListScreen watches
/// `gitRepositoriesSearchProvider(GitRepositoriesQuery(...))` and the
/// list rebuilds whenever the query string changes.
final gitRepositoriesSearchProvider = FutureProvider.autoDispose
    .family<GitRepositoriesResult, GitRepositoriesQuery>((ref, q) async {
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final service = ref.watch(gitRepositoriesServiceProvider);
  final repo = ref.watch(repositoriesRepositoryProvider);
  final scope = ref.watch(cacheScopeProvider);

  // The network walk: fetch page 1 first so a 401/403/error is surfaced with
  // its typed result (the ProjectListScreen renders distinct "sign in" vs
  // "reconnect provider" states off these). If page 1 is OK and the server
  // handed back a cursor, walk the rest and merge so the list is complete
  // (not capped at the server's first page — the "~60" bug).
  Future<GitRepositoriesResult> fetch() async {
    final first = await service.search(
      baseUrl: q.baseUrl,
      query: q.query,
      provider: q.provider,
      cancelToken: cancelToken,
    );
    if (first is! GitRepositoriesOk) return first;
    if (first.nextPageId == null || first.nextPageId!.isEmpty) return first;

    final merged = <Repository>[];
    final seen = <String>{};
    for (final r in first.items) {
      if (seen.add(r.fullName)) merged.add(r);
    }
    String? pageId = first.nextPageId;
    var pages = 1;
    const maxPages = 50;
    while (pageId != null && pageId.isNotEmpty && pages < maxPages) {
      final next = await service.search(
        baseUrl: q.baseUrl,
        query: q.query,
        provider: q.provider,
        pageId: pageId,
        cancelToken: cancelToken,
      );
      if (next is! GitRepositoriesOk) break; // keep what we have
      for (final r in next.items) {
        if (seen.add(r.fullName)) merged.add(r);
      }
      pages++;
      pageId = next.nextPageId;
    }
    return GitRepositoriesOk(merged);
  }

  // Read through the cache (T-C4): unfiltered queries are cached + served
  // offline; a live search query (non-empty) bypasses the cache. A single
  // provider chip merges (never replaces the whole account cache) and reads
  // only that provider's cached rows.
  return repo.read(
    scope: scope,
    fetch: fetch,
    cacheable: q.query.trim().isEmpty,
    replaceAll: false,
    providerFilter: q.provider,
    isOffline: ref.watch(connectivityControllerProvider).isOffline,
  );
});

/// Parameters for [gitRepositoriesAllProvidersSearchProvider]. Mirrors
/// [GitRepositoriesQuery] but carries the list of providers to fan out
/// to — used when the user selects the "All" provider-filter chip and
/// has more than one linked provider (T-GL-F8). The list is compared
/// element-wise so two queries with identical provider order are
/// de-duplicated by Riverpod's family cache.
@immutable
class GitRepositoriesAllProvidersQuery {
  const GitRepositoriesAllProvidersQuery({
    required this.baseUrl,
    required this.providers,
    this.query = '',
  });
  final String baseUrl;
  final List<String> providers;
  final String query;

  @override
  bool operator ==(Object other) {
    if (other is! GitRepositoriesAllProvidersQuery) return false;
    if (other.baseUrl != baseUrl || other.query != query) return false;
    if (other.providers.length != providers.length) return false;
    for (var i = 0; i < providers.length; i++) {
      if (other.providers[i] != providers[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(baseUrl, query, Object.hashAll(providers));
}

/// Async family provider — fans out [search] across each provider in
/// [GitRepositoriesAllProvidersQuery.providers] in parallel via
/// [GitRepositoriesService.searchAllLinkedProviders] and wraps the
/// merged list in a [GitRepositoriesOk] so callers can reuse the same
/// `AsyncValue<GitRepositoriesResult>` rendering path as the
/// single-provider search. One provider failing does NOT short-circuit
/// the others (per T-GL-F7); we therefore never surface
/// [GitRepositoriesUnauthorized] / [GitRepositoriesError] from this
/// provider — partial successes still render.
final gitRepositoriesAllProvidersSearchProvider = FutureProvider.autoDispose
    .family<GitRepositoriesResult, GitRepositoriesAllProvidersQuery>(
        (ref, q) async {
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final service = ref.watch(gitRepositoriesServiceProvider);
  final repo = ref.watch(repositoriesRepositoryProvider);
  final scope = ref.watch(cacheScopeProvider);

  Future<GitRepositoriesResult> fetch() async {
    final items = await service.searchAllLinkedProviders(
      baseUrl: q.baseUrl,
      providers: q.providers,
      query: q.query,
      cancelToken: cancelToken,
    );
    return GitRepositoriesOk(items);
  }

  // This is THE canonical offline-projects path (T-C4): the unfiltered
  // all-providers list. `replaceAll` atomically swaps the whole account cache
  // so the offline project COUNT (the "131 projects" path + the Home greeting
  // count) exactly mirrors the last good fetch. A non-empty search query
  // bypasses the cache (offline search is non-goal N4).
  return repo.read(
    scope: scope,
    fetch: fetch,
    cacheable: q.query.trim().isEmpty,
    replaceAll: true,
    isOffline: ref.watch(connectivityControllerProvider).isOffline,
  );
});
