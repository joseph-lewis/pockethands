// Thin client for `GET /api/v1/git/branches/search` — the searchable branch
// list behind the chat app-bar branch picker (GOCODE_NOTIFY_ENHANCEMENT PRD
// §5.3 / T-A7).
//
// This is the endpoint the codebase deferred when it shipped the free-text
// branch input (`new_chat_screen.dart` header comment "Branch dropdown via
// `/git/branches/search`: … its own future task"). T-A7 wires it now: the
// branch picker calls [search] for the active conversation's repo and falls
// back to a plain free-text field if the endpoint is unavailable for that repo.
//
// Auth is the active account's JWT (attached by the [AuthInterceptor] on
// [authenticatedDioProvider]); the server uses that user's stored provider
// OAuth token to enumerate branches, so per-user isolation is enforced
// server-side and we just render whatever it returns. Parsing is FORGIVING: a
// bare `["main", …]` array, an array of `{ "name": … }` objects, or a
// `{ "branches": [...] }` envelope all decode to a list of branch names, so a
// minor server-shape choice never breaks the picker.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

/// Outcome of a [GitBranchesService.search] call. A value type so the picker
/// can tell "session expired" (401/403) from "no branches / endpoint missing"
/// (which both fall back to free-text) without inspecting [DioException].
sealed class GitBranchesResult {
  const GitBranchesResult();
}

class GitBranchesOk extends GitBranchesResult {
  const GitBranchesOk(this.branches);
  final List<String> branches;
}

class GitBranchesUnauthorized extends GitBranchesResult {
  const GitBranchesUnauthorized();
}

class GitBranchesError extends GitBranchesResult {
  const GitBranchesError(this.message);
  final String message;
}

class GitBranchesService {
  GitBranchesService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/git/branches/search?repository=<full_name>&provider=<p>&query=<q>`.
  ///
  /// [repository] is the repo `owner/repo` the branches belong to. [provider]
  /// is the git provider (for example `github`). Both are required because the
  /// server returns a clear 400/422 when callers omit repo context. [query]
  /// filters branch names server-side; an empty query returns the first page.
  Future<GitBranchesResult> search({
    required String baseUrl,
    required String repository,
    required String provider,
    String query = '',
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GitBranchesError('Server URL is not configured.');
    }
    final trimmedRepository = repository.trim();
    final trimmedProvider = provider.trim();
    if (trimmedRepository.isEmpty) {
      throw ArgumentError.value(repository, 'repository', 'must not be empty');
    }
    if (trimmedProvider.isEmpty) {
      throw ArgumentError.value(provider, 'provider', 'must not be empty');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/git/branches/search',
        queryParameters: <String, dynamic>{
          'repository': trimmedRepository,
          'provider': trimmedProvider,
          // The server's `/git/branches/search` declares `query` as a REQUIRED
          // query param (no default) and uses `if query:` server-side to switch
          // between "search" and "list all branches". Omitting it on an empty
          // query => FastAPI 422 "field required". So ALWAYS send `query`, even
          // empty — the server treats "" as "list all branches" (the default
          // browse case the picker opens with). Verified live: empty-query
          // omission was the 422 the new-chat branch picker hit (2026-06-04).
          'query': query.trim(),
        },
        cancelToken: cancelToken,
        options: Options(
          // Inspect the status ourselves so 401/403 map cleanly and a 404
          // (endpoint not deployed for this repo) becomes a soft error the
          // picker turns into its free-text fallback rather than a crash.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GitBranchesUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GitBranchesError('Server replied with HTTP $code.');
      }
      return GitBranchesOk(_parseBranches(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        // Caller-initiated cancellation (typing a new query) — surface an empty
        // list so the picker simply waits for the next request.
        return const GitBranchesOk(<String>[]);
      }
      return GitBranchesError(_humanize(e));
    } catch (e) {
      return GitBranchesError(e.toString());
    }
  }

  /// Accept a bare array of strings, an array of `{name|branch}` objects, or a
  /// `{ "branches": [...] }` / `{ "items": [...] }` envelope (forgiving, mirrors
  /// `_parseOverrides`). Blank names are dropped and order is preserved.
  ///
  /// The deployed OpenHands `/git/branches/search` returns the paginated
  /// `{"items": [{"name": …, "commit_sha": …}], "next_page_id": …}` shape — so
  /// `items` MUST be handled here, otherwise every branch silently drops and the
  /// picker shows only the free-text fallback even though the server returned a
  /// full list. (Verified live 2026-06-04: gocode-sync returned 2 branches under
  /// `items` that the old parser discarded.)
  static List<String> _parseBranches(Object? data) {
    final list = switch (data) {
      List<dynamic> l => l,
      Map<String, dynamic> m when m['branches'] is List =>
        m['branches'] as List,
      Map<String, dynamic> m when m['items'] is List => m['items'] as List,
      _ => const <dynamic>[],
    };
    final out = <String>[];
    for (final item in list) {
      final name = switch (item) {
        String s => s,
        Map m => (m['name'] ?? m['branch'] ?? '').toString(),
        _ => '',
      };
      final trimmed = name.trim();
      if (trimmed.isNotEmpty) out.add(trimmed);
    }
    return out;
  }

  static String _humanize(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'The server took too long to respond.',
      DioExceptionType.connectionError =>
        'Could not reach the server. Check your connection.',
      _ => e.message ?? 'Network error: ${e.type.name}.',
    };
  }
}

/// Riverpod-injectable singleton built on [authenticatedDioProvider] so requests
/// carry the active account's JWT. Tests override this with a fake service.
final gitBranchesServiceProvider = Provider<GitBranchesService>((ref) {
  return GitBranchesService(dio: ref.watch(authenticatedDioProvider));
});
