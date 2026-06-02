// Thin client for the `/api/v1/notify/settings*` + `/notify/keys/{id}` sync
// endpoints (GOCODE_NOTIFY_ENHANCEMENT PRD §3.3 / T-A1) — the app side of the
// two-way Notify settings sync.
//
// The server `notify_settings` store is the single source of truth (PRD §3.6).
// This service reads the merged blob, PUTs partial diffs (deep-merged
// server-side, same semantics as `agent_settings_diff`), manages per-repo
// overrides, and renames connected machines. Every request carries the active
// account's JWT via the [AuthInterceptor] on [authenticatedDioProvider]; the
// client never supplies a `user_id` (per-user isolation, PRD §0.4 — fail
// closed). Writes are PARTIAL: callers pass a small diff map, never the whole
// blob, so two editors touching different fields don't clobber each other.
//
// Result types mirror the `connect_agent_service.dart` sealed-result pattern so
// the controller (T-A2) can branch on Ok / Unauthorized / Error without
// catching exceptions.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'notify_settings.dart';

// --------------------------------------------------------------------------
// Result types
// --------------------------------------------------------------------------

sealed class NotifySettingsLoad {
  const NotifySettingsLoad();
}

class NotifySettingsLoadOk extends NotifySettingsLoad {
  const NotifySettingsLoadOk(this.result);
  final NotifySettingsResult result;
}

class NotifySettingsLoadUnauthorized extends NotifySettingsLoad {
  const NotifySettingsLoadUnauthorized();
}

class NotifySettingsLoadError extends NotifySettingsLoad {
  const NotifySettingsLoadError(this.message);
  final String message;
}

sealed class ProjectOverridesLoad {
  const ProjectOverridesLoad();
}

class ProjectOverridesLoadOk extends ProjectOverridesLoad {
  const ProjectOverridesLoadOk(this.overrides);
  final List<NotifyProjectOverride> overrides;
}

class ProjectOverridesLoadUnauthorized extends ProjectOverridesLoad {
  const ProjectOverridesLoadUnauthorized();
}

class ProjectOverridesLoadError extends ProjectOverridesLoad {
  const ProjectOverridesLoadError(this.message);
  final String message;
}

sealed class ProjectOverrideWrite {
  const ProjectOverrideWrite();
}

class ProjectOverrideWriteOk extends ProjectOverrideWrite {
  const ProjectOverrideWriteOk(this.override);
  final NotifyProjectOverride override;
}

class ProjectOverrideWriteUnauthorized extends ProjectOverrideWrite {
  const ProjectOverrideWriteUnauthorized();
}

class ProjectOverrideWriteError extends ProjectOverrideWrite {
  const ProjectOverrideWriteError(this.message);
  final String message;
}

sealed class ProjectOverrideDelete {
  const ProjectOverrideDelete();
}

class ProjectOverrideDeleteOk extends ProjectOverrideDelete {
  const ProjectOverrideDeleteOk();
}

class ProjectOverrideDeleteUnauthorized extends ProjectOverrideDelete {
  const ProjectOverrideDeleteUnauthorized();
}

class ProjectOverrideDeleteError extends ProjectOverrideDelete {
  const ProjectOverrideDeleteError(this.message);
  final String message;
}

sealed class RenameKeyResult {
  const RenameKeyResult();
}

class RenameKeyOk extends RenameKeyResult {
  const RenameKeyOk(this.key);
  final NotifyKey key;
}

class RenameKeyUnauthorized extends RenameKeyResult {
  const RenameKeyUnauthorized();
}

class RenameKeyNotFound extends RenameKeyResult {
  const RenameKeyNotFound();
}

class RenameKeyError extends RenameKeyResult {
  const RenameKeyError(this.message);
  final String message;
}

// --------------------------------------------------------------------------
// Service
// --------------------------------------------------------------------------

