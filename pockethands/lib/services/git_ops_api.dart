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
    // local-first new project (PRD §2.6)
    'init_failed': 'Could not set up a local git repo for this project.',
    // create-remote (PRD §2.6 — auto-create remote + push)
    'empty_project':
        'There’s nothing to push yet — create some files first.',
    'remote_exists': 'This project already has a remote.',
    'repo_creator_unconfigured':
        'Creating repositories is not set up on this server.',
    'create_remote_failed': 'Could not create the repository.',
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

/// Result of `POST /api/v1/git/local-init` (`{ok, initialized, branch,
/// has_remote}`) — the local-first new-project flow (PRD §2.6 / deliverable 6).
@immutable
class GitLocalInitResult {
  const GitLocalInitResult({
    required this.initialized,
    required this.branch,
    this.hasRemote = false,
  });

  /// True only when THIS call created the repo (`git init`); false when the
  /// sandbox already had a git work tree (idempotent no-op).
  final bool initialized;

  /// The repo's current branch (the initial branch on a fresh init).
  final String branch;

  /// Whether the repo already has a git remote. The GitBar keeps Pull hidden
  /// until this is true (a remote is created on first Push — later deliverables).
  final bool hasRemote;

  factory GitLocalInitResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitLocalInitResult(
      initialized: _boolOr(m?['initialized'], false),
      branch: _strOr(m?['branch'], 'main'),
      hasRemote: _boolOr(m?['has_remote'], false),
    );
  }
}

/// Result of `GET /api/v1/git/local-status` (`{ok, is_repo, has_files,
/// has_remote, branch}`) — the read-only working-tree probe that gates the
/// local-first GitBar (PRD §2.6): **Push** stays hidden until [hasFiles],
/// **Pull** until [hasRemote].
@immutable
class GitLocalStatus {
  const GitLocalStatus({
    this.isRepo = false,
    this.hasFiles = false,
    this.hasRemote = false,
    this.branch = '',
  });

  /// Whether the conversation sandbox is a git work tree yet — `false` before
  /// `local-init` runs or while the sandbox is still warming.
  final bool isRepo;

  /// Whether the work tree holds at least one real file (tracked OR untracked).
  /// The GitBar keeps **Push** HIDDEN while this is `false` and shows it once
  /// `true` (PRD §2.6 — never push an empty project).
  final bool hasFiles;

  /// Whether a git remote is configured. **Pull** stays hidden until `true`.
  final bool hasRemote;

  /// The repo's current branch (best-effort; may be empty before first commit).
  final String branch;

  factory GitLocalStatus.fromJson(Object? raw) {
    final m = _map(raw);
    return GitLocalStatus(
      isRepo: _boolOr(m?['is_repo'], false),
      hasFiles: _boolOr(m?['has_files'], false),
      hasRemote: _boolOr(m?['has_remote'], false),
      branch: _strOr(m?['branch'], ''),
    );
  }
}

/// Result of `POST /api/v1/git/create-remote` (`{ok, provider, repo_full_name,
/// clone_url, remote, branch}`) — the local-first auto-create-remote + push flow
/// (PRD §2.6 / deliverable 6). The GitBar uses this to confirm the push and to
/// refresh the chat's repo identity so it shows as a normal remote repo.
@immutable
class GitCreateRemoteResult {
  const GitCreateRemoteResult({
    required this.provider,
    required this.repoFullName,
    required this.cloneUrl,
    required this.branch,
    this.remote = 'origin',
  });

  /// `"github"` | `"gitlab"` — the provider the repo was created under.
  final String provider;

  /// The new repo's `owner/repo` path.
  final String repoFullName;

  /// The clone URL `origin` was set to.
  final String cloneUrl;

  /// The branch that was pushed (the project's initial/default branch).
  final String branch;

  /// The git remote name the URL was added under (always `origin`).
  final String remote;

