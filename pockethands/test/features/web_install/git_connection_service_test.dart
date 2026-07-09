// T-G8 — pure-function + never-throw coverage for the auto-deploy connections
// client (Git-Push Auto-Deploy PRD §4). These headless, no-network units lock:
//   * parsing the `…/connections` wire shape (camelCase keys, epoch-seconds
//     floats, nullable/partial records) — the server `GitConnection.to_public()`,
//   * the repo→connection join `connectionForRepo`,
//   * the status helpers (`isBuilding`/`isError`/`shortCommit`/relative label),
//   * the GitLab projects parse,
//   * the never-throw degradation of `listConnections` (a broken probe → empty
//     list → "offer Connect", never a false "connected").
// The full live connect is the emulator/live E2E step (T-G11).

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/git_connection_service.dart';

/// A scripted [HttpClientAdapter] returning one canned response per request.
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter({this.statusCode = 200, this.body, this.throwError = false});

  final int statusCode;
  final Object? body;
  final bool throwError;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (throwError) {
      throw DioException(requestOptions: options, message: 'boom');
    }
    final encoded = utf8.encode(body == null ? '' : jsonEncode(body));
    return ResponseBody.fromBytes(
      encoded,
      statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

GitConnectionsService _service({
  int statusCode = 200,
  Object? body,
  bool throwError = false,
}) {
  final dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
    ..httpClientAdapter = _ScriptedAdapter(
      statusCode: statusCode,
      body: body,
      throwError: throwError,
    );
  return GitConnectionsService(dio: dio);
}

Map<String, dynamic> _connJson({
  String connectionId = 'c1',
  String provider = 'gitlab',
  String repoFullName = 'me/site',
  String repoId = '42',
  String branch = 'main',
  String siteSlug = 'mysite',
  bool autoDeployEnabled = true,
  double? createdAt = 1717761600.0,
  double? lastEventAt,
  String? lastDeployedCommit,
  String? lastDeployStatus,
}) =>
    <String, dynamic>{
      'connectionId': connectionId,
      'provider': provider,
      'repoFullName': repoFullName,
      'repoId': repoId,
      'branch': branch,
      'siteSlug': siteSlug,
      'autoDeployEnabled': autoDeployEnabled,
      'createdAt': createdAt,
      'lastEventAt': lastEventAt,
      'lastDeployedCommit': lastDeployedCommit,
      'lastDeployStatus': lastDeployStatus,
    };

void main() {
  group('GitConnection.fromJson', () {
    test('parses a full record in the server camelCase shape', () {
      final c = GitConnection.fromJson(_connJson(
        lastEventAt: 1717765200.0,
        lastDeployedCommit: 'abcdef0123456789',
        lastDeployStatus: 'ready',
      ));
      expect(c, isNotNull);
      expect(c!.connectionId, 'c1');
      expect(c.provider, 'gitlab');
      expect(c.repoFullName, 'me/site');
      expect(c.repoId, '42');
      expect(c.branch, 'main');
      expect(c.siteSlug, 'mysite');
      expect(c.autoDeployEnabled, isTrue);
      expect(c.createdAt, isNotNull);
      expect(c.lastEventAt, isNotNull);
      expect(c.shortCommit, 'abcdef0');
    });

    test('drops a record missing the required keys', () {
      expect(GitConnection.fromJson(<String, dynamic>{}), isNull);
      expect(GitConnection.fromJson('nope'), isNull);
      expect(
        GitConnection.fromJson(<String, dynamic>{'connectionId': 'x'}),
        isNull,
      );
    });

    test('autoDeployEnabled defaults to false on a non-bool/absent value', () {
      final c = GitConnection.fromJson(<String, dynamic>{
        'connectionId': 'c1',
        'provider': 'github',
        'repoFullName': 'me/site',
      });
      expect(c, isNotNull);
      expect(c!.autoDeployEnabled, isFalse);
    });
  });

  group('GitConnection status helpers', () {
    test('isBuilding is true for in-flight statuses only', () {
      for (final s in ['running', 'building', 'queued', 'in_progress']) {
        final c = GitConnection.fromJson(_connJson(lastDeployStatus: s))!;
        expect(c.isBuilding, isTrue, reason: s);
        expect(c.isError, isFalse, reason: s);
      }
    });

    test('isError is true for failure statuses only', () {
      for (final s in ['error', 'failed', 'failure']) {
        final c = GitConnection.fromJson(_connJson(lastDeployStatus: s))!;
        expect(c.isError, isTrue, reason: s);
        expect(c.isBuilding, isFalse, reason: s);
      }
    });

    test('ready status is neither building nor error', () {
      final c = GitConnection.fromJson(_connJson(lastDeployStatus: 'ready'))!;
      expect(c.isBuilding, isFalse);
      expect(c.isError, isFalse);
    });

    test('lastActivityLabel reads from lastEventAt against now', () {
      final now = DateTime(2026, 6, 7, 12, 0, 0);
      final c = GitConnection(
        connectionId: 'c1',
        provider: 'gitlab',
        repoFullName: 'me/site',
        repoId: '42',
        branch: 'main',
        siteSlug: 'mysite',
        autoDeployEnabled: true,
        lastEventAt: now.subtract(const Duration(hours: 2)),
      );
      expect(c.lastActivityLabel(now), '2 hours ago');
    });

    test('lastActivityLabel is empty with no timestamps', () {
      final c = GitConnection.fromJson(<String, dynamic>{
        'connectionId': 'c1',
        'provider': 'github',
        'repoFullName': 'me/site',
      })!;
      expect(c.lastActivityLabel(DateTime(2026)), '');
    });
  });

  // I3 — Auto-deploy on push: the Open-menu status surface the PRD calls for
  // ("Auto-deploy: ON (branch main) — last deployed `<sha7>`"). These lock the
  // ON/OFF/building/error label the menu shows after a push triggers a redeploy.
  group('openMenuStatusLabel (I3 push-deploy status surface)', () {
    final now = DateTime(2026, 6, 7, 12, 0, 0);

    test('ON with a last-deployed commit → ON + branch + sha7 + relative', () {
      final c = GitConnection(
        connectionId: 'c1',
        provider: 'github',
        repoFullName: 'me/site',
        repoId: '42',
        branch: 'main',
        siteSlug: 'mysite',
        autoDeployEnabled: true,
        lastDeployedCommit: 'abcdef0123456789',
        lastDeployStatus: 'ready',
        lastEventAt: now.subtract(const Duration(hours: 2)),
      );
      expect(
        c.openMenuStatusLabel(now),
        'ON (branch main) · abcdef0 · 2 hours ago',
      );
    });

    test('ON with no pushes yet → "no pushes yet"', () {
      final c = GitConnection.fromJson(_connJson(lastDeployStatus: 'ready'))!;
      expect(c.openMenuStatusLabel(now), 'ON (branch main) · no pushes yet');
    });

    test('OFF → OFF + branch, no commit', () {
      final c = GitConnection.fromJson(_connJson(
        autoDeployEnabled: false,
        lastDeployedCommit: 'abcdef0123',
      ))!;
      expect(c.openMenuStatusLabel(now), 'OFF (branch main)');
    });

    test('building (a push in flight) → Deploying <sha7>…', () {
      final c = GitConnection.fromJson(_connJson(
        lastDeployStatus: 'running',
        lastDeployedCommit: 'beef1234abcd',
      ))!;
      expect(c.openMenuStatusLabel(now), 'Deploying beef123…');
    });

    test('error → reconnect-needed line', () {
      final c = GitConnection.fromJson(_connJson(lastDeployStatus: 'error'))!;
      expect(
        c.openMenuStatusLabel(now),
        'Last deploy failed — reconnect needed',
      );
    });
  });

  group('connectionForRepo', () {
    test('matches by exact repoFullName, else null', () {
      final list = [
        GitConnection.fromJson(_connJson(repoFullName: 'me/a'))!,
        GitConnection.fromJson(_connJson(connectionId: 'c2', repoFullName: 'me/b'))!,
      ];
      expect(list.connectionForRepo('me/b')!.connectionId, 'c2');
      expect(list.connectionForRepo('me/zzz'), isNull);
    });
  });

  group('GitConnectionsService.listConnections (never-throws)', () {
    test('merges both providers from a 200 body', () async {
      final svc = _service(
        body: {
          'connections': [_connJson(connectionId: 'c1')],
        },
      );
      // The scripted adapter answers BOTH provider legs identically, so the
      // merged list carries one record per provider (github + gitlab).
      final list = await svc.listConnections(baseUrl: 'https://example.test');
      expect(list.length, 2);
      expect(list.first.connectionId, 'c1');
    });

    test('degrades a non-2xx to an empty list', () async {
      final svc = _service(statusCode: 500, body: {'reason': 'boom'});
      final list = await svc.listConnections(baseUrl: 'https://example.test');
      expect(list, isEmpty);
    });

    test('degrades a transport error to an empty list', () async {
      final svc = _service(throwError: true);
      final list = await svc.listConnections(baseUrl: 'https://example.test');
      expect(list, isEmpty);
    });

    test('degrades a malformed body to an empty list', () async {
      final svc = _service(body: {'unexpected': true});
      final list = await svc.listConnections(baseUrl: 'https://example.test');
      expect(list, isEmpty);
    });
  });

  group('GitConnectionsService projects + install URL', () {
    test('parses the GitLab projects envelope', () async {
      final svc = _service(body: {
        'projects': [
          {'repoId': '7', 'repoFullName': 'me/site', 'defaultBranch': 'main'},
          {'repoId': '8', 'repoFullName': 'me/two', 'defaultBranch': 'dev'},
        ],
      });
      final projects = await svc.gitlabProjects(baseUrl: 'https://example.test');
      expect(projects.length, 2);
      expect(projects.first.repoFullName, 'me/site');
      expect(projects.first.defaultBranch, 'main');
    });

    test('returns the GitHub install URL from a 200 body', () async {
      final svc = _service(body: {
        'installUrl': 'https://github.com/apps/gocode/installations/new',
        'state': 'sig',
      });
      final url = await svc.githubInstallUrl(baseUrl: 'https://example.test');
      expect(url, contains('github.com/apps/gocode'));
    });

    test('install URL is null on a non-2xx', () async {
      final svc = _service(statusCode: 503, body: {'reason': 'unconfigured'});
      final url = await svc.githubInstallUrl(baseUrl: 'https://example.test');
      expect(url, isNull);
    });
  });

  group('GitConnectionsService mutations surface failure', () {
    test('gitlabConnect throws GitConnectionError on a non-2xx', () async {
      final svc = _service(statusCode: 404, body: {'reason': 'site_not_found'});
      expect(
        () => svc.gitlabConnect(
          baseUrl: 'https://example.test',
          repoId: '1',
          repoFullName: 'me/site',
          branch: 'main',
          siteSlug: 'mysite',
        ),
        throwsA(isA<GitConnectionError>()),
      );
    });

    test('gitlabConnect returns the parsed connection on 201', () async {
      final svc = _service(
        statusCode: 201,
        body: {'status': 'connected', 'connection': _connJson()},
      );
      final conn = await svc.gitlabConnect(
        baseUrl: 'https://example.test',
        repoId: '42',
        repoFullName: 'me/site',
        branch: 'main',
        siteSlug: 'mysite',
      );
      expect(conn.connectionId, 'c1');
      expect(conn.provider, 'gitlab');
    });

    test('disconnect throws GitConnectionError on a non-2xx', () async {
      final svc = _service(statusCode: 404, body: {'reason': 'no_connection'});
      expect(
        () => svc.disconnect(
          baseUrl: 'https://example.test',
          provider: 'gitlab',
          connectionId: 'c1',
        ),
        throwsA(isA<GitConnectionError>()),
      );
    });

    test('setAutoDeploy completes on a 200', () async {
      final svc = _service(body: {'status': 'ok'});
      await svc.setAutoDeploy(
        baseUrl: 'https://example.test',
        provider: 'gitlab',
        connectionId: 'c1',
        enabled: false,
      );
      // No throw == pass.
    });
  });
}
