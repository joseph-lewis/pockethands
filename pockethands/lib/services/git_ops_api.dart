// Typed client for the server-side git-ops API (PRD §11.7).
//
// The phone-side counterpart to `.pockethands-patches/v0/openhands/server/
// routes/git_ops.py`. It exposes one method per endpoint under `/api/v1/git`,
// driving the git-bar (`git_bar.dart`) and the review/merge sheet
// (`review_merge_sheet.dart`):
//
//   POST /api/v1/git/pull            — rebase-autostash pull
//   POST /api/v1/git/push            — fast-forward push (never --force)
//   GET  /api/v1/git/diff            — changed-files summary for the merge sheet
//   POST /api/v1/git/merge           — merge source→target (merge commit) + push
//   POST /api/v1/git/pull-request    — push source + open a GitHub/GitLab PR
//   GET  /api/v1/git/branches/search — read-only branch list for the picker
//
// Conventions mirror the existing thin clients (`RalphApi`,
// `AutopilotClassifierApi`): the caller passes `baseUrl` per call, the auth
// interceptor on the injected `Dio` attaches the active account's JWT, every
// `fromJson` tolerates unknown / missing keys, and a non-2xx response (the
// server's structured `{reason, detail}` body, PRD §11.7) is mapped to a typed
// [GitOpException] carrying a clear user message — never a leaked
// `DioException`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';

// ─── Tolerant JSON helpers ──────────────────────────────────────────
// Same defensive posture as `ralph_api.dart`: the server may add/omit fields
// without breaking the client.

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

String _strOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

int _intOr(Object? v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

bool _boolOr(Object? v, bool fallback) => v is bool ? v : fallback;

List<String> _stringList(Object? v) =>
    v is List ? v.whereType<String>().toList(growable: false) : const <String>[];

/// Dio usually hands back an already-decoded map, but if a body arrives as a raw
/// string (text/plain or a missing content-type) decode it here so a well-formed
/// JSON payload is still honoured. Unparseable → `null`.
Object? _decode(Object? data) {
  if (data is String) {
    if (data.isEmpty) return null;
    try {
      return jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
  return data;
}

// ─── Error ──────────────────────────────────────────────────────────

/// A git-op failure carrying the server's PRD §11.7 `{reason, detail}` contract
/// plus a [userMessage] the UI shows verbatim.
///
/// Every method on [GitOpsApi] throws this (and only this) on any failure —
/// a non-2xx `{reason, detail}` body, a transport error, or an unconfigured base
/// URL — so callers never have to catch a `DioException`.
@immutable
class GitOpException implements Exception {
  const GitOpException(
    this.statusCode,
    this.message, {
    this.reason,
  });

  /// HTTP status (`0` for a transport / unconfigured-URL failure).
  final int statusCode;

  /// The server's `detail`, or a humanized network message — the technical text.
  final String message;

  /// The server's machine `reason` token (e.g. `non_fast_forward`,
  /// `merge_conflict`, `protected_branch`), when present.
  final String? reason;

  /// A clear, user-facing message. Maps the known [reason] tokens (PRD §11.7) to
  /// a friendly sentence; otherwise falls back to the server's [message].
  String get userMessage => _reasonMessages[reason] ?? message;

  static const Map<String, String> _reasonMessages = <String, String>{
    // pull
    'pull_conflict': 'Pull hit a conflict — resolve it in chat, then try again.',
    'pull_failed': 'Could not pull the latest changes.',
    // push
    'non_fast_forward': 'The remote moved ahead — Pull first, then push.',
    'push_failed': 'Could not push your changes.',
    'protected_branch':
        'That branch is protected — pushing or merging into it directly is not allowed.',
    // merge
    'checkout_failed': 'Could not switch to the target branch.',
    'merge_conflict': 'Merge hit a conflict — resolve it in chat, then try again.',
    'merge_failed': 'Could not merge the branches.',
    // pull-request
    'unsupported_remote': 'This repository’s remote is not a supported host.',
    'pr_opener_unconfigured':
        'Opening pull requests is not set up on this server.',
    'pr_failed': 'Could not open the pull request.',
    // routing / validation
    'invalid_request': 'That request was missing or had an invalid value.',
    'not_a_repo': 'This conversation has no git repository yet.',
    'no_sandbox': 'No workspace was found for this conversation.',
  };

  @override
  String toString() => 'GitOpException($statusCode, $message'
      '${reason == null ? '' : ', reason: $reason'})';
}

// ─── Models ─────────────────────────────────────────────────────────

/// Result of `POST /api/v1/git/pull` (`{ok, detail}`).
@immutable
class GitPullResult {
  const GitPullResult({required this.detail});

  /// The first line of git's stdout (e.g. `"Already up to date."`).
  final String detail;

  factory GitPullResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitPullResult(detail: _strOr(m?['detail'], 'up to date'));
  }
}

/// Result of `POST /api/v1/git/push` (`{ok, branch, remote}`).
@immutable
class GitPushResult {
  const GitPushResult({required this.branch, required this.remote});

  final String branch;
  final String remote;

  factory GitPushResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitPushResult(
      branch: _strOr(m?['branch'], ''),
      remote: _strOr(m?['remote'], 'origin'),
    );
  }
}

/// One changed-file record in a [GitDiffSummary] (`git diff --numstat`).
@immutable
class GitFileDelta {
  const GitFileDelta({
    required this.path,
    this.added = 0,
    this.deleted = 0,
    this.binary = false,
  });

  final String path;
  final int added;
  final int deleted;
  final bool binary;

  factory GitFileDelta.fromJson(Object? raw) {
    final m = _map(raw);
    return GitFileDelta(
      path: _strOr(m?['path'], ''),
      added: _intOr(m?['added'], 0),
      deleted: _intOr(m?['deleted'], 0),
      binary: _boolOr(m?['binary'], false),
    );
  }
}

/// Result of `GET /api/v1/git/diff` — the changed-files summary for the merge
/// sheet (`{source_branch, target_branch, commit_count, insertions, deletions,
/// files}`).
@immutable
class GitDiffSummary {
  const GitDiffSummary({
    this.sourceBranch,
    this.targetBranch,
    this.commitCount = 0,
    this.insertions = 0,
    this.deletions = 0,
    this.files = const <GitFileDelta>[],
  });

  final String? sourceBranch;
  final String? targetBranch;
  final int commitCount;
  final int insertions;
  final int deletions;
  final List<GitFileDelta> files;

  int get fileCount => files.length;

  factory GitDiffSummary.fromJson(Object? raw) {
    final m = _map(raw);
    final rawFiles = m?['files'];
    final files = rawFiles is List
        ? rawFiles
            .map(GitFileDelta.fromJson)
            .toList(growable: false)
        : const <GitFileDelta>[];
    return GitDiffSummary(
      sourceBranch: _str(m?['source_branch']),
      targetBranch: _str(m?['target_branch']),
      commitCount: _intOr(m?['commit_count'], 0),
      insertions: _intOr(m?['insertions'], 0),
      deletions: _intOr(m?['deletions'], 0),
      files: files,
    );
  }
}

/// Result of `POST /api/v1/git/merge` (`{ok, source_branch, target_branch, sha,
/// remote}`).
@immutable
class GitMergeResult {
  const GitMergeResult({
    required this.sourceBranch,
    required this.targetBranch,
    this.sha,
    required this.remote,
  });

  final String sourceBranch;
  final String targetBranch;

  /// Short SHA of the merge commit, when the server resolved it.
  final String? sha;
  final String remote;

  factory GitMergeResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitMergeResult(
      sourceBranch: _strOr(m?['source_branch'], ''),
      targetBranch: _strOr(m?['target_branch'], ''),
      sha: _str(m?['sha']),
      remote: _strOr(m?['remote'], 'origin'),
    );
  }
}

