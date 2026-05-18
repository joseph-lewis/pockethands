// Thin client for listing the sandbox file-system tree of an active
// conversation (PRD §7.4 + §7.8 — "@ autocomplete" tracker line).
//
// The OpenHands server exposes both a file read AND a directory
// listing via the same path: `GET /api/v1/conversation/{id}/file?file_path=<dir>`
// (PRD §7.4: "fetches via /conversation/{id}/file?file_path=<dir>
// listing endpoint"). When `file_path` resolves to a directory the
// server returns a list of child entries; when it resolves to a file
// the server returns the file's content. This service handles only
// the directory-listing half (the file-read half is reserved for a
// future "open file inline" tracker line, if/when we add one).
//
// PRD §7.8 calls for paginated fetch:
//   "Paginated fetch: request 50 entries at a time from the sandbox
//    FS listing endpoint, lazy-load on scroll."
// We honor that by sending `limit` + `offset` query params. Servers
// that ignore them simply return the whole directory in one batch —
// the autocomplete controller still works because it caches by
// directory path and the "load more" affordance is hidden once
// `hasMore` is false (which a server-side single-shot response
// trivially satisfies).
//
// Response shape:
//   The OpenHands codebase has evolved its FS-listing shape across
//   versions (bare list of names, `{entries: [...]}`, `{files: [...]}`,
//   `{items: [...]}`, each entry either a bare string or a
//   `{name, path, type}` map). We decode all of these tolerantly so
//   a small server-side drift doesn't break the autocomplete.
//
// Deliberate scope cuts (NOT in this iter — explicit per the tracker
// line):
//   - Read-a-file (`file_path` resolves to a file). The autocomplete
//     only needs directory listings.
//   - Search-by-name across the whole tree. PRD §7.8 says "fuzzy
//     filter happens locally over already-fetched entries" — the
//     server gives us a directory at a time and we filter
//     in-memory.
//   - Recursive listing. We descend on user click (tapping a folder
//     in the overlay), not eagerly.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

/// One row in a directory listing. `path` is the full sandbox path
/// (what we insert into the composer as a chip on selection); `name`
/// is the leaf name shown in the overlay row; `isDirectory`
/// distinguishes folders (tapping → descend) from files (tapping →
/// insert chip).
@immutable
class SandboxFsEntry {
  const SandboxFsEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
  });

  final String name;
  final String path;
  final bool isDirectory;

  @override
  bool operator ==(Object other) =>
      other is SandboxFsEntry &&
      other.name == name &&
      other.path == path &&
      other.isDirectory == isDirectory;

  @override
  int get hashCode => Object.hash(name, path, isDirectory);

  @override
  String toString() =>
      'SandboxFsEntry($path${isDirectory ? '/' : ''})';
}

/// Typed result of a [SandboxFsService.list] call. Mirrors the
/// pattern used by the other services in this codebase
/// (`EventsResult`, `FileUploadResult`, etc.).
sealed class SandboxFsListResult {
  const SandboxFsListResult();
}

/// Success — [entries] is the (possibly partial) directory listing
/// and [hasMore] is true when the server signalled (or implied) that
/// there are more entries beyond what we just received. We surface
/// this so the autocomplete overlay can render a "Load more" affordance.
class SandboxFsListOk extends SandboxFsListResult {
  const SandboxFsListOk({required this.entries, required this.hasMore});
  final List<SandboxFsEntry> entries;
  final bool hasMore;
}

class SandboxFsListUnauthorized extends SandboxFsListResult {
  const SandboxFsListUnauthorized();
}

/// 404 — directory doesn't exist (yet). Surfaced distinctly so the
/// overlay can show a friendly empty state rather than a generic
/// "server error".
class SandboxFsListNotFound extends SandboxFsListResult {
  const SandboxFsListNotFound(this.message);
  final String message;
}

class SandboxFsListError extends SandboxFsListResult {
  const SandboxFsListError(this.message);
  final String message;
}

