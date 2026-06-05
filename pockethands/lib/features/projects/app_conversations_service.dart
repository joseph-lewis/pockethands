// Thin client for `GET /api/v1/app-conversations/search` (PRD §4.2).
//
// The endpoint is auth-gated: the auth interceptor attaches the active
// account's JWT and the OpenHands server scopes the result to that
// user (PRD §3.6, §5.3). Different signed-in users → different chat
// lists; that isolation is enforced server-side, we just render the
// rows.
//
// Today's caller (ProjectDetailScreen, PRD §7.3) filters by
// `selected_repository__eq=<owner/repo>` so the user lands on a
// project's chats. The tracker line also calls out `sandbox_id__eq`
// for the M5 ActiveRunsScreen — we accept both so a single service
// method covers both screens without a v2 rewrite.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import 'app_conversation.dart';
import 'conversations_repository.dart';

/// Outcome of an [AppConversationsService.search] call. Pulled out
/// into a value type so the UI can distinguish "auth expired" (401)
/// from "no chats yet" (empty list) without inspecting `DioException`.
sealed class AppConversationsResult {
  const AppConversationsResult();
}

class AppConversationsOk extends AppConversationsResult {
  const AppConversationsOk(this.items);
  final List<AppConversation> items;
}

class AppConversationsUnauthorized extends AppConversationsResult {
  const AppConversationsUnauthorized();
}

class AppConversationsError extends AppConversationsResult {
  const AppConversationsError(this.message);
  final String message;
}

/// Outcome of an [AppConversationsService.delete] call. A separate type
/// family from the search results so the "Delete chat" UI (Active Runs,
/// T-2) can react to a 401/403 (session expired) distinctly from a
/// generic failure without inspecting `DioException`.
sealed class AppConversationDeleteResult {
  const AppConversationDeleteResult();
}

class AppConversationDeleteOk extends AppConversationDeleteResult {
  const AppConversationDeleteOk();
}

class AppConversationDeleteUnauthorized extends AppConversationDeleteResult {
  const AppConversationDeleteUnauthorized();
}

class AppConversationDeleteError extends AppConversationDeleteResult {
  const AppConversationDeleteError(this.message);
  final String message;
}

