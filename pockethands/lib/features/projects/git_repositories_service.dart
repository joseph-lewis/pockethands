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
import 'repository.dart';

/// Outcome of a [GitRepositoriesService.search] call. Pulled out into
/// a value type so the UI can distinguish "auth expired" (401) from
/// "no repos matched" (empty list) without inspecting `DioException`.
sealed class GitRepositoriesResult {
  const GitRepositoriesResult();
}

class GitRepositoriesOk extends GitRepositoriesResult {
  const GitRepositoriesOk(this.items);
  final List<Repository> items;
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
      final items = Repository.listFromJson(response.data);
      return GitRepositoriesOk(items);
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

  /// Fans out [search] across every linked provider in [providers] in
  /// parallel and concatenates the successful results. One provider's
  /// 401/error never aborts the others — failed providers are logged
  /// via [debugPrint] and their slot contributes zero rows.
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
    final results = await Future.wait(
      providers.map(
        (p) => search(
          baseUrl: baseUrl,
          query: query,
          provider: p,
          cancelToken: cancelToken,
        ),
      ),
    );
    final merged = <Repository>[];
    for (var i = 0; i < providers.length; i++) {
      final r = results[i];
      switch (r) {
        case GitRepositoriesOk(:final items):
          merged.addAll(items);
        case GitRepositoriesUnauthorized():
          debugPrint(
            'searchAllLinkedProviders: ${providers[i]} unauthorized',
          );
        case GitRepositoriesProviderNotConnected():
          // One provider not being connected never aborts the others
          // (T-6) — its slot just contributes zero rows, same as a 401.
          debugPrint(
            'searchAllLinkedProviders: ${providers[i]} provider not connected',
          );
        case GitRepositoriesError(:final message):
          debugPrint(
            'searchAllLinkedProviders: ${providers[i]} error: $message',
          );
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
  return service.search(
    baseUrl: q.baseUrl,
    query: q.query,
    provider: q.provider,
    cancelToken: cancelToken,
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
  final items = await service.searchAllLinkedProviders(
    baseUrl: q.baseUrl,
    providers: q.providers,
    query: q.query,
    cancelToken: cancelToken,
  );
  return GitRepositoriesOk(items);
});