/// Result of `POST /api/v1/git/pull-request` (`{ok, url, source_branch,
/// target_branch, provider}`).
@immutable
class GitPullRequestResult {
  const GitPullRequestResult({
    required this.url,
    required this.sourceBranch,
    required this.targetBranch,
    required this.provider,
  });

  /// The opened PR's URL.
  final String url;
  final String sourceBranch;
  final String targetBranch;

  /// `"github"` | `"gitlab"` | the bare host for a self-hosted instance.
  final String provider;

  factory GitPullRequestResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitPullRequestResult(
      url: _strOr(m?['url'], ''),
      sourceBranch: _strOr(m?['source_branch'], ''),
      targetBranch: _strOr(m?['target_branch'], ''),
      provider: _strOr(m?['provider'], ''),
    );
  }
}

// ─── Client ─────────────────────────────────────────────────────────

/// Typed client for the 6 `/api/v1/git/*` endpoints. Inject a `Dio` carrying the
/// auth interceptor (see [gitOpsApiProvider]).
class GitOpsApi {
  GitOpsApi({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String _base = '/api/v1/git';

  /// `POST /pull` — rebase-autostash pull of the conversation's branch (§11.2).
  Future<GitPullResult> pull({
    required String baseUrl,
    required String conversationId,
  }) async {
    final data = await _post('$_base/pull', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
    });
    return GitPullResult.fromJson(data);
  }

  /// `POST /push` — fast-forward push (never --force) of [branch], or the current
  /// branch when omitted (§11.3).
  Future<GitPushResult> push({
    required String baseUrl,
    required String conversationId,
    String? branch,
  }) async {
    final data = await _post('$_base/push', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
      'branch': ?branch,
    });
    return GitPushResult.fromJson(data);
  }

