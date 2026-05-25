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
      if (code == 401 || code == 403) {
        return const GitRepositoriesUnauthorized();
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
  const GitRepositoriesQuery({required this.baseUrl, this.query = ''});
  final String baseUrl;
  final String query;

  @override
  bool operator ==(Object other) =>
      other is GitRepositoriesQuery &&
      other.baseUrl == baseUrl &&
      other.query == query;

  @override
  int get hashCode => Object.hash(baseUrl, query);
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
    cancelToken: cancelToken,
  );
});