  factory GitCreateRemoteResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitCreateRemoteResult(
      provider: _strOr(m?['provider'], ''),
      repoFullName: _strOr(m?['repo_full_name'], ''),
      cloneUrl: _strOr(m?['clone_url'], ''),
      branch: _strOr(m?['branch'], ''),
      remote: _strOr(m?['remote'], 'origin'),
    );
  }
}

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

// ─── Conflict models (PRD §4 / §6 / §7) ─────────────────────────────

/// DateTime parse that tolerates a null / non-string / unparseable value.
DateTime? _dateTime(Object? v) =>
    v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

/// The four lifecycle states of a [GitConflictRecord] (PRD §4/§6).
///
/// `open` — both actions offered; `resolving` — AI-Solve in flight (spinner,
/// AI-Solve disabled); `resolved` — pushed, banner clears; `acknowledged` —
/// the user opted to resolve manually, banner clears. Mirrors the server's
/// `conversation_conflict.status` (`conflict_routes.py`).
enum GitConflictStatus {
  open,
  resolving,
  resolved,
  acknowledged,
  unknown;

  /// Maps the server's status token to this enum; unknown tokens → [unknown]
  /// (treated as cleared by the banner, so a future server status never
  /// renders a half-broken card).
  static GitConflictStatus parse(Object? v) {
    switch (v) {
      case 'open':
        return GitConflictStatus.open;
      case 'resolving':
        return GitConflictStatus.resolving;
      case 'resolved':
        return GitConflictStatus.resolved;
      case 'acknowledged':
        return GitConflictStatus.acknowledged;
      default:
        return GitConflictStatus.unknown;
    }
  }
}

/// The persisted `conversation_conflict` record (PRD §4) as the banner consumes
/// it — returned by `GET /conflict` (unwrapped from the `{conflict}` envelope)
/// and by `POST /conflict/acknowledge`.
@immutable
class GitConflictRecord {
  const GitConflictRecord({
    required this.conversationId,
    required this.status,
    this.repoKey,
    this.branch,
    this.remote,
    this.conflictingFiles = const <String>[],
    this.createdAt,
    this.updatedAt,
  });

  final String conversationId;
  final GitConflictStatus status;
  final String? repoKey;
  final String? branch;
  final String? remote;
  final List<String> conflictingFiles;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  int get fileCount => conflictingFiles.length;

  factory GitConflictRecord.fromJson(Object? raw) {
    final m = _map(raw);
    return GitConflictRecord(
      conversationId: _strOr(m?['conversation_id'], ''),
      status: GitConflictStatus.parse(m?['status']),
      repoKey: _str(m?['repo_key']),
      branch: _str(m?['branch']),
      remote: _str(m?['remote']),
      conflictingFiles: _stringList(m?['conflicting_files']),
      createdAt: _dateTime(m?['created_at']),
      updatedAt: _dateTime(m?['updated_at']),
    );
  }
}

/// Result of `POST /ai-resolve-conflict` (PRD §5.2 / §7) — mirrors the server's
/// `AiResolveResponse`. `outcome` is `resolved` (merged + pushed), `resolving`
/// (the AI asked a question; the merge is left in progress, awaiting the user in
/// chat), or `open` (aborted/failed — tree restored, nothing pushed).
@immutable
class GitAiResolveResult {
  const GitAiResolveResult({
    required this.outcome,
    this.pushed = false,
    this.aborted = false,
    this.branch = '',
    this.remote = 'origin',
    this.marker,
    this.detail = '',
    this.conflictingFiles = const <String>[],
  });

  final String outcome;
  final bool pushed;
  final bool aborted;
  final String branch;
  final String remote;
  final String? marker;
  final String detail;
  final List<String> conflictingFiles;

