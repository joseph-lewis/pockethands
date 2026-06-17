// Tests for AgentConfigSyncService.previewRepoConfig — the per-project
// "Project Configs" view's data source. Verifies the client maps the server's
// `/repo-preview` JSON into RepoConfigPreview, and that the HTTP status →
// sealed-result mapping is correct (401 vs 403-provider vs error).
//
// Uses a canned Dio adapter — no network.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_service.dart';

const String _server = 'https://server.example.com';

class _CannedAdapter implements HttpClientAdapter {
  _CannedAdapter(this.body, {this.statusCode = 200});
  final Object body;
  final int statusCode;
  RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

AgentConfigSyncService _serviceWith(_CannedAdapter a) {
  final dio = Dio(BaseOptions(baseUrl: _server));
  dio.httpClientAdapter = a;
  return AgentConfigSyncService(dio: dio);
}

void main() {
  group('previewRepoConfig', () {
    test('maps a full preview body into RepoConfigPreview', () async {
      final adapter = _CannedAdapter(<String, Object?>{
        'repo': 'acme/app',
        'provider': 'github',
        'rules': ['style', 'security'],
        'skills': ['playwright-cli'],
        'mcp_servers': ['remote-ok'],
        'non_portable_mcp': ['local-bad'],
        'system_prompt_fragments': ['AGENTS.md'],
        'notes': ['skills detected (1): playwright-cli — …'],
        'error': null,
      });
      final service = _serviceWith(adapter);

      final r = await service.previewRepoConfig(
        baseUrl: _server,
        repo: 'acme/app',
        provider: 'github',
      );

      expect(r, isA<RepoConfigPreviewOk>());
      final p = (r as RepoConfigPreviewOk).preview;
      expect(p.repo, 'acme/app');
      expect(p.rules, ['style', 'security']);
      expect(p.skills, ['playwright-cli']);
      expect(p.mcpServers, ['remote-ok']);
      expect(p.nonPortableMcp, ['local-bad']);
      expect(p.systemPromptFragments, ['AGENTS.md']);
      expect(p.notes.single, contains('skills detected'));
      expect(p.error, isNull);
      expect(p.isEmpty, isFalse);
      expect(p.portableCount, 3); // 2 rules + 1 mcp

      // It sent repo + provider as query params.
      expect(adapter.lastRequest!.queryParameters['repo'], 'acme/app');
      expect(adapter.lastRequest!.queryParameters['provider'], 'github');
    });

    test('empty body → isEmpty preview (no error)', () async {
      final adapter = _CannedAdapter(<String, Object?>{
        'repo': 'x/bare',
        'provider': 'github',
        'rules': <String>[],
        'skills': <String>[],
        'mcp_servers': <String>[],
        'non_portable_mcp': <String>[],
        'system_prompt_fragments': <String>[],
        'notes': <String>[],
        'error': null,
      });
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: 'x/bare',
        provider: 'github',
      );
      final p = (r as RepoConfigPreviewOk).preview;
      expect(p.isEmpty, isTrue);
      expect(p.error, isNull);
    });

    test('per-repo error string survives into preview.error (still Ok 200)',
        () async {
      final adapter = _CannedAdapter(<String, Object?>{
        'repo': 'x/private',
        'provider': 'github',
        'rules': <String>[],
        'skills': <String>[],
        'mcp_servers': <String>[],
        'non_portable_mcp': <String>[],
        'system_prompt_fragments': <String>[],
        'notes': <String>[],
        'error': "Your git token can't read this repo.",
      });
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: 'x/private',
        provider: 'github',
      );
      final p = (r as RepoConfigPreviewOk).preview;
      expect(p.error, "Your git token can't read this repo.");
    });

    test('401 → Unauthorized', () async {
      final adapter = _CannedAdapter(
        <String, Object?>{'detail': 'Missing user identity'},
        statusCode: 401,
      );
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: 'a/b',
        provider: 'github',
      );
      expect(r, isA<RepoConfigPreviewUnauthorized>());
    });

    test('403 → ProviderNotConnected with detail', () async {
      final adapter = _CannedAdapter(
        <String, Object?>{'detail': 'Git provider token required (such as GitHub).'},
        statusCode: 403,
      );
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: 'a/b',
        provider: 'github',
      );
      expect(r, isA<RepoConfigPreviewProviderNotConnected>());
      expect(
        (r as RepoConfigPreviewProviderNotConnected).message,
        contains('Git provider token required'),
      );
    });

    test('500 → Error with server detail', () async {
      final adapter = _CannedAdapter(
        <String, Object?>{'detail': 'boom'},
        statusCode: 500,
      );
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: 'a/b',
        provider: 'github',
      );
      expect(r, isA<RepoConfigPreviewError>());
      expect((r as RepoConfigPreviewError).message, 'boom');
    });

    test('empty repo name short-circuits without a request', () async {
      final adapter = _CannedAdapter(const <String, Object?>{});
      final r = await _serviceWith(adapter).previewRepoConfig(
        baseUrl: _server,
        repo: '   ',
        provider: 'github',
      );
      expect(r, isA<RepoConfigPreviewError>());
      expect(adapter.lastRequest, isNull);
    });
  });
}