class SandboxFsService {
  SandboxFsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// List the sandbox directory at [directory] for conversation
  /// [conversationId]. Pass [limit] (page size) and [offset]
  /// (skip-count) to drive PRD §7.8's "50 entries at a time, lazy-
  /// load on scroll" behaviour.
  ///
  /// [directory] is a sandbox-absolute path; use `''` or `'/'` for the
  /// workspace root. The agent's repo lives under
  /// `/workspace/project/<repo>` (PRD §2) so a typical first call
  /// passes `/workspace/project` or — when the repo is unknown —
  /// the empty string to let the server decide what root means.
  Future<SandboxFsListResult> list({
    required String baseUrl,
    required String conversationId,
    required String directory,
    int limit = 50,
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SandboxFsListError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const SandboxFsListError('Conversation id is empty.');
    }
    final url = '$normalized/api/v1/conversation/$id/file';
    final params = <String, dynamic>{
      'file_path': directory,
      'limit': limit,
      'offset': offset,
    };
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: params,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const SandboxFsListUnauthorized();
      }
      if (code == 404) {
        return SandboxFsListNotFound(
          _extractServerMessage(response.data) ??
              'Directory not found in the sandbox.',
        );
      }
      if (code < 200 || code >= 300) {
        return SandboxFsListError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final entries = _decodeEntries(response.data, parent: directory);
      final hasMore = _decodeHasMore(response.data, entries.length, limit);
      return SandboxFsListOk(entries: entries, hasMore: hasMore);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SandboxFsListError('Request cancelled.');
      }
      return SandboxFsListError(_humanize(e));
    } catch (e) {
      return SandboxFsListError(e.toString());
    }
  }

  /// Try to extract a list of [SandboxFsEntry] from the variety of
  /// shapes the OpenHands server may emit. See the file-header
  /// comment for the catalog. We err on the side of accepting more
  /// shapes — if a row can be promoted to an entry we keep it.
  ///
  /// [parent] is used to synthesize a full path when an entry row
  /// only carries a leaf name (some legacy server responses do
  /// this). The synthesized path is `<parent>/<name>` with parent's
  /// trailing slash normalized.
  @visibleForTesting
  static List<SandboxFsEntry> decodeEntries(
    Object? data, {
    required String parent,
  }) =>
      _decodeEntries(data, parent: parent);

  static List<SandboxFsEntry> _decodeEntries(
    Object? data, {
    required String parent,
  }) {
    final rows = _extractRows(data);
    if (rows == null) return const <SandboxFsEntry>[];
    final out = <SandboxFsEntry>[];
    for (final row in rows) {
      final e = _decodeOne(row, parent: parent);
      if (e != null) out.add(e);
    }
    return List<SandboxFsEntry>.unmodifiable(out);
  }

  /// Pull out the list-of-rows from any of:
  ///   - a bare JSON array
  ///   - `{entries: [...]}`, `{files: [...]}`, `{items: [...]}`,
  ///     `{children: [...]}`, `{results: [...]}`
  /// Returns null when none of those shapes are detected.
  static List? _extractRows(Object? data) {
    if (data is List) return data;
    if (data is Map) {
      for (final key in const [
        'entries',
        'files',
        'items',
        'children',
        'results',
      ]) {
        final v = data[key];
        if (v is List) return v;
      }
    }
    return null;
  }

  /// Promote a single row to an entry. Accepts:
  ///   - a bare string (the leaf name OR a full path; synthesise the
  ///     other from [parent]). Strings ending in `/` are treated as
  ///     directories.
  ///   - a map with any of `name`/`filename`/`leaf` + optional
  ///     `path` + optional `type`/`kind`/`is_directory`.
  ///
  /// Returns null when neither a `name` nor a `path` could be derived.
  static SandboxFsEntry? _decodeOne(
    Object? row, {
    required String parent,
  }) {
    if (row is String) {
      final raw = row.trim();
      if (raw.isEmpty) return null;
      final isDir = raw.endsWith('/');
      final clean = isDir ? raw.substring(0, raw.length - 1) : raw;
      // Treat the value as a leaf when it doesn't already contain a
      // path separator — otherwise honour it verbatim as a full
      // sandbox path.
      final hasSep = clean.contains('/');
      final name = hasSep ? clean.split('/').last : clean;
      final path = hasSep ? clean : _joinPath(parent, clean);
      return SandboxFsEntry(name: name, path: path, isDirectory: isDir);
    }
    if (row is! Map) return null;
    final name = _stringOrNull(
      row['name'] ?? row['filename'] ?? row['leaf'] ?? row['basename'],
    );
    final pathRaw =
        _stringOrNull(row['path'] ?? row['file_path'] ?? row['full_path']);
    if (name == null && pathRaw == null) return null;
    final isDir = _decodeIsDir(row);
    final leaf = name ?? pathRaw!.split('/').last;
    final path = pathRaw ?? _joinPath(parent, leaf);
    return SandboxFsEntry(name: leaf, path: path, isDirectory: isDir);
  }

  static bool _decodeIsDir(Map row) {
    final type = row['type'] ?? row['kind'];
    if (type is String) {
      final t = type.toLowerCase();
      if (t == 'directory' || t == 'dir' || t == 'folder') return true;
      if (t == 'file' || t == 'regular') return false;
    }
    final flag = row['is_directory'] ?? row['isDirectory'];
    if (flag is bool) return flag;
    return false;
  }

  static String _joinPath(String parent, String leaf) {
    final p = parent.trim();
    if (p.isEmpty || p == '/') return '/$leaf';
    if (p.endsWith('/')) return '$p$leaf';
    return '$p/$leaf';
  }

  static String? _stringOrNull(Object? v) {
    if (v is String && v.trim().isNotEmpty) return v.trim();
    return null;
  }

  /// Decode the server's "more pages available" hint. Accepts an
  /// explicit boolean (`has_more`, `hasMore`), a paging envelope
  /// (`page`/`limit`/`total`), or a pragmatic fallback: when the
  /// server returned exactly [limit] entries we assume there COULD
  /// be more and keep paging on demand (we'll discover the end by
  /// receiving a short page next time).
  static bool _decodeHasMore(Object? data, int returned, int limit) {
    if (data is Map) {
      for (final key in const ['has_more', 'hasMore']) {
        final v = data[key];
        if (v is bool) return v;
      }
      final total = data['total'];
      final offset = data['offset'];
      if (total is num && offset is num) {
        return (offset + returned) < total;
      }
    }
    // Pragmatic fallback: a full page implies "maybe more". An
    // under-full page is the canonical end-of-list signal.
    return returned >= limit;
  }

  static String? _extractServerMessage(Object? body) {
    if (body is Map) {
      for (final key in const ['detail', 'message', 'error']) {
        final v = body[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    if (body is String && body.trim().isNotEmpty) return body.trim();
    return null;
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
/// active account's JWT (PRD §3.6 user isolation).
final sandboxFsServiceProvider = Provider<SandboxFsService>((ref) {
  return SandboxFsService(dio: ref.watch(authenticatedDioProvider));
});
