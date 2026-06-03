// Thin client for the `/api/v1/project-settings*` endpoints (GoCode Project
// Settings PRD §4.2 / T-A3) — the app side of the per-project settings store.
//
// The server `project_settings` store is the single source of truth (PRD §4.1).
// This service reads the effective (merged) blob for a repo, reads/PUTs the
// global defaults, and manages per-repo overrides. Every request carries the
// active account's JWT via the [AuthInterceptor] on [authenticatedDioProvider];
// the client never supplies a `user_id` (per-user isolation, PRD §A7 — fail
// closed). Writes are PARTIAL: callers pass a small diff map, never the whole
// blob, so two editors touching different fields don't clobber each other (the
// server deep-merges, same semantics as Notify / `agent_settings_diff`).
//
// Result types mirror the `notify_settings_service.dart` sealed-result pattern
// so the controller (next task) can branch on Ok / Unauthorized / Error without
// catching exceptions.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'project_settings_model.dart';

// --------------------------------------------------------------------------
// Result types
// --------------------------------------------------------------------------

sealed class EffectiveSettingsLoad {
  const EffectiveSettingsLoad();
}

class EffectiveSettingsLoadOk extends EffectiveSettingsLoad {
  const EffectiveSettingsLoadOk(this.result);
  final EffectiveProjectSettings result;
}

class EffectiveSettingsLoadUnauthorized extends EffectiveSettingsLoad {
  const EffectiveSettingsLoadUnauthorized();
}

class EffectiveSettingsLoadError extends EffectiveSettingsLoad {
  const EffectiveSettingsLoadError(this.message);
  final String message;
}

sealed class GlobalSettingsLoad {
  const GlobalSettingsLoad();
}

class GlobalSettingsLoadOk extends GlobalSettingsLoad {
  const GlobalSettingsLoadOk(this.result);
  final GlobalProjectSettings result;
}

class GlobalSettingsLoadUnauthorized extends GlobalSettingsLoad {
  const GlobalSettingsLoadUnauthorized();
}

class GlobalSettingsLoadError extends GlobalSettingsLoad {
  const GlobalSettingsLoadError(this.message);
  final String message;
}

sealed class ProjectSettingsOverridesLoad {
  const ProjectSettingsOverridesLoad();
}

class ProjectSettingsOverridesLoadOk extends ProjectSettingsOverridesLoad {
  const ProjectSettingsOverridesLoadOk(this.overrides);
  final List<ProjectSettingsOverride> overrides;
}

class ProjectSettingsOverridesLoadUnauthorized
    extends ProjectSettingsOverridesLoad {
  const ProjectSettingsOverridesLoadUnauthorized();
}

class ProjectSettingsOverridesLoadError extends ProjectSettingsOverridesLoad {
  const ProjectSettingsOverridesLoadError(this.message);
  final String message;
}

sealed class ProjectSettingsOverrideWrite {
  const ProjectSettingsOverrideWrite();
}

class ProjectSettingsOverrideWriteOk extends ProjectSettingsOverrideWrite {
  const ProjectSettingsOverrideWriteOk(this.override);
  final ProjectSettingsOverride override;
}

class ProjectSettingsOverrideWriteUnauthorized
    extends ProjectSettingsOverrideWrite {
  const ProjectSettingsOverrideWriteUnauthorized();
}

class ProjectSettingsOverrideWriteError extends ProjectSettingsOverrideWrite {
  const ProjectSettingsOverrideWriteError(this.message);
  final String message;
}

sealed class ProjectSettingsOverrideDelete {
  const ProjectSettingsOverrideDelete();
}

class ProjectSettingsOverrideDeleteOk extends ProjectSettingsOverrideDelete {
  const ProjectSettingsOverrideDeleteOk();
}

class ProjectSettingsOverrideDeleteUnauthorized
    extends ProjectSettingsOverrideDelete {
  const ProjectSettingsOverrideDeleteUnauthorized();
}

class ProjectSettingsOverrideDeleteError extends ProjectSettingsOverrideDelete {
  const ProjectSettingsOverrideDeleteError(this.message);
  final String message;
}

// --------------------------------------------------------------------------
// Service
// --------------------------------------------------------------------------

class ProjectSettingsService {
  ProjectSettingsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `GET /api/v1/project-settings[?repo_key=…]` — the effective (merged)
  /// settings for [repoKey] (global ← per-repo override), plus the dotted leaf
  /// paths overridden at the repo scope. With no [repoKey] this is the global
  /// effective blob (nothing overridden). A pure read — never creates rows.
  Future<EffectiveSettingsLoad> getEffectiveSettings({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const EffectiveSettingsLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/project-settings',
        queryParameters: <String, dynamic>{
          if (repoKey != null && repoKey.isNotEmpty) 'repo_key': repoKey,
        },
        cancelToken: cancelToken,
        options: _readOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const EffectiveSettingsLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return EffectiveSettingsLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return EffectiveSettingsLoadOk(
        EffectiveProjectSettings.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const EffectiveSettingsLoadError('Request cancelled.');
      }
      return EffectiveSettingsLoadError(_humanize(e));
    } catch (e) {
      return EffectiveSettingsLoadError(e.toString());
    }
  }

