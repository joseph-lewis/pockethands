// GitConnectionsService — the Flutter client for the caller's *auto-deploy*
// connections (Git-Push Auto-Deploy PRD §4 "App UX" / T-G8). It is what backs the
// "Auto-deploy on push…" surface: instead of trusting a session flag, the client
// hydrates "is this repo connected for auto-deploy, and what's its last push
// deploy status?" from the server's owner-scoped connection list.
//
// The wire shapes parsed here come straight from the live server overlay (no
// guessing):
//   * GitLab connections:  GET  /api/v1/web/git/gitlab/connections
//                          -> {"connections": [ GitConnection.to_public(), … ]}
//     (`gitlab_connect.py`); GitHub connections live under the symmetric
//     /api/v1/web/git/github/connections path.
//   * Each record is the camelCase `GitConnection.to_public()` shape
//     (`git_connection.py`): connectionId, provider, repoFullName, repoId, branch,
//     siteSlug, installationId, gitlabProjectHookId, autoDeployEnabled,
//     createdAt, lastEventAt (epoch SECONDS as floats), lastDeployedCommit,
//     lastDeployStatus. NO secret is ever returned.
//   * GitLab project picker: GET /api/v1/web/git/gitlab/projects
//                            -> {"projects": [{repoId, repoFullName, defaultBranch}]}
//   * GitHub install URL:    GET /api/v1/web/git/github/install-url
//                            -> {"installUrl": "https://github.com/apps/…", "state": …}
//
// Like `WebSitesService`, the *read* path (`listConnections`) degrades EVERY
// failure mode (auth/network/parse/non-2xx) to an EMPTY list rather than throwing
// — a broken probe must read as "not connected → offer Connect", never a false
// "connected". The *mutating* calls (connect/toggle/disconnect) surface failure to
// the UI so it can show an error/reconnect state (PRD §4.1).

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';

/// The provider keys an auto-deploy connection can carry (PRD §3.1).
const Set<String> kGitConnectionProviders = {'github', 'gitlab'};

/// Last-deploy statuses that mean "a push-triggered deploy is in flight" (PRD
/// §4 "a spinner/last-status line while a push-triggered deploy is running").
const Set<String> kGitDeployBuildingStatuses = {
  'running',
  'building',
  'deploying',
  'queued',
  'in_progress',
  'pending',
};

/// Last-deploy statuses that mean the most recent push deploy failed (PRD §4.1
/// "Webhook verification failing repeatedly → Reconnect needed").
const Set<String> kGitDeployErrorStatuses = {
  'error',
  'failed',
  'failure',
};

/// One auto-deploy connection owned by the caller, as returned by the
/// `…/connections` routes (the server `GitConnection.to_public()` shape). The
/// per-connection webhook secret is NEVER part of this — only its server-side
/// hash exists, and that is never returned to any client.
@immutable
class GitConnection {
  const GitConnection({
    required this.connectionId,
    required this.provider,
    required this.repoFullName,
    required this.repoId,
    required this.branch,
    required this.siteSlug,
    required this.autoDeployEnabled,
    this.installationId,
    this.gitlabProjectHookId,
    this.createdAt,
    this.lastEventAt,
    this.lastDeployedCommit,
    this.lastDeployStatus,
  });

  /// Stable per-connection id (the path segment for toggle/disconnect).
  final String connectionId;

  /// `github` | `gitlab` — which provider hook backs this connection.
  final String provider;

  /// The source repo identity in `owner/name` form (the repo→connection join key).
  final String repoFullName;

  /// The provider numeric repo id (stable across renames).
  final String repoId;

  /// The branch a push to which redeploys (PRD §3.1).
  final String branch;

  /// The owned site this connection redeploys (FK to `WebSiteRecord.slug`).
  final String siteSlug;

  /// Whether pushes currently auto-deploy — the user can pause without
  /// disconnecting (PRD §3.1 `auto_deploy_enabled`).
  final bool autoDeployEnabled;

  /// GitHub App installation id (GitHub connections only; null for GitLab).
  final String? installationId;

  /// GitLab project hook id (GitLab connections only; null for GitHub).
  final String? gitlabProjectHookId;

  /// When the connection was created (epoch-seconds float on the wire).
  final DateTime? createdAt;

  /// When the last inbound push event was seen (epoch-seconds float).
  final DateTime? lastEventAt;

  /// The last commit SHA an auto-deploy ran for (nullable until first push).
  final String? lastDeployedCommit;

  /// The last push-deploy status string (`ready`/`running`/`error`/…), nullable.
  final String? lastDeployStatus;

  /// `true` while the most recent push deploy is still in flight (PRD §4).
  bool get isBuilding {
    final s = lastDeployStatus?.toLowerCase();
    return s != null && kGitDeployBuildingStatuses.contains(s);
  }