class NotifySettingsService {
  NotifySettingsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `GET /api/v1/notify/settings[?repo_key=&repo_label=]` — the user's merged
  /// settings (global ← per-repo override for [repoKey], if supplied). Passing
  /// [repoKey] upserts its [repoLabel] server-side so the app can list repos the
  /// CLI has touched (PRD §3.3).
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const NotifySettingsLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/notify/settings',
        queryParameters: <String, dynamic>{
          if (repoKey != null && repoKey.isNotEmpty) 'repo_key': repoKey,
          if (repoLabel != null && repoLabel.isNotEmpty) 'repo_label': repoLabel,
        },
        cancelToken: cancelToken,
        options: _readOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const NotifySettingsLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return NotifySettingsLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return NotifySettingsLoadOk(
        NotifySettingsResult.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const NotifySettingsLoadError('Request cancelled.');
      }
      return NotifySettingsLoadError(_humanize(e));
    } catch (e) {
      return NotifySettingsLoadError(e.toString());
    }
  }

  /// `PUT /api/v1/notify/settings` — patch the GLOBAL blob with a PARTIAL [diff]
  /// (deep-merged server-side). Returns the canonical merged result. [updatedBy]
  /// stamps the "last changed from" label (e.g. `'app'`); when null the server
  /// stamps the auth source.
  Future<NotifySettingsLoad> updateSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const NotifySettingsLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.put<dynamic>(
        '$normalized/api/v1/notify/settings',
        data: <String, dynamic>{
          'settings': diff,
          if (updatedBy.isNotEmpty) 'updated_by': updatedBy,
        },
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const NotifySettingsLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return NotifySettingsLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return NotifySettingsLoadOk(
        NotifySettingsResult.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const NotifySettingsLoadError('Request cancelled.');
      }
      return NotifySettingsLoadError(_humanize(e));
    } catch (e) {
      return NotifySettingsLoadError(e.toString());
    }
  }

  /// `GET /api/v1/notify/settings/projects` — list the user's per-repo
  /// overrides (PRD §3.3, app per-project UI).
  Future<ProjectOverridesLoad> listProjectOverrides({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectOverridesLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/notify/settings/projects',
        cancelToken: cancelToken,
        options: _readOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ProjectOverridesLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ProjectOverridesLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ProjectOverridesLoadOk(_parseOverrides(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectOverridesLoadError('Request cancelled.');
      }
      return ProjectOverridesLoadError(_humanize(e));
    } catch (e) {
      return ProjectOverridesLoadError(e.toString());
    }
  }

  /// `PUT /api/v1/notify/settings/projects/{repoKey}` — upsert a per-repo
  /// override with a PARTIAL [overrides] diff (PRD §3.3). [repoLabel] sets the
  /// friendly name shown in the per-project list.
  Future<ProjectOverrideWrite> putProjectOverride({
    required String baseUrl,
    required String repoKey,
    required Map<String, dynamic> overrides,
    String? repoLabel,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectOverrideWriteError('Server URL is not configured.');
    }
    if (repoKey.isEmpty) {
      return const ProjectOverrideWriteError('Missing repo key.');
    }
    try {
      final response = await _dio.put<dynamic>(
        '$normalized/api/v1/notify/settings/projects/$repoKey',
        data: <String, dynamic>{
          'overrides': overrides,
          if (repoLabel != null && repoLabel.isNotEmpty) 'repo_label': repoLabel,
          if (updatedBy.isNotEmpty) 'updated_by': updatedBy,
        },
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ProjectOverrideWriteUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ProjectOverrideWriteError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ProjectOverrideWriteOk(
        NotifyProjectOverride.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectOverrideWriteError('Request cancelled.');
      }
      return ProjectOverrideWriteError(_humanize(e));
    } catch (e) {
      return ProjectOverrideWriteError(e.toString());
    }
  }

  /// `DELETE /api/v1/notify/settings/projects/{repoKey}` — drop a per-repo
  /// override (revert to global). A 404 is treated as success: the desired
  /// end-state ("this repo has no override") holds whether or not a row existed.
  Future<ProjectOverrideDelete> deleteProjectOverride({
    required String baseUrl,
    required String repoKey,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectOverrideDeleteError('Server URL is not configured.');
    }
    if (repoKey.isEmpty) {
      return const ProjectOverrideDeleteError('Missing repo key.');
    }
    try {
      final response = await _dio.delete<dynamic>(
        '$normalized/api/v1/notify/settings/projects/$repoKey',
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ProjectOverrideDeleteUnauthorized();
      }
      if (code == 404) return const ProjectOverrideDeleteOk();
      if (code < 200 || code >= 300) {
        return ProjectOverrideDeleteError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ProjectOverrideDeleteOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectOverrideDeleteError('Request cancelled.');
      }
      return ProjectOverrideDeleteError(_humanize(e));
    } catch (e) {
      return ProjectOverrideDeleteError(e.toString());
    }
  }

  /// `PATCH /api/v1/notify/keys/{id}` — rename a connected machine's label
  /// (the "manage machines inline" setting, PRD §3.3). 404 if not owned by the
  /// caller (another user's key is invisible — no cross-user rename leak).
  Future<RenameKeyResult> renameKey({
    required String baseUrl,
    required String id,
    required String label,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const RenameKeyError('Server URL is not configured.');
    }
    if (id.isEmpty) {
      return const RenameKeyError('Missing key id.');
    }
    final trimmed = label.trim();
    if (trimmed.isEmpty) {
      return const RenameKeyError('Name cannot be empty.');
    }
    try {
      final response = await _dio.patch<dynamic>(
        '$normalized/api/v1/notify/keys/$id',
        data: <String, dynamic>{'label': trimmed},
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const RenameKeyUnauthorized();
      if (code == 404) return const RenameKeyNotFound();
      if (code < 200 || code >= 300) {
        return RenameKeyError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return RenameKeyOk(NotifyKey.fromJson(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const RenameKeyError('Request cancelled.');
      }
      return RenameKeyError(_humanize(e));
    } catch (e) {
      return RenameKeyError(e.toString());
    }
  }

  /// Accept either a bare JSON array or a `{ "projects": [...] }` envelope so a
  /// minor server-shape choice doesn't break the screen.
  static List<NotifyProjectOverride> _parseOverrides(Object? data) {
    final list = switch (data) {
      List<dynamic> l => l,
      Map<String, dynamic> m when m['projects'] is List => m['projects'] as List,
      _ => const <dynamic>[],
    };
    return [
      for (final item in list)
        if (item is Map) NotifyProjectOverride.fromJson(item),
    ];
  }

  static Options _readOptions() => Options(
        validateStatus: (_) => true,
        sendTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 15),
      );

  static Options _writeOptions() => Options(
        contentType: 'application/json',
        validateStatus: (_) => true,
        sendTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 15),
      );

  static String? _extractServerMessage(Object? data) {
    if (data is Map) {
      final detail = data['detail'] ?? data['message'] ?? data['error'];
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
    }
    return null;
  }

  static String _humanize(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'The server took too long to respond.',
      DioExceptionType.connectionError =>
        'Could not reach the server. Check your connection.',
      _ => _extractServerMessage(e.response?.data) ??
          'Network error: ${e.message ?? e.type.name}.',
    };
  }
}

final notifySettingsServiceProvider = Provider<NotifySettingsService>((ref) {
  return NotifySettingsService(dio: ref.watch(authenticatedDioProvider));
});