  /// `GET /api/v1/project-settings/global` — the caller's global defaults blob.
  Future<GlobalSettingsLoad> getGlobalSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GlobalSettingsLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/project-settings/global',
        cancelToken: cancelToken,
        options: _readOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GlobalSettingsLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GlobalSettingsLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GlobalSettingsLoadOk(
        GlobalProjectSettings.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GlobalSettingsLoadError('Request cancelled.');
      }
      return GlobalSettingsLoadError(_humanize(e));
    } catch (e) {
      return GlobalSettingsLoadError(e.toString());
    }
  }

  /// `PUT /api/v1/project-settings/global` — patch the GLOBAL blob with a
  /// PARTIAL [diff] (deep-merged server-side). Returns the canonical merged
  /// result. [updatedBy] stamps the "last changed from" label (e.g. `'app'`);
  /// when null the server stamps the auth source.
  Future<GlobalSettingsLoad> updateGlobalSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GlobalSettingsLoadError('Server URL is not configured.');
    }
    try {
      final response = await _dio.put<dynamic>(
        '$normalized/api/v1/project-settings/global',
        data: <String, dynamic>{
          'settings': diff,
          if (updatedBy.isNotEmpty) 'updated_by': updatedBy,
        },
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GlobalSettingsLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GlobalSettingsLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GlobalSettingsLoadOk(
        GlobalProjectSettings.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GlobalSettingsLoadError('Request cancelled.');
      }
      return GlobalSettingsLoadError(_humanize(e));
    } catch (e) {
      return GlobalSettingsLoadError(e.toString());
    }
  }

  /// `GET /api/v1/project-settings/projects` — list the user's per-repo
  /// overrides (PRD §4.2).
  Future<ProjectSettingsOverridesLoad> listProjectOverrides({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectSettingsOverridesLoadError(
        'Server URL is not configured.',
      );
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/project-settings/projects',
        cancelToken: cancelToken,
        options: _readOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ProjectSettingsOverridesLoadUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ProjectSettingsOverridesLoadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ProjectSettingsOverridesLoadOk(_parseOverrides(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectSettingsOverridesLoadError('Request cancelled.');
      }
      return ProjectSettingsOverridesLoadError(_humanize(e));
    } catch (e) {
      return ProjectSettingsOverridesLoadError(e.toString());
    }
  }

  /// `PUT /api/v1/project-settings/projects/{repoKey}` — upsert a per-repo
  /// override with a PARTIAL [overrides] diff (PRD §4.2). [repoLabel] sets the
  /// friendly name shown in the per-project list.
  Future<ProjectSettingsOverrideWrite> putProjectOverride({
    required String baseUrl,
    required String repoKey,
    required Map<String, dynamic> overrides,
    String? repoLabel,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectSettingsOverrideWriteError(
        'Server URL is not configured.',
      );
    }
    if (repoKey.isEmpty) {
      return const ProjectSettingsOverrideWriteError('Missing repo key.');
    }
    try {
      final response = await _dio.put<dynamic>(
        '$normalized/api/v1/project-settings/projects/$repoKey',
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
        return const ProjectSettingsOverrideWriteUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ProjectSettingsOverrideWriteError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ProjectSettingsOverrideWriteOk(
        ProjectSettingsOverride.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectSettingsOverrideWriteError('Request cancelled.');
      }
      return ProjectSettingsOverrideWriteError(_humanize(e));
    } catch (e) {
      return ProjectSettingsOverrideWriteError(e.toString());
    }
  }

  /// `DELETE /api/v1/project-settings/projects/{repoKey}` — drop a per-repo
  /// override (revert to global). A 404 is treated as success: the desired
  /// end-state ("this repo has no override") holds whether or not a row existed.
  Future<ProjectSettingsOverrideDelete> deleteProjectOverride({
    required String baseUrl,
    required String repoKey,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ProjectSettingsOverrideDeleteError(
        'Server URL is not configured.',
      );
    }
    if (repoKey.isEmpty) {
      return const ProjectSettingsOverrideDeleteError('Missing repo key.');
    }
    try {
      final response = await _dio.delete<dynamic>(
        '$normalized/api/v1/project-settings/projects/$repoKey',
        cancelToken: cancelToken,
        options: _writeOptions(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ProjectSettingsOverrideDeleteUnauthorized();
      }
      if (code == 404) return const ProjectSettingsOverrideDeleteOk();
      if (code < 200 || code >= 300) {
        return ProjectSettingsOverrideDeleteError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ProjectSettingsOverrideDeleteOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ProjectSettingsOverrideDeleteError('Request cancelled.');
      }
      return ProjectSettingsOverrideDeleteError(_humanize(e));
    } catch (e) {
      return ProjectSettingsOverrideDeleteError(e.toString());
    }
  }

  /// Accept either a bare JSON array or a `{ "projects": [...] }` envelope so a
  /// minor server-shape choice doesn't break the screen.
  static List<ProjectSettingsOverride> _parseOverrides(Object? data) {
    final list = switch (data) {
      List<dynamic> l => l,
      Map<String, dynamic> m when m['projects'] is List => m['projects'] as List,
      _ => const <dynamic>[],
    };
    return [
      for (final item in list)
        if (item is Map) ProjectSettingsOverride.fromJson(item),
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

final projectSettingsServiceProvider = Provider<ProjectSettingsService>((ref) {
  return ProjectSettingsService(dio: ref.watch(authenticatedDioProvider));
});
