// Tests for [GitOpsApi] + its models (PRD §11.7). Covers the JSON parse of each
// of the 6 endpoints' success bodies AND the error path — a structured
// `{reason, detail}` body mapped to a typed [GitOpException] with a user
// message (the tracker's acceptance line for this task).
//
// Strategy mirrors `test/services/autopilot_classifier_api_test.dart`: install a
// fake [HttpClientAdapter] under a fresh [Dio] so the client's real
// `validateStatus`, decode, and error-mapping branches execute against the
// production code path.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/git_ops_api.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _text(String body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(body),
    status,
    headers: const {
      Headers.contentTypeHeader: ['text/plain'],
    },
  );
}

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'http://example.test';

void main() {
  group('Model.fromJson', () {
    test('GitPullResult parses detail; defaults when absent', () {
      expect(
        GitPullResult.fromJson(<String, Object?>{'ok': true, 'detail': 'Already up to date.'})
            .detail,
        'Already up to date.',
      );
      expect(GitPullResult.fromJson(<String, Object?>{'ok': true}).detail,
          'up to date');
      expect(GitPullResult.fromJson(null).detail, 'up to date');
    });

    test('GitLocalInitResult parses fields; defaults when absent', () {
      final r = GitLocalInitResult.fromJson(<String, Object?>{
        'ok': true,
        'initialized': true,
        'branch': 'main',
        'has_remote': false,
      });
      expect(r.initialized, isTrue);
      expect(r.branch, 'main');
      expect(r.hasRemote, isFalse);
      // Idempotent no-op shape (already a repo with a remote).
      final existing = GitLocalInitResult.fromJson(<String, Object?>{
        'ok': true,
        'initialized': false,
        'branch': 'feature-x',
        'has_remote': true,
      });
      expect(existing.initialized, isFalse);
      expect(existing.hasRemote, isTrue);
      // Tolerant defaults.
      final empty = GitLocalInitResult.fromJson(null);
      expect(empty.initialized, isFalse);
      expect(empty.branch, 'main');
      expect(empty.hasRemote, isFalse);
    });

    test('GitLocalStatus parses fields; tolerant defaults', () {
      final r = GitLocalStatus.fromJson(<String, Object?>{
        'ok': true,
        'is_repo': true,
        'has_files': true,
        'has_remote': false,
        'branch': 'main',
      });
      expect(r.isRepo, isTrue);
      expect(r.hasFiles, isTrue);
      expect(r.hasRemote, isFalse);
      expect(r.branch, 'main');
      // Missing / null → all-false, empty branch (no-repo / still-warming).
      final empty = GitLocalStatus.fromJson(null);
      expect(empty.isRepo, isFalse);
      expect(empty.hasFiles, isFalse);
      expect(empty.hasRemote, isFalse);
      expect(empty.branch, '');
    });

    test('GitCreateRemoteResult parses fields; tolerant defaults', () {
      final r = GitCreateRemoteResult.fromJson(<String, Object?>{
        'ok': true,
        'provider': 'gitlab',
        'repo_full_name': 'group/my-app',
        'clone_url': 'https://gitlab.com/group/my-app.git',
        'remote': 'origin',
        'branch': 'main',
      });
      expect(r.provider, 'gitlab');
      expect(r.repoFullName, 'group/my-app');
      expect(r.cloneUrl, 'https://gitlab.com/group/my-app.git');
      expect(r.branch, 'main');
      expect(r.remote, 'origin');
      // Missing / null → empty fields, origin default.
      final empty = GitCreateRemoteResult.fromJson(null);
      expect(empty.provider, '');
      expect(empty.repoFullName, '');
      expect(empty.branch, '');
      expect(empty.remote, 'origin');
    });

    test('GitPushResult parses branch + remote', () {
      final r = GitPushResult.fromJson(
          <String, Object?>{'ok': true, 'branch': 'ralph/x', 'remote': 'upstream'});
      expect(r.branch, 'ralph/x');
      expect(r.remote, 'upstream');
      // remote defaults to origin
      expect(GitPushResult.fromJson(<String, Object?>{'branch': 'b'}).remote,
          'origin');
    });

    test('GitDiffSummary parses files + totals', () {
      final r = GitDiffSummary.fromJson(<String, Object?>{
        'source_branch': 'ralph/x',
        'target_branch': 'main',
        'commit_count': 3,
        'insertions': 40,
        'deletions': 7,
        'files': <Object?>[
          <String, Object?>{'path': 'a.dart', 'added': 30, 'deleted': 5},
          <String, Object?>{'path': 'logo.png', 'binary': true},
        ],
      });
      expect(r.sourceBranch, 'ralph/x');
      expect(r.targetBranch, 'main');
      expect(r.commitCount, 3);
      expect(r.insertions, 40);
      expect(r.deletions, 7);
      expect(r.fileCount, 2);
      expect(r.files.first.path, 'a.dart');
      expect(r.files.first.added, 30);
      expect(r.files[1].binary, isTrue);
    });

    test('GitDiffSummary tolerates a missing/empty files list', () {
      final r = GitDiffSummary.fromJson(<String, Object?>{'commit_count': 0});
      expect(r.files, isEmpty);
      expect(r.fileCount, 0);
      expect(r.sourceBranch, isNull);
    });

    test('GitMergeResult parses sha (nullable) + branches', () {
      final r = GitMergeResult.fromJson(<String, Object?>{
        'ok': true,
        'source_branch': 'ralph/x',
        'target_branch': 'main',
        'sha': 'abc1234',
        'remote': 'origin',
      });
      expect(r.sourceBranch, 'ralph/x');
      expect(r.targetBranch, 'main');
      expect(r.sha, 'abc1234');
      expect(GitMergeResult.fromJson(<String, Object?>{'source_branch': 'b'}).sha,
          isNull);
    });

    test('GitPullRequestResult parses url + provider', () {
      final r = GitPullRequestResult.fromJson(<String, Object?>{
        'ok': true,
        'url': 'https://github.com/o/r/pull/5',
        'source_branch': 'ralph/x',
        'target_branch': 'main',
        'provider': 'github',
      });
      expect(r.url, 'https://github.com/o/r/pull/5');
      expect(r.provider, 'github');
    });
  });

  group('GitOpException.userMessage', () {
    test('maps known reasons to a friendly message', () {
      expect(
        const GitOpException(409, 'Remote moved — Pull first.',
                reason: 'non_fast_forward')
            .userMessage,
        contains('Pull first'),
      );
      expect(
        const GitOpException(409, 'x', reason: 'merge_conflict').userMessage,
        contains('conflict'),
      );
      expect(
        const GitOpException(409, 'x', reason: 'protected_branch').userMessage,
        contains('protected'),
      );
    });

    test('falls back to the technical message for an unknown reason', () {
      expect(
        const GitOpException(409, 'some raw detail', reason: 'weird_new_reason')
            .userMessage,
        'some raw detail',
      );
      expect(
        const GitOpException(0, 'Could not reach the server.').userMessage,
        'Could not reach the server.',
      );
    });
  });

  group('GitOpsApi happy paths', () {
    test('localInit POSTs the conversation_id and parses the result', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'ok': true,
            'initialized': true,
            'branch': 'main',
            'has_remote': false,
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r =
          await api.localInit(baseUrl: _baseUrl, conversationId: 'conv-lf');

      expect(r.initialized, isTrue);
      expect(r.branch, 'main');
      expect(r.hasRemote, isFalse);
      final opts = adapter.lastOptions!;
      expect(opts.method, 'POST');
      expect(opts.path, '$_baseUrl/api/v1/git/local-init');
      expect((opts.data as Map)['conversation_id'], 'conv-lf');
    });

    test('localStatus GETs with conversation_id and parses the result',
        () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'ok': true,
            'is_repo': true,
            'has_files': true,
            'has_remote': false,
            'branch': 'main',
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r =
          await api.localStatus(baseUrl: _baseUrl, conversationId: 'conv-lf');

      expect(r.isRepo, isTrue);
      expect(r.hasFiles, isTrue);
      expect(r.hasRemote, isFalse);
      final opts = adapter.lastOptions!;
      expect(opts.method, 'GET');
      expect(opts.path, '$_baseUrl/api/v1/git/local-status');
      expect(opts.queryParameters['conversation_id'], 'conv-lf');
    });

    test('createRemote POSTs name + provider and parses the result', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'ok': true,
            'provider': 'github',
            'repo_full_name': 'joseph/my-app',
            'clone_url': 'https://github.com/joseph/my-app.git',
            'remote': 'origin',
            'branch': 'main',
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r = await api.createRemote(
        baseUrl: _baseUrl,
        conversationId: 'conv-lf',
        name: 'My App',
        provider: 'github',
      );

      expect(r.provider, 'github');
      expect(r.repoFullName, 'joseph/my-app');
      expect(r.branch, 'main');
      final opts = adapter.lastOptions!;
      expect(opts.method, 'POST');
      expect(opts.path, '$_baseUrl/api/v1/git/create-remote');
      final body = opts.data as Map;
      expect(body['conversation_id'], 'conv-lf');
      expect(body['name'], 'My App');
      expect(body['provider'], 'github');
    });

    test('createRemote maps an empty_project rejection to a user message',
        () async {
      final adapter = _CapturingAdapter((_) async => _json(
            <String, Object?>{
              'reason': 'empty_project',
              'detail': 'cannot create a remote for an empty project',
            },
            status: 409,
          ));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.createRemote(
          baseUrl: _baseUrl,
          conversationId: 'c',
          name: 'app',
          provider: 'github',
        ),
        throwsA(isA<GitOpException>()
            .having((e) => e.reason, 'reason', 'empty_project')
            .having((e) => e.userMessage, 'userMessage', contains('nothing to push'))),
      );
    });

    test('pull POSTs the conversation_id and parses the result', () async {
      final adapter = _CapturingAdapter((_) async =>
          _json(<String, Object?>{'ok': true, 'detail': 'Already up to date.'}));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r =
          await api.pull(baseUrl: _baseUrl, conversationId: 'conv-1');

      expect(r.detail, 'Already up to date.');
      final opts = adapter.lastOptions!;
      expect(opts.method, 'POST');
      expect(opts.path, '$_baseUrl/api/v1/git/pull');
      expect((opts.data as Map)['conversation_id'], 'conv-1');
    });

    test('push includes branch when given and omits it when null', () async {
      final adapter = _CapturingAdapter((_) async =>
          _json(<String, Object?>{'ok': true, 'branch': 'ralph/x', 'remote': 'origin'}));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await api.push(
          baseUrl: _baseUrl, conversationId: 'c', branch: 'ralph/x');
      expect((adapter.lastOptions!.data as Map)['branch'], 'ralph/x');

      await api.push(baseUrl: _baseUrl, conversationId: 'c');
      expect((adapter.lastOptions!.data as Map).containsKey('branch'), isFalse);
    });

    test('diff GETs with conversation_id + branch query params', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'source_branch': 'ralph/x',
            'target_branch': 'main',
            'commit_count': 1,
            'insertions': 2,
            'deletions': 0,
            'files': <Object?>[
              <String, Object?>{'path': 'a.dart', 'added': 2, 'deleted': 0},
            ],
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r = await api.diff(
        baseUrl: _baseUrl,
        conversationId: 'c',
        sourceBranch: 'ralph/x',
        targetBranch: 'main',
      );

      expect(r.commitCount, 1);
      expect(r.files.single.path, 'a.dart');
      final opts = adapter.lastOptions!;
      expect(opts.method, 'GET');
      expect(opts.path, '$_baseUrl/api/v1/git/diff');
      expect(opts.queryParameters['conversation_id'], 'c');
      expect(opts.queryParameters['source_branch'], 'ralph/x');
      expect(opts.queryParameters['target_branch'], 'main');
    });

    test('diff omits branch params when null', () async {
      final adapter =
          _CapturingAdapter((_) async => _json(<String, Object?>{'files': <Object?>[]}));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await api.diff(baseUrl: _baseUrl, conversationId: 'c');

      final q = adapter.lastOptions!.queryParameters;
      expect(q['conversation_id'], 'c');
      expect(q.containsKey('source_branch'), isFalse);
      expect(q.containsKey('target_branch'), isFalse);
    });

    test('merge POSTs both branches and parses the result', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'ok': true,
            'source_branch': 'ralph/x',
            'target_branch': 'main',
            'sha': 'abc1234',
            'remote': 'origin',
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r = await api.merge(
        baseUrl: _baseUrl,
        conversationId: 'c',
        sourceBranch: 'ralph/x',
        targetBranch: 'main',
      );

      expect(r.sha, 'abc1234');
      final body = adapter.lastOptions!.data as Map;
      expect(body['source_branch'], 'ralph/x');
      expect(body['target_branch'], 'main');
    });

    test('pullRequest parses the PR url and forwards title/body', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'ok': true,
            'url': 'https://github.com/o/r/pull/7',
            'source_branch': 'ralph/x',
            'target_branch': 'main',
            'provider': 'github',
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final r = await api.pullRequest(
        baseUrl: _baseUrl,
        conversationId: 'c',
        sourceBranch: 'ralph/x',
        targetBranch: 'main',
        title: 'My PR',
      );

      expect(r.url, 'https://github.com/o/r/pull/7');
      expect(r.provider, 'github');
      final body = adapter.lastOptions!.data as Map;
      expect(body['title'], 'My PR');
      expect(body.containsKey('body'), isFalse);
    });

    test('branchesSearch returns the branch list and forwards query', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'branches': <Object?>['main', 'ralph/x', 'feature/y'],
          }));
      final api = GitOpsApi(dio: _buildDio(adapter));

      final branches = await api.branchesSearch(
          baseUrl: _baseUrl, conversationId: 'c', query: 'ral');

      expect(branches, <String>['main', 'ralph/x', 'feature/y']);
      expect(adapter.lastOptions!.queryParameters['query'], 'ral');
    });

    test('branchesSearch tolerates a missing branches key', () async {
      final adapter =
          _CapturingAdapter((_) async => _json(<String, Object?>{}));
      final api = GitOpsApi(dio: _buildDio(adapter));

      expect(
        await api.branchesSearch(baseUrl: _baseUrl, conversationId: 'c'),
        isEmpty,
      );
    });
  });

  group('GitOpsApi error mapping', () {
    test('a structured {reason, detail} body throws a mapped GitOpException',
        () async {
      final adapter = _CapturingAdapter((_) async => _json(
            <String, Object?>{
              'reason': 'non_fast_forward',
              'detail': 'Remote moved — Pull first.',
            },
            status: 409,
          ));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.push(baseUrl: _baseUrl, conversationId: 'c'),
        throwsA(
          isA<GitOpException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.reason, 'reason', 'non_fast_forward')
              .having((e) => e.userMessage, 'userMessage', contains('Pull first')),
        ),
      );
    });

    test('a 422 invalid_request maps to its user message', () async {
      final adapter = _CapturingAdapter((_) async => _json(
            <String, Object?>{
              'reason': 'invalid_request',
              'detail': 'source_branch must be non-empty',
            },
            status: 422,
          ));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.merge(
          baseUrl: _baseUrl,
          conversationId: 'c',
          sourceBranch: 'ralph/x',
          targetBranch: 'main',
        ),
        throwsA(isA<GitOpException>()
            .having((e) => e.statusCode, 'statusCode', 422)
            .having((e) => e.reason, 'reason', 'invalid_request')),
      );
    });

    test('a non-2xx with no JSON body falls back to a status message',
        () async {
      final adapter =
          _CapturingAdapter((_) async => _text('boom', status: 503));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.pull(baseUrl: _baseUrl, conversationId: 'c'),
        throwsA(isA<GitOpException>()
            .having((e) => e.statusCode, 'statusCode', 503)
            .having((e) => e.reason, 'reason', isNull)
            .having((e) => e.message, 'message', isNotEmpty)),
      );
    });

    test('a transport error throws GitOpException(0, …) — no DioException leaks',
        () async {
      final adapter = _CapturingAdapter((opts) async {
        throw DioException.connectionError(
          requestOptions: opts,
          reason: 'host unreachable',
        );
      });
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.diff(baseUrl: _baseUrl, conversationId: 'c'),
        throwsA(isA<GitOpException>().having((e) => e.statusCode, 'statusCode', 0)),
      );
    });

    test('an unconfigured base URL throws before hitting the network', () async {
      final adapter =
          _CapturingAdapter((_) async => _json(<String, Object?>{'ok': true}));
      final api = GitOpsApi(dio: _buildDio(adapter));

      await expectLater(
        api.pull(baseUrl: '', conversationId: 'c'),
        throwsA(isA<GitOpException>().having((e) => e.statusCode, 'statusCode', 0)),
      );
      expect(adapter.lastOptions, isNull); // never hit the network
    });
  });
}