  /// `true` when the most recent push deploy failed (PRD §4.1 reconnect hint).
  bool get isError {
    final s = lastDeployStatus?.toLowerCase();
    return s != null && kGitDeployErrorStatuses.contains(s);
  }

  /// Short 7-char commit for the status surface (PRD §4 "last deployed `<sha7>`").
  String get shortCommit {
    final sha = lastDeployedCommit ?? '';
    return sha.length <= 7 ? sha : sha.substring(0, 7);
  }

  /// Compact one-line auto-deploy status for the web Open menu (PRD §4 status
  /// surface: "the Open menu shows 'Auto-deploy: ON (branch `main`) — last
  /// deployed `<sha7>` `<relative time>`' or 'OFF'"). This is the deploy-history
  /// glance the user gets WITHOUT opening the full sheet (T-G9). Building/error
  /// states win so an in-flight or broken push deploy is obvious at a glance:
  ///   * building → "Deploying `<sha7>`…" / "Deploying…"
  ///   * error    → "Last deploy failed — reconnect needed"
  ///   * ON       → "ON (branch `x`) · `<sha7>` `<relative>`" (or "· no pushes yet")
  ///   * OFF      → "OFF (branch `x`)"
  String openMenuStatusLabel(DateTime now) {
    if (isBuilding) {
      final sha = shortCommit;
      return sha.isNotEmpty ? 'Deploying $sha…' : 'Deploying…';
    }
    if (isError) return 'Last deploy failed — reconnect needed';
    final state = autoDeployEnabled ? 'ON' : 'OFF';
    final branchLabel = branch.isNotEmpty ? ' (branch $branch)' : '';
    if (!autoDeployEnabled) return '$state$branchLabel';
    final sha = shortCommit;
    if (sha.isEmpty) return '$state$branchLabel · no pushes yet';
    final when = lastActivityLabel(now);
    return when.isNotEmpty
        ? '$state$branchLabel · $sha · $when'
        : '$state$branchLabel · $sha';
  }

  /// Human "`<relative time>`" label for the last push deploy (PRD §4), computed
  /// against [now] from [lastEventAt] (falling back to [createdAt]). Empty when
  /// neither is recorded (a freshly-created connection with no pushes yet).
  String lastActivityLabel(DateTime now) {
    final at = lastEventAt ?? createdAt;
    if (at == null) return '';
    final d = now.difference(at);
    if (d.isNegative || d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) {
      final m = d.inMinutes;
      return '$m ${m == 1 ? 'minute' : 'minutes'} ago';
    }
    if (d.inHours < 24) {
      final h = d.inHours;
      return '$h ${h == 1 ? 'hour' : 'hours'} ago';
    }
    final days = d.inDays;
    return '$days ${days == 1 ? 'day' : 'days'} ago';
  }

  /// Parse one record from a `…/connections` array. Returns `null` (and the
  /// caller drops it) when the entry can't yield a usable connection — i.e. it
  /// isn't a map or is missing the `connectionId`/`provider`/`repoFullName`
  /// keys. Every other field is parsed defensively so a partial record never
  /// throws.
  static GitConnection? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['connectionId'];
    final provider = raw['provider'];
    final repo = raw['repoFullName'];
    if (id is! String || id.isEmpty) return null;
    if (provider is! String || provider.isEmpty) return null;
    if (repo is! String || repo.isEmpty) return null;
    return GitConnection(
      connectionId: id,
      provider: provider,
      repoFullName: repo,
      repoId: (raw['repoId'] ?? '').toString(),
      branch: (raw['branch'] ?? '').toString(),
      siteSlug: (raw['siteSlug'] ?? '').toString(),
      autoDeployEnabled: raw['autoDeployEnabled'] == true,
      installationId: raw['installationId'] as String?,
      gitlabProjectHookId: raw['gitlabProjectHookId'] as String?,
      createdAt: _epochSecToDate(raw['createdAt']),
      lastEventAt: _epochSecToDate(raw['lastEventAt']),
      lastDeployedCommit: raw['lastDeployedCommit'] as String?,
      lastDeployStatus: raw['lastDeployStatus'] as String?,
    );
  }

  /// A copy with [autoDeployEnabled] flipped — used for the optimistic toggle.
  GitConnection copyWith({bool? autoDeployEnabled}) => GitConnection(
        connectionId: connectionId,
        provider: provider,
        repoFullName: repoFullName,
        repoId: repoId,
        branch: branch,
        siteSlug: siteSlug,
        autoDeployEnabled: autoDeployEnabled ?? this.autoDeployEnabled,
        installationId: installationId,
        gitlabProjectHookId: gitlabProjectHookId,
        createdAt: createdAt,
        lastEventAt: lastEventAt,
        lastDeployedCommit: lastDeployedCommit,
        lastDeployStatus: lastDeployStatus,
      );

  static DateTime? _epochSecToDate(Object? v) {
    if (v is! num) return null;
    return DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
  }

  @override
  bool operator ==(Object other) =>
      other is GitConnection &&
      other.connectionId == connectionId &&
      other.provider == provider &&
      other.repoFullName == repoFullName &&
      other.repoId == repoId &&
      other.branch == branch &&
      other.siteSlug == siteSlug &&
      other.autoDeployEnabled == autoDeployEnabled &&
      other.installationId == installationId &&
      other.gitlabProjectHookId == gitlabProjectHookId &&
      other.createdAt == createdAt &&
      other.lastEventAt == lastEventAt &&
      other.lastDeployedCommit == lastDeployedCommit &&
      other.lastDeployStatus == lastDeployStatus;

  @override
  int get hashCode => Object.hash(
        connectionId,
        provider,
        repoFullName,
        repoId,
        branch,
        siteSlug,
        autoDeployEnabled,
        installationId,
        gitlabProjectHookId,
        createdAt,
        lastEventAt,
        lastDeployedCommit,
        lastDeployStatus,
      );

  @override
  String toString() =>
      'GitConnection($provider $repoFullName@$branch → $siteSlug, '
      'enabled: $autoDeployEnabled)';
}