  /// `GET /diff` — changed-files summary for the merge sheet (§11.4). With both
  /// branches → the `target...source` summary; with neither → the working-tree
  /// diff against `HEAD`.
  Future<GitDiffSummary> diff({
    required String baseUrl,
    required String conversationId,
    String? sourceBranch,
    String? targetBranch,
  }) async {
    final data = await _get('$_base/diff', baseUrl, query: <String, dynamic>{
      'conversation_id': conversationId,
      'source_branch': ?sourceBranch,
      'target_branch': ?targetBranch,
    });
    return GitDiffSummary.fromJson(data);
  }

  /// `POST /merge` — merge [sourceBranch] → [targetBranch] (merge commit) and
  /// push the target (§11.4 "Merge & push").
  Future<GitMergeResult> merge({
    required String baseUrl,
    required String conversationId,
    required String sourceBranch,
    required String targetBranch,
  }) async {
    final data = await _post('$_base/merge', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
      'source_branch': sourceBranch,
      'target_branch': targetBranch,
    });
    return GitMergeResult.fromJson(data);
  }

  /// `POST /pull-request` — push [sourceBranch] and open a PR into
  /// [targetBranch] (§11.4 "Create PR"). Returns the PR URL.
  Future<GitPullRequestResult> pullRequest({
    required String baseUrl,
    required String conversationId,
    required String sourceBranch,
    required String targetBranch,
    String? title,
    String? body,
  }) async {
    final data =
        await _post('$_base/pull-request', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
      'source_branch': sourceBranch,
      'target_branch': targetBranch,
      'title': ?title,
      'body': ?body,
    });
    return GitPullRequestResult.fromJson(data);
  }

  /// `GET /branches/search` — read-only branch list for the picker (§11.5),
  /// optionally filtered by a case-insensitive substring [query].
  Future<List<String>> branchesSearch({
    required String baseUrl,
    required String conversationId,
    String? query,
  }) async {
    final data =
        await _get('$_base/branches/search', baseUrl, query: <String, dynamic>{
      'conversation_id': conversationId,
      'query': ?query,
    });
    return _stringList(_map(data)?['branches']);
  }

  // ── HTTP plumbing ───────────────────────────────────────────────────

  Future<Object?> _get(String path, String baseUrl,
      {Map<String, dynamic>? query}) async {
    final normalized = _normalize(baseUrl);
    try {
      final response = await _dio.get<dynamic>(
        '$normalized$path',
        queryParameters: query,
        options: _jsonOptions(),
      );
      return _unwrap(response);
    } on DioException catch (e) {
      throw GitOpException(0, _humanize(e));
    }
  }

  Future<Object?> _post(
      String path, String baseUrl, Map<String, dynamic> body) async {
    final normalized = _normalize(baseUrl);
    try {
      final response = await _dio.post<dynamic>(
        '$normalized$path',
        data: body,
        options: _jsonOptions(),
      );
      return _unwrap(response);
    } on DioException catch (e) {
      throw GitOpException(0, _humanize(e));
    }
  }

  static Options _jsonOptions() => Options(
        validateStatus: (_) => true,
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 30),
      );

  /// Returns the decoded body on 2xx, else throws a [GitOpException] carrying the
  /// server's `{reason, detail}` (PRD §11.7) when present.
  static Object? _unwrap(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    final data = _decode(response.data);
    if (code >= 200 && code < 300) return data;
    final body = _map(data);
    final reason = _str(body?['reason']);
    final detail = _str(body?['detail']) ?? _str(body?['message']);
    throw GitOpException(
      code,
      detail ?? _statusMessage(code),
      reason: reason,
    );
  }

  static String _statusMessage(int code) {
    switch (code) {
      case 0:
        return 'Could not reach the server.';
      case 401:
        return 'You are not signed in.';
      case 403:
        return 'You do not have permission for this git action.';
      case 404:
        return 'No workspace was found for this conversation.';
      case 409:
        return 'The git operation could not complete.';
      case 422:
        return 'That request was missing or had an invalid value.';
      case 503:
        return 'The git service is not available right now.';
      default:
        return 'Server replied with HTTP $code.';
    }
  }

  static String _normalize(String baseUrl) {
    final n = ApiClient.normalizeBaseUrl(baseUrl);
    if (n == null) {
      throw const GitOpException(0, 'Server URL is not configured.');
    }
    return n;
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

/// Riverpod-injectable singleton — built on [authenticatedDioProvider] so every
/// git request carries the active account's JWT (matches [ralphApiProvider]).
final gitOpsApiProvider = Provider<GitOpsApi>((ref) {
  return GitOpsApi(dio: ref.watch(authenticatedDioProvider));
});