class AppConversationsService {
  AppConversationsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/app-conversations/search` with whichever subset
  /// of filters the caller supplied (PRD §4.2).
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]).
  /// [selectedRepository] filters by `owner/repo` — used by
  /// ProjectDetailScreen.
  /// [sandboxId] filters by sandbox UUID — used by ActiveRunsScreen
  /// in a later tracker item.
  /// [titleContains] is the substring filter used by ChatHistorySearch.
  /// [statusIn] filters by a set of server-side status strings — used
  /// by ActiveRunsScreen (PRD §7.5) to fetch only `running` and
  /// `awaiting_input` conversations. Empty / whitespace-only entries
  /// are dropped; if the resulting list is empty the filter is omitted
  /// entirely (so callers can pass `[]` to mean "no status filter"
  /// without sending `status__in=` and triggering a server-side 422).
  Future<AppConversationsResult> search({
    required String baseUrl,
    String? selectedRepository,
    String? sandboxId,
    String? titleContains,
    List<String>? statusIn,
    int? limit,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const AppConversationsError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/app-conversations/search';
    final params = <String, dynamic>{};
    final repo = selectedRepository?.trim();
    if (repo != null && repo.isNotEmpty) {
      // OpenHands' search uses the `__eq` suffix for exact-match
      // filters (mirroring the `sandbox_id__eq` example in PRD §4.2).
      params['selected_repository__eq'] = repo;
    }
    final sb = sandboxId?.trim();
    if (sb != null && sb.isNotEmpty) {
      params['sandbox_id__eq'] = sb;
    }
    final q = titleContains?.trim();
    if (q != null && q.isNotEmpty) {
      params['title__contains'] = q;
    }
    if (statusIn != null) {
      final cleaned = statusIn
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (cleaned.isNotEmpty) {
        // OpenHands' search uses comma-joined values for `__in` filters
        // (mirrors the `status__in=running,awaiting_input` example in
        // PRD §7.5). dio will url-encode the comma per the spec.
        params['status__in'] = cleaned.join(',');
      }
    }
    if (limit != null && limit > 0) {
      params['limit'] = limit;
    }
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: params,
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
        return const AppConversationsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return AppConversationsError('Server replied with HTTP $code.');
      }
      final items = AppConversation.listFromJson(response.data);
      return AppConversationsOk(items);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const AppConversationsOk(<AppConversation>[]);
      }
      return AppConversationsError(_humanize(e));
    } catch (e) {
      return AppConversationsError(e.toString());
    }
  }

  /// Deletes a single conversation via
  /// `DELETE /api/v1/app-conversations/{id}`. The endpoint is auth-gated
  /// and user-scoped server-side (same JWT scoping as [search]), so a
  /// user can only ever delete their own conversations — there is no
  /// cross-user delete surface (T-2 isolation verdict).
  ///
  /// [id] is the opaque conversation UUID — url-encoded defensively even
  /// though server ids carry no `/`.
  Future<AppConversationDeleteResult> delete({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const AppConversationDeleteError('Server URL is not configured.');
    }
    final url =
        '$normalized/api/v1/app-conversations/${Uri.encodeComponent(id)}';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const AppConversationDeleteUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return AppConversationDeleteError('Server replied with HTTP $code.');
      }
      return const AppConversationDeleteOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const AppConversationDeleteError('Request cancelled.');
      }
      return AppConversationDeleteError(_humanize(e));
    } catch (e) {
      return AppConversationDeleteError(e.toString());
    }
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
final appConversationsServiceProvider =
    Provider<AppConversationsService>((ref) {
  return AppConversationsService(dio: ref.watch(authenticatedDioProvider));
});

/// Parameters for [appConversationsSearchProvider]. Value type so
/// Riverpod can de-duplicate identical queries.
@immutable
class AppConversationsQuery {
  const AppConversationsQuery({
    required this.baseUrl,
    this.selectedRepository,
    this.sandboxId,
    this.titleContains,
    this.statusIn,
    this.limit,
  });
  final String baseUrl;
  final String? selectedRepository;
  final String? sandboxId;
  final String? titleContains;

  /// Server-side `status__in` filter — e.g. `['running', 'awaiting_input']`
  /// for the ActiveRunsScreen (PRD §7.5). Kept as raw strings (not the
  /// [AppConversationStatus] enum) because the server's vocabulary is
  /// the source of truth here — the enum is a UI-side rollup that
  /// merges `finished` and `stopped` into `idle`, which would change
  /// the meaning of an `in` filter.
  final List<String>? statusIn;
  final int? limit;

  @override
  bool operator ==(Object other) =>
      other is AppConversationsQuery &&
      other.baseUrl == baseUrl &&
      other.selectedRepository == selectedRepository &&
      other.sandboxId == sandboxId &&
      other.titleContains == titleContains &&
      _listEq(other.statusIn, statusIn) &&
      other.limit == limit;

  @override
  int get hashCode => Object.hash(
        baseUrl,
        selectedRepository,
        sandboxId,
        titleContains,
        statusIn == null ? null : Object.hashAll(statusIn!),
        limit,
      );

  static bool _listEq(List<String>? a, List<String>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Async family provider — ProjectDetailScreen watches
/// `appConversationsSearchProvider(AppConversationsQuery(...))` so
/// the list rebuilds whenever the filters change.
final appConversationsSearchProvider = FutureProvider.autoDispose
    .family<AppConversationsResult, AppConversationsQuery>((ref, q) async {
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final service = ref.watch(appConversationsServiceProvider);
  final repo = ref.watch(conversationsRepositoryProvider);
  final scope = ref.watch(cacheScopeProvider);

  Future<AppConversationsResult> fetch() => service.search(
        baseUrl: q.baseUrl,
        selectedRepository: q.selectedRepository,
        sandboxId: q.sandboxId,
        titleContains: q.titleContains,
        statusIn: q.statusIn,
        limit: q.limit,
        cancelToken: cancelToken,
      );

  // Cacheable when this is a plain list read (Home recent chats — `limit` only —
  // or a project's chat list — `selected_repository` only). A live title search,
  // a `status__in` filter (ActiveRunsScreen — live-only), or a `sandbox_id`
  // filter all bypass the cache: offline search is non-goal N4 and those
  // surfaces only make sense online.
  final cacheable = (q.titleContains?.trim().isEmpty ?? true) &&
      (q.statusIn == null || q.statusIn!.isEmpty) &&
      (q.sandboxId?.trim().isEmpty ?? true);

  // Read through the cache (T-C5): emit cached chats instantly, revalidate in
  // the background. Keyed by `(account_id, id)` and, for a project's list, by
  // `selected_repository`. `limit` caps the served Home recent-chats window.
  return repo.read(
    scope: scope,
    fetch: fetch,
    cacheable: cacheable,
    selectedRepository: q.selectedRepository,
    limit: q.limit,
    isOffline: ref.watch(connectivityControllerProvider).isOffline,
  );
});
