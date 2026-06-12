// Tests for [GitBranchesService.search] — specifically that the parser accepts
// every envelope shape the server might use, and maps status codes correctly.
//
// The motivating bug (2026-06-04): the DEPLOYED OpenHands
// `/git/branches/search` returns the paginated
// `{"items": [{"name": …}], "next_page_id": …}` shape, but the parser only knew
// about a bare array and `{"branches": [...]}`. Result: the chat app-bar branch
// picker (Issue 9) opened, the server returned a full branch list, and the
// client SILENTLY dropped every branch — showing only the free-text fallback.
// These tests lock in `items` parsing so that regression can't return.
//
// Strategy mirrors test/services/git_ops_api_test.dart: a fake HttpClientAdapter
// under a fresh Dio so the production validateStatus + decode + parse path runs.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/git_branches_service.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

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

const String _baseUrl = 'http://example.test';

GitBranchesService _service(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return GitBranchesService(dio: dio);
}

void main() {
  group('GitBranchesService.search — envelope parsing', () {
    test('parses the live {"items": [{name, commit_sha}]} envelope', () async {
      // Verbatim from the deployed server for joseph-lewis/gocode-sync.
      final adapter = _FakeAdapter((_) async => _json({
            'items': [
              {
                'name': 'master',
                'commit_sha': '803c184',
                'protected': false,
              },
              {
                'name': 'openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ',
                'commit_sha': 'ee08963',
                'protected': false,
              },
            ],
            'next_page_id': null,
          }));
      final result = await _service(adapter).search(
        baseUrl: _baseUrl,
        repository: 'joseph-lewis/gocode-sync',
        provider: 'github',
        query: '',
      );
      expect(result, isA<GitBranchesOk>());
      expect((result as GitBranchesOk).branches, <String>[
        'master',
        'openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ',
      ]);
    });

    test('still parses a bare array of strings', () async {
      final adapter = _FakeAdapter((_) async => _json(['main', 'dev']));
      final result = await _service(adapter)
          .search(baseUrl: _baseUrl, repository: 'a/b', provider: 'github', query: '');
      expect((result as GitBranchesOk).branches, <String>['main', 'dev']);
    });

    test('still parses a {"branches": [...]} envelope', () async {
      final adapter = _FakeAdapter((_) async => _json({
            'branches': ['main', {'name': 'release'}],
          }));
      final result = await _service(adapter)
          .search(baseUrl: _baseUrl, repository: 'a/b', provider: 'github', query: '');
      expect((result as GitBranchesOk).branches, <String>['main', 'release']);
    });

    test('always sends the (possibly empty) query param', () async {
      final adapter = _FakeAdapter((_) async => _json({'items': []}));
      await _service(adapter)
          .search(baseUrl: _baseUrl, repository: 'a/b', provider: 'github', query: '');
      expect(adapter.lastOptions!.uri.queryParameters['query'], '');
    });

    test('401 maps to GitBranchesUnauthorized', () async {
      final adapter =
          _FakeAdapter((_) async => _json({'detail': 'no'}, status: 401));
      final result = await _service(adapter)
          .search(baseUrl: _baseUrl, repository: 'a/b', provider: 'github', query: '');
      expect(result, isA<GitBranchesUnauthorized>());
    });

    test('422 maps to a soft GitBranchesError (free-text fallback)', () async {
      final adapter =
          _FakeAdapter((_) async => _json({'detail': 'bad'}, status: 422));
      final result = await _service(adapter)
          .search(baseUrl: _baseUrl, repository: 'a/b', provider: 'github', query: '');
      expect(result, isA<GitBranchesError>());
    });
  });
}