/// The repo→connection lookup (PRD §4 status surface). A pure join so it's
/// trivially testable without Riverpod: returns the matching connection by exact
/// `repoFullName` equality, or `null` when none matches.
extension GitConnectionsLookup on List<GitConnection> {
  GitConnection? connectionForRepo(String repoFullName) {
    for (final c in this) {
      if (c.repoFullName == repoFullName) return c;
    }
    return null;
  }
}

/// One grantable GitLab project from the connect picker (PRD §4 GitLab connect).
@immutable
class GitProject {
  const GitProject({
    required this.repoId,
    required this.repoFullName,
    required this.defaultBranch,
  });

  final String repoId;
  final String repoFullName;
  final String defaultBranch;

  static GitProject? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final full = raw['repoFullName'];
    if (full is! String || full.isEmpty) return null;
    return GitProject(
      repoId: (raw['repoId'] ?? '').toString(),
      repoFullName: full,
      defaultBranch: (raw['defaultBranch'] ?? '').toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GitProject &&
      other.repoId == repoId &&
      other.repoFullName == repoFullName &&
      other.defaultBranch == defaultBranch;

  @override
  int get hashCode => Object.hash(repoId, repoFullName, defaultBranch);
}

/// Raised by the *mutating* connection calls so the UI can show an error/
/// reconnect state (PRD §4.1). The read path never throws (degrades to empty).
class GitConnectionError implements Exception {
  const GitConnectionError(this.message);
  final String message;
  @override
  String toString() => 'GitConnectionError($message)';
}

/// The auto-deploy connections client. Production wires it with
/// [authenticatedDioProvider]; tests inject a `Dio` carrying a scripted
/// `HttpClientAdapter`, or override the whole service via [gitConnectionsServiceProvider].
class GitConnectionsService {
  GitConnectionsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  Options _opts() => Options(
        validateStatus: (_) => true,
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
      );

  /// Fetch the caller's owned auto-deploy connections across BOTH providers and
  /// merge them. NEVER throws — each provider leg degrades to an empty list on
  /// any auth/network/parse/non-2xx failure, so a broken probe reads as "not
  /// connected → offer Connect" rather than a false "connected".
  Future<List<GitConnection>> listConnections({required String baseUrl}) async {
    final out = <GitConnection>[];
    for (final provider in kGitConnectionProviders) {
      out.addAll(await _listForProvider(baseUrl: baseUrl, provider: provider));
    }
    return out;
  }

  Future<List<GitConnection>> _listForProvider({
    required String baseUrl,
    required String provider,
  }) async {
    final url = '$baseUrl/api/v1/web/git/$provider/connections';
    try {
      final resp = await _dio.get<dynamic>(url, options: _opts());
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return parseConnections(resp.data);
      }
      return const <GitConnection>[];
    } on DioException {
      return const <GitConnection>[];
    } catch (_) {
      return const <GitConnection>[];
    }
  }

  /// Fetch the GitHub App install URL (PRD §4 GitHub connect). Returns `null` on
  /// any failure (the UI then surfaces "couldn't start GitHub connect").
  Future<String?> githubInstallUrl({required String baseUrl}) async {
    final url = '$baseUrl/api/v1/web/git/github/install-url';
    try {
      final resp = await _dio.get<dynamic>(url, options: _opts());
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        final data = resp.data;
        final install = data is Map ? data['installUrl'] : null;
        return install is String && install.isNotEmpty ? install : null;
      }
      return null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// List the caller's grantable GitLab projects (PRD §4 GitLab connect). NEVER
  /// throws — degrades to an empty list (the picker then shows "no projects").
  Future<List<GitProject>> gitlabProjects({required String baseUrl}) async {
    final url = '$baseUrl/api/v1/web/git/gitlab/projects';
    try {
      final resp = await _dio.get<dynamic>(url, options: _opts());
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return parseProjects(resp.data);
      }
      return const <GitProject>[];
    } on DioException {
      return const <GitProject>[];
    } catch (_) {
      return const <GitProject>[];
    }
  }