  factory GitAiResolveResult.fromJson(Object? raw) {
    final m = _map(raw);
    return GitAiResolveResult(
      outcome: _strOr(m?['outcome'], 'open'),
      pushed: _boolOr(m?['pushed'], false),
      aborted: _boolOr(m?['aborted'], false),
      branch: _strOr(m?['branch'], ''),
      remote: _strOr(m?['remote'], 'origin'),
      marker: _str(m?['marker']),
      detail: _strOr(m?['detail'], ''),
      conflictingFiles: _stringList(m?['conflicting_files']),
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

  /// `POST /local-init` — ensure a local git repo exists in the conversation's
  /// sandbox for the local-first new-project flow (PRD §2.6 / deliverable 6).
  /// Idempotent server-side: a chat whose sandbox is already a git work tree is
  /// left untouched. Returns whether it initialised the repo, the branch, and
  /// whether a remote exists yet (drives Pull visibility).
  Future<GitLocalInitResult> localInit({
    required String baseUrl,
    required String conversationId,
  }) async {
    final data = await _post('$_base/local-init', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
    });
    return GitLocalInitResult.fromJson(data);
  }

  /// `GET /local-status` — read-only working-tree probe for the local-first
  /// GitBar (PRD §2.6). Reports whether the sandbox is a repo yet, whether it
  /// holds any files (gates Push visibility), and whether it has a remote (gates
  /// Pull visibility).
  Future<GitLocalStatus> localStatus({
    required String baseUrl,
    required String conversationId,
  }) async {
    final data =
        await _get('$_base/local-status', baseUrl, query: <String, dynamic>{
      'conversation_id': conversationId,
    });
    return GitLocalStatus.fromJson(data);
  }

  /// `POST /create-remote` — create a remote repo for a no-remote local-first
  /// project and push it (PRD §2.6 / deliverable 6). [name] is the validated
  /// repo slug the user confirmed in the name dialog; [provider] is the resolved
  /// `github`/`gitlab` kind. The server holds the user's provider OAuth token and
  /// rejects an empty project. Returns the new repo identity so the client can
  /// refresh the GitBar to a normal remote repo.
  Future<GitCreateRemoteResult> createRemote({
    required String baseUrl,
    required String conversationId,
    required String name,
    required String provider,
  }) async {
    final data =
        await _post('$_base/create-remote', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
      'name': name,
      'provider': provider,
    });
    return GitCreateRemoteResult.fromJson(data);
  }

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

  // ── Conflict surface (PRD §6/§7 — pull-before-push + AI-Solve) ──────

  /// `GET /conflict` — the live (non-acknowledged) conflict record for the
  /// conversation, or `null` when there is none (PRD §7). The banner mounts only
  /// when this returns a record with an `open`/`resolving`/`resolved` status.
  Future<GitConflictRecord?> getConflict({
    required String baseUrl,
    required String conversationId,
  }) async {
    final data = await _get('$_base/conflict', baseUrl, query: <String, dynamic>{
      'conversation_id': conversationId,
    });
    final conflict = _map(data)?['conflict'];
    return conflict == null ? null : GitConflictRecord.fromJson(conflict);
  }

  /// `POST /conflict/acknowledge` — mark the conflict `acknowledged` so the user
  /// resolves it manually; the banner clears (PRD §6). Returns the updated record.
  Future<GitConflictRecord> acknowledgeConflict({
    required String baseUrl,
    required String conversationId,
  }) async {
    final data =
        await _post('$_base/conflict/acknowledge', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
    });
    return GitConflictRecord.fromJson(data);
  }

  /// `POST /ai-resolve-conflict` — run the §5.2 AI-Solve flow: re-create the
  /// merge, drive the conversation's AI to resolve with no code loss, push on a
  /// confident resolution (never force), abort on any failure/timeout (PRD §7).
  Future<GitAiResolveResult> aiResolveConflict({
    required String baseUrl,
    required String conversationId,
    required String branch,
    String? remote,
  }) async {
    final data =
        await _post('$_base/ai-resolve-conflict', baseUrl, <String, dynamic>{
      'conversation_id': conversationId,
      'branch': branch,
      'remote': ?remote,
    });
    return GitAiResolveResult.fromJson(data);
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
