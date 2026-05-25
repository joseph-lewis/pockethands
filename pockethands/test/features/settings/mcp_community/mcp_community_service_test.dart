// Unit tests for McpCommunityService. We swap dio's transport for a
// `_FakeAdapter` so requests are captured in-memory and responses
// are programmable — same pattern as `auth_interceptor_test.dart`.
// Asserts on URL shape (per PRD §2.3), HTTP method, and the sealed
// result parsing per status code.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/mcp_community_service.dart';
import 'package:pockethands/features/settings/mcp_community/models/submission_status.dart';

const _baseUrl = 'https://oh.example.com';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  int statusCode = 200;
  dynamic body = const <String, dynamic>{};

  void reply({required int code, dynamic data = const <String, dynamic>{}}) {
    statusCode = code;
    body = data;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = utf8.encode(jsonEncode(body));
    return ResponseBody.fromBytes(
      bytes,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

({Dio dio, _FakeAdapter adapter, McpCommunityService service}) _makeService() {
  final adapter = _FakeAdapter();
  final dio = Dio()..httpClientAdapter = adapter;
  return (
    dio: dio,
    adapter: adapter,
    service: McpCommunityService(dio: dio),
  );
}

Map<String, dynamic> _sampleSubmissionJson({String id = 'sub-1'}) {
  return <String, dynamic>{
    'id': id,
    'name': 'my-mcp',
    'status': 'pending',
    'yaml_body': 'name: my-mcp\n',
    'submitted_at': '2026-05-25T17:00:00Z',
  };
}

void main() {
  group('listMine', () {
    test('hits /api/users/me/mcp-community/submissions with GET', () async {
      final s = _makeService();
      s.adapter.reply(
        code: 200,
        data: <String, dynamic>{
          'submissions': <Map<String, dynamic>>[_sampleSubmissionJson()],
        },
      );
      final result = await s.service.listMine(baseUrl: _baseUrl);
      expect(s.adapter.requests, hasLength(1));
      expect(s.adapter.requests.single.method, 'GET');
      expect(
        s.adapter.requests.single.uri.toString(),
        '$_baseUrl/api/users/me/mcp-community/submissions',
      );
      expect(result, isA<ListSubmissionsOk>());
      final ok = result as ListSubmissionsOk;
      expect(ok.submissions, hasLength(1));
      expect(ok.submissions.single.id, 'sub-1');
      expect(ok.submissions.single.status, SubmissionStatus.pending);
    });

    test('maps 401 → ListSubmissionsUnauthorized', () async {
      final s = _makeService();
      s.adapter.reply(code: 401);
      final result = await s.service.listMine(baseUrl: _baseUrl);
      expect(result, isA<ListSubmissionsUnauthorized>());
    });

    test('maps 403 → ListSubmissionsForbidden', () async {
      final s = _makeService();
      s.adapter.reply(code: 403);
      final result = await s.service.listMine(baseUrl: _baseUrl);
      expect(result, isA<ListSubmissionsForbidden>());
    });

    test('maps 5xx → ListSubmissionsError', () async {
      final s = _makeService();
      s.adapter.reply(code: 503);
      final result = await s.service.listMine(baseUrl: _baseUrl);
      expect(result, isA<ListSubmissionsError>());
    });

    test('rejects a malformed base URL up-front', () async {
      final s = _makeService();
      final result = await s.service.listMine(baseUrl: '   ');
      expect(result, isA<ListSubmissionsError>());
      expect(s.adapter.requests, isEmpty);
    });
  });

  group('getMine', () {
    test('hits /api/users/me/mcp-community/submissions/<id>', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: _sampleSubmissionJson(id: 'abc'));
      final result = await s.service.getMine(baseUrl: _baseUrl, id: 'abc');
      expect(s.adapter.requests.single.method, 'GET');
      expect(
        s.adapter.requests.single.uri.toString(),
        '$_baseUrl/api/users/me/mcp-community/submissions/abc',
      );
      expect(result, isA<GetSubmissionOk>());
      expect((result as GetSubmissionOk).submission.id, 'abc');
    });

    test('maps 404 → GetSubmissionNotFound', () async {
      final s = _makeService();
      s.adapter.reply(code: 404);
      final result = await s.service.getMine(baseUrl: _baseUrl, id: 'x');
      expect(result, isA<GetSubmissionNotFound>());
    });
  });

  group('create', () {
    test('POSTs {yaml_body} to the submissions endpoint', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: _sampleSubmissionJson());
      final result = await s.service.create(
        baseUrl: _baseUrl,
        yamlBody: 'name: my-mcp\n',
      );
      expect(s.adapter.requests.single.method, 'POST');
      expect(
        s.adapter.requests.single.uri.toString(),
        '$_baseUrl/api/users/me/mcp-community/submissions',
      );
      expect(
        s.adapter.requests.single.data,
        <String, dynamic>{'yaml_body': 'name: my-mcp\n'},
      );
      expect(result, isA<CreateSubmissionOk>());
    });

    test('maps 422 → CreateSubmissionValidationFailed with errors', () async {
      final s = _makeService();
      s.adapter.reply(code: 422, data: <String, dynamic>{
        'errors': ['name is required', 'port out of range'],
      });
      final result =
          await s.service.create(baseUrl: _baseUrl, yamlBody: '');
      expect(result, isA<CreateSubmissionValidationFailed>());
      final v = result as CreateSubmissionValidationFailed;
      expect(v.errors, ['name is required', 'port out of range']);
    });

    test('maps 409 → CreateSubmissionNameConflict carrying the name', () async {
      final s = _makeService();
      s.adapter.reply(code: 409, data: <String, dynamic>{'name': 'dup'});
      final result =
          await s.service.create(baseUrl: _baseUrl, yamlBody: '');
      expect(result, isA<CreateSubmissionNameConflict>());
      expect((result as CreateSubmissionNameConflict).name, 'dup');
    });

    test('maps 429 → CreateSubmissionRateLimited', () async {
      final s = _makeService();
      s.adapter.reply(code: 429);
      final result =
          await s.service.create(baseUrl: _baseUrl, yamlBody: '');
      expect(result, isA<CreateSubmissionRateLimited>());
    });

    test('maps 403 → CreateSubmissionForbidden', () async {
      final s = _makeService();
      s.adapter.reply(code: 403);
      final result =
          await s.service.create(baseUrl: _baseUrl, yamlBody: '');
      expect(result, isA<CreateSubmissionForbidden>());
    });
  });

  group('withdraw', () {
    test('DELETEs the user-scoped submission endpoint', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: <String, dynamic>{});
      final result = await s.service.withdraw(
        baseUrl: _baseUrl,
        id: 'sub-1',
      );
      expect(s.adapter.requests.single.method, 'DELETE');
      expect(
        s.adapter.requests.single.uri.toString(),
        '$_baseUrl/api/users/me/mcp-community/submissions/sub-1',
      );
      expect(result, isA<SimpleActionOk>());
    });
  });

  group('listAdmin', () {
    test('hits /api/v1/admin/mcp-community/submissions', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: <String, dynamic>{
        'submissions': <Map<String, dynamic>>[_sampleSubmissionJson()],
      });
      final result = await s.service.listAdmin(baseUrl: _baseUrl);
      expect(
        s.adapter.requests.single.uri.path,
        '/api/v1/admin/mcp-community/submissions',
      );
      expect(result, isA<ListSubmissionsOk>());
    });

    test('passes ?status=<filter> when statusFilter is set', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: <String, dynamic>{
        'submissions': <Map<String, dynamic>>[],
      });
      await s.service.listAdmin(baseUrl: _baseUrl, statusFilter: 'pending');
      expect(
        s.adapter.requests.single.uri.queryParameters['status'],
        'pending',
      );
    });
  });

  group('approve / reject', () {
    test('approve POSTs to /approve with empty body', () async {
      final s = _makeService();
      s.adapter.reply(
        code: 200,
        data: <String, dynamic>{'reconciler_started': true},
      );
      final result = await s.service.approve(baseUrl: _baseUrl, id: 'x');
      expect(s.adapter.requests.single.method, 'POST');
      expect(
        s.adapter.requests.single.uri.path,
        '/api/v1/admin/mcp-community/submissions/x/approve',
      );
      expect(s.adapter.requests.single.data, const <String, dynamic>{});
      expect(result, isA<SimpleActionOk>());
      expect((result as SimpleActionOk).reconcilerStarted, isTrue);
    });

    test('reject POSTs the reason in the body', () async {
      final s = _makeService();
      s.adapter.reply(code: 200, data: <String, dynamic>{});
      final result = await s.service.reject(
        baseUrl: _baseUrl,
        id: 'x',
        reason: 'duplicates an existing MCP',
      );
      expect(s.adapter.requests.single.method, 'POST');
      expect(
        s.adapter.requests.single.uri.path,
        '/api/v1/admin/mcp-community/submissions/x/reject',
      );
      expect(
        s.adapter.requests.single.data,
        <String, dynamic>{'reason': 'duplicates an existing MCP'},
      );
      expect(result, isA<SimpleActionOk>());
    });
  });
}
