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
import 'app_conversation.dart';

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
  Future<AppConversationsResult> search({
    required String baseUrl,
    String? selectedRepository,
    String? sandboxId,
    String? titleContains,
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
    this.limit,
  });
  final String baseUrl;
  final String? selectedRepository;
  final String? sandboxId;
  final String? titleContains;
  final int? limit;

  @override
  bool operator ==(Object other) =>
      other is AppConversationsQuery &&
      other.baseUrl == baseUrl &&
      other.selectedRepository == selectedRepository &&
      other.sandboxId == sandboxId &&
      other.titleContains == titleContains &&
      other.limit == limit;

  @override
  int get hashCode => Object.hash(
        baseUrl,
        selectedRepository,
        sandboxId,
        titleContains,
        limit,
      );
}

/// Async family provider — ProjectDetailScreen watches
/// `appConversationsSearchProvider(AppConversationsQuery(...))` so
/// the list rebuilds whenever the filters change.
final appConversationsSearchProvider = FutureProvider.autoDispose
    .family<AppConversationsResult, AppConversationsQuery>((ref, q) async {
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final service = ref.watch(appConversationsServiceProvider);
  return service.search(
    baseUrl: q.baseUrl,
    selectedRepository: q.selectedRepository,
    sandboxId: q.sandboxId,
    titleContains: q.titleContains,
    limit: q.limit,
    cancelToken: cancelToken,
  );
});
