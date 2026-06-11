// Tests for [AgentConfigSyncService] (tracker line T-AP-D1, PRD §7
// Phase D). Covers:
//   - happy-path POST: parses synced/skipped/errors/timestamp,
//     respects the wire-shape contract from the PRD.
//   - 401/403 → SyncAgentConfigUnauthorized.
//   - non-2xx → SyncAgentConfigError with HTTP code.
//   - non-Map body → SyncAgentConfigError('Bad response shape.').
//   - baseUrl that fails ApiClient.normalizeBaseUrl → configured-URL
//     error path.
//   - GET last-sync-status: 200 maps to LastSyncStatusOk; 404 maps to
//     LastSyncStatusNever (no prior sync); 401/403 maps to
//     LastSyncStatusUnauthorized.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_service.dart';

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
  final encoded = utf8.encode(jsonEncode(body));
  return ResponseBody.fromBytes(
    encoded,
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

void main() {
  group('AgentConfigSyncService.sync', () {
    test('200 — parses full response shape into AgentConfigSyncResult', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 3, 'skills': 2, 'mcp_servers': 1},
          'skipped': {'duplicate': 4, 'non_portable': 5},
          'errors': <String>['boom-a', 'boom-b'],
          'timestamp': '2026-05-19T20:53:08Z',
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(
        baseUrl: 'http://example.test',
        repoPath: '/tmp/repo',
        dryRun: true,
      );

      expect(out, isA<SyncAgentConfigOk>());
      final ok = out as SyncAgentConfigOk;
      expect(ok.result.syncedRules, 3);
      expect(ok.result.syncedSkills, 2);
      expect(ok.result.syncedMcpServers, 1);
      expect(ok.result.skippedDuplicates, 4);
      expect(ok.result.skippedNonPortable, 5);
      expect(ok.result.errors, ['boom-a', 'boom-b']);
      expect(ok.result.timestampIso, '2026-05-19T20:53:08Z');
      expect(ok.result.totalSynced, 6);
      expect(ok.result.hasErrors, isTrue);

      // Wire shape contract: POST, JSON body with repo_path + dry_run.
      // No conversationId given → the body must contain NO
      // conversation_id key at all (legacy shape, byte-identical).
      expect(adapter.lastOptions!.method, 'POST');
      expect(adapter.lastOptions!.path, contains('/api/v1/admin/agent-config/sync'));
      expect(adapter.lastOptions!.data, {'repo_path': '/tmp/repo', 'dry_run': true});
    });

    test('conversationId provided — body carries conversation_id alongside '
        'the still-required repo_path', () async {
      // Shared API contract: {"repo_path": <required for back-compat>,
      // "conversation_id": <uuid string or omitted>, "dry_run": bool}.
      // Old pydantic servers ignore the unknown key; new servers use it
      // to stage files from the conversation's sandbox.
      final adapter =
          _CapturingAdapter((opts) async => _json(<String, Object>{}));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(
        baseUrl: 'http://example.test',
        repoPath: '/workspace/project/OpenHandApp',
        conversationId: 'c0ffee00-1111-2222-3333-444455556666',
      );

      expect(out, isA<SyncAgentConfigOk>());
      expect(adapter.lastOptions!.data, {
        'repo_path': '/workspace/project/OpenHandApp',
        'conversation_id': 'c0ffee00-1111-2222-3333-444455556666',
        'dry_run': false,
      });
    });

    test('200 — missing synced/skipped/errors keys default to zeros', () async {
      final adapter = _CapturingAdapter((opts) async => _json(<String, Object>{}));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(
        baseUrl: 'http://example.test',
        repoPath: '/tmp/repo',
      );

      expect(out, isA<SyncAgentConfigOk>());
      final ok = out as SyncAgentConfigOk;
      expect(ok.result.totalSynced, 0);
      expect(ok.result.skippedDuplicates, 0);
      expect(ok.result.errors, isEmpty);
      expect(ok.result.hasErrors, isFalse);
      expect(ok.result.timestampIso, isNull);
      // Old servers never send portability_warnings — the parser must
      // default to an empty list, not crash or surface a phantom note.
      expect(ok.result.portabilityWarnings, isEmpty);
      expect(ok.result.hasWarnings, isFalse);
    });

    test('200 — portability_warnings round-trip: strings preserved in '
        'order, non-string entries dropped (lenient, like errors)', () async {
      const skillsWarning =
          'skills detected (1): hub2-deploy — not yet supported here; '
          'they still auto-load inside chats started from this repo.';
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 2, 'skills': 0, 'mcp_servers': 0},
          'skipped': {'duplicate': 0, 'non_portable': 1},
          'errors': <String>[],
          'portability_warnings': <Object>[
            skillsWarning,
            42, // non-string — must be dropped, not crash the parse
            {'unexpected': 'shape'}, // ditto
            'second informational note',
          ],
          'timestamp': '2026-06-11T04:00:00Z',
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(
        baseUrl: 'http://example.test',
        repoPath: '/workspace/project/hub2one',
      );

      expect(out, isA<SyncAgentConfigOk>());
      final ok = out as SyncAgentConfigOk;
      expect(
        ok.result.portabilityWarnings,
        [skillsWarning, 'second informational note'],
        reason: 'string entries survive in order; non-strings are dropped',
      );
      expect(ok.result.hasWarnings, isTrue);
      // Warnings are informational — they must NOT count as errors.
      expect(ok.result.hasErrors, isFalse);
    });

    test('200 — non-list portability_warnings is tolerated as empty', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'portability_warnings': 'not-a-list',
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigOk>());
      final ok = out as SyncAgentConfigOk;
      expect(ok.result.portabilityWarnings, isEmpty);
      expect(ok.result.hasWarnings, isFalse);
    });

    test('401 — SyncAgentConfigUnauthorized', () async {
      final adapter = _CapturingAdapter((opts) async =>
          _json(<String, Object>{'detail': 'nope'}, status: 401));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigUnauthorized>());
    });

    test('403 — SyncAgentConfigUnauthorized', () async {
      final adapter = _CapturingAdapter((opts) async =>
          _json(<String, Object>{'detail': 'forbidden'}, status: 403));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigUnauthorized>());
    });

    test('500 — SyncAgentConfigError with HTTP code', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 500));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigError>());
      expect((out as SyncAgentConfigError).message, contains('500'));
    });

    test('400 with FastAPI {"detail": "..."} — surfaces server message', () async {
      // Regression for the "Server replied HTTP 400" UX bug: the FastAPI
      // route at /api/v1/admin/agent-config/sync raises HTTPException(400,
      // "repo_path must be under one of [...]") when repo_path is blank.
      // The service must extract `detail` so the user sees the real
      // problem instead of a bare HTTP code.
      final adapter = _CapturingAdapter((opts) async => _json(
            <String, Object>{
              'detail':
                  "repo_path must be under one of [PosixPath('/workspace'), PosixPath('/tmp/sandbox')]",
            },
            status: 400,
          ));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '');
      expect(out, isA<SyncAgentConfigError>());
      expect(
        (out as SyncAgentConfigError).message,
        contains('repo_path must be under'),
      );
    });

    test('400 with Pydantic validation list — flattens detail entries', () async {
      // 422-shaped detail (which FastAPI also uses for 400 in some
      // configurations): a list of {loc, msg, type} dicts. We pull the
      // `msg` fields so the user sees something readable rather than
      // "Server replied HTTP 400."
      final adapter = _CapturingAdapter((opts) async => _json(
            <String, Object>{
              'detail': <Object>[
                {
                  'loc': ['body', 'repo_path'],
                  'msg': 'field required',
                  'type': 'value_error.missing',
                },
                {
                  'loc': ['body', 'dry_run'],
                  'msg': 'must be bool',
                  'type': 'type_error.bool',
                },
              ],
            },
            status: 400,
          ));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigError>());
      final msg = (out as SyncAgentConfigError).message;
      expect(msg, contains('field required'));
      expect(msg, contains('must be bool'));
    });

    test('400 with empty/unknown body — falls back to HTTP code', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 400));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigError>());
      expect((out as SyncAgentConfigError).message, contains('400'));
    });

    test('non-Map 200 body — SyncAgentConfigError', () async {
      final adapter = _CapturingAdapter((opts) async => _text('OK'));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: 'http://example.test', repoPath: '/r');
      expect(out, isA<SyncAgentConfigError>());
      expect((out as SyncAgentConfigError).message, 'Bad response shape.');
    });

    test('empty baseUrl — configured-URL error path', () async {
      final adapter = _CapturingAdapter((opts) async => _json(<String, Object>{}));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.sync(baseUrl: '', repoPath: '/r');
      expect(out, isA<SyncAgentConfigError>());
      expect((out as SyncAgentConfigError).message,
          'Server URL is not configured.');
      expect(adapter.lastOptions, isNull); // never reached the wire
    });
  });

  group('AgentConfigSyncService.syncImport', () {
    test('conversationId provided — body carries conversation_id', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 1, 'skills': 0, 'mcp_servers': 0},
          'skipped': {'duplicate': 0, 'non_portable': 0},
          'errors': <String>[],
          'portability_warnings': <String>[],
          'timestamp': '2026-06-11T00:00:00Z',
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.syncImport(
        baseUrl: 'http://example.test',
        repoPath: '/workspace/project/OpenHandApp',
        conversationId: 'deadbeef-aaaa-bbbb-cccc-000011112222',
        dryRun: true,
      );

      expect(out, isA<RepoImportOk>());
      expect(adapter.lastOptions!.data, {
        'repo_path': '/workspace/project/OpenHandApp',
        'conversation_id': 'deadbeef-aaaa-bbbb-cccc-000011112222',
        'dry_run': true,
      });
    });

    test('conversationId omitted — body has no conversation_id key', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 0, 'skills': 0, 'mcp_servers': 0},
          'skipped': {'duplicate': 0, 'non_portable': 0},
          'errors': <String>[],
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.syncImport(
        baseUrl: 'http://example.test',
        repoPath: '/tmp/sandbox/manual-path',
      );

      expect(out, isA<RepoImportOk>());
      expect(adapter.lastOptions!.data,
          {'repo_path': '/tmp/sandbox/manual-path', 'dry_run': false});
    });
  });

  group('AgentConfigSyncService.getLastSyncStatus', () {
    test('200 — parses into LastSyncStatusOk', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 1, 'skills': 0, 'mcp_servers': 2},
          'skipped': {'duplicate': 0, 'non_portable': 0},
          'errors': <String>[],
          'portability_warnings': <String>['skills detected (1): persisted'],
          'timestamp': '2026-05-19T20:00:00Z',
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.getLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusOk>());
      final ok = out as LastSyncStatusOk;
      expect(ok.result.syncedMcpServers, 2);
      expect(ok.result.totalSynced, 3);
      expect(ok.result.timestampIso, '2026-05-19T20:00:00Z');
      // The GET path shares _parse with POST — persisted warnings must
      // survive the round-trip so the screen can replay them.
      expect(
        ok.result.portabilityWarnings,
        ['skills detected (1): persisted'],
      );

      expect(adapter.lastOptions!.method, 'GET');
      expect(adapter.lastOptions!.path,
          contains('/api/v1/admin/agent-config/last-sync-status'));
    });

    test('404 — LastSyncStatusNever (no prior sync for user)', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 404));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.getLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusNever>());
    });

    test('401 — LastSyncStatusUnauthorized', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 401));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.getLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusUnauthorized>());
    });
  });

  group('AgentConfigSyncService.clearLastSyncStatus', () {
    test('200 — maps to LastSyncStatusNever (cleared)', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 0},
          'skipped': {'duplicate': 0, 'non_portable': 0},
          'errors': <String>[],
        });
      });
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.clearLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusNever>());
      expect(adapter.lastOptions!.method, 'DELETE');
      expect(adapter.lastOptions!.path,
          contains('/api/v1/admin/agent-config/last-sync-status'));
    });

    test('404 — maps to LastSyncStatusNever (already absent, no-op success)', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 404));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.clearLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusNever>());
    });

    test('405 — maps to LastSyncStatus405LocalClear (old server, NOT an error)', () async {
      // T3.1: when the old server image (pre-v70) returns 405 because the
      // DELETE endpoint is not yet deployed, the client must treat it as a
      // graceful local-only clear — NOT surface "Server replied HTTP 405."
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 405));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.clearLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatus405LocalClear>(),
          reason: 'a 405 from DELETE /last-sync-status must yield a graceful '
              'local-clear result, not LastSyncStatusError');
    });

    test('401 — LastSyncStatusUnauthorized', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 401));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.clearLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusUnauthorized>());
    });

    test('500 — LastSyncStatusError with HTTP code', () async {
      final adapter = _CapturingAdapter(
          (opts) async => _json(<String, Object>{}, status: 500));
      final svc = AgentConfigSyncService(dio: _buildDio(adapter));

      final out = await svc.clearLastSyncStatus(baseUrl: 'http://example.test');
      expect(out, isA<LastSyncStatusError>());
      expect((out as LastSyncStatusError).message, contains('500'));
    });
  });
}