  /// Register a GitLab project hook + store the connection (PRD §4 GitLab
  /// connect). Throws [GitConnectionError] on any non-2xx/failure so the UI can
  /// surface it.
  Future<GitConnection> gitlabConnect({
    required String baseUrl,
    required String repoId,
    required String repoFullName,
    required String branch,
    required String siteSlug,
  }) async {
    final url = '$baseUrl/api/v1/web/git/gitlab/connect';
    try {
      final resp = await _dio.post<dynamic>(
        url,
        data: {
          'repoId': repoId,
          'repoFullName': repoFullName,
          'branch': branch,
          'siteSlug': siteSlug,
        },
        options: _opts(),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        final data = resp.data;
        final raw = data is Map ? data['connection'] : null;
        final parsed = GitConnection.fromJson(raw);
        if (parsed != null) return parsed;
        throw const GitConnectionError('connect succeeded but no connection returned');
      }
      throw GitConnectionError(_reasonOf(resp.data) ?? 'connect failed ($code)');
    } on DioException catch (e) {
      throw GitConnectionError('connect failed: ${e.message ?? 'network error'}');
    }
  }

  /// Toggle `auto_deploy_enabled` without disconnecting (PRD §4 "Manage:
  /// toggle"). Throws [GitConnectionError] on failure.
  Future<void> setAutoDeploy({
    required String baseUrl,
    required String provider,
    required String connectionId,
    required bool enabled,
  }) async {
    final url = '$baseUrl/api/v1/web/git/$provider/connections/$connectionId';
    try {
      final resp = await _dio.patch<dynamic>(
        url,
        data: {'autoDeployEnabled': enabled},
        options: _opts(),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) return;
      throw GitConnectionError(_reasonOf(resp.data) ?? 'toggle failed ($code)');
    } on DioException catch (e) {
      throw GitConnectionError('toggle failed: ${e.message ?? 'network error'}');
    }
  }

  /// Tear down the provider hook + drop the connection so no further deploys
  /// fire (PRD §4 disconnect / §5.6). Throws [GitConnectionError] on failure.
  Future<void> disconnect({
    required String baseUrl,
    required String provider,
    required String connectionId,
  }) async {
    final url = '$baseUrl/api/v1/web/git/$provider/connections/$connectionId';
    try {
      final resp = await _dio.delete<dynamic>(url, options: _opts());
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) return;
      throw GitConnectionError(_reasonOf(resp.data) ?? 'disconnect failed ($code)');
    } on DioException catch (e) {
      throw GitConnectionError('disconnect failed: ${e.message ?? 'network error'}');
    }
  }

  static String? _reasonOf(Object? body) {
    if (body is Map) {
      final r = body['reason'] ?? body['detail'];
      if (r is String && r.isNotEmpty) return r;
    }
    return null;
  }

  /// Decode the `{"connections": [...]}` envelope into records, dropping any
  /// malformed entry. Exposed for unit tests against a synthetic body.
  @visibleForTesting
  static List<GitConnection> parseConnections(Object? body) {
    final items = body is Map ? body['connections'] : null;
    if (items is! List) return const <GitConnection>[];
    final out = <GitConnection>[];
    for (final entry in items) {
      final parsed = GitConnection.fromJson(entry);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  /// Decode the `{"projects": [...]}` envelope into projects, dropping malformed
  /// entries. Exposed for unit tests.
  @visibleForTesting
  static List<GitProject> parseProjects(Object? body) {
    final items = body is Map ? body['projects'] : null;
    if (items is! List) return const <GitProject>[];
    final out = <GitProject>[];
    for (final entry in items) {
      final parsed = GitProject.fromJson(entry);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }
}

/// Riverpod-injectable connections client — overridden in tests with a fake.
final gitConnectionsServiceProvider = Provider<GitConnectionsService>((ref) {
  return GitConnectionsService(dio: ref.watch(authenticatedDioProvider));
});

/// Cached, reactive list of the caller's auto-deploy connections (PRD §4 status
/// surface). Fetches once on first read; a connect/toggle/disconnect can call
/// `ref.invalidate(gitConnectionsProvider)` to refresh immediately so the status
/// surface flips without a restart (mirrors `webSitesProvider`).
final gitConnectionsProvider = FutureProvider<List<GitConnection>>((ref) async {
  final service = ref.watch(gitConnectionsServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  return service.listConnections(baseUrl: baseUrl);
});
