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
      expect(adapter.lastOptions!.method, 'POST');
      expect(adapter.lastOptions!.path, contains('/api/v1/admin/agent-config/sync'));
      expect(adapter.lastOptions!.data, {'repo_path': '/tmp/repo', 'dry_run': true});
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

  group('AgentConfigSyncService.getLastSyncStatus', () {
    test('200 — parses into LastSyncStatusOk', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'synced': {'rules': 1, 'skills': 0, 'mcp_servers': 2},
          'skipped': {'duplicate': 0, 'non_portable': 0},
          'errors': <String>[],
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
}
