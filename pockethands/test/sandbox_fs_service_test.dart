// Tests for [SandboxFsService] (tracker line "@ autocomplete with
// pagination + ignore patterns + cache invalidation").
//
// Covers:
//   - `decodeEntries`: bare list, `{entries:[...]}`, `{files:[...]}`,
//     `{items:[...]}`, `{children:[...]}` envelopes; string rows ending
//     in `/`; map rows with `type:"directory"` / `is_directory:true`;
//     synthesis of full path when row carries only a leaf name.
//   - hasMore decoding (via the public `list` path): explicit
//     `has_more`, `total + offset` envelope, pragmatic full-page
//     fallback, short page → false.
//   - `list`: happy-path (200), 401, 403, 404, 5xx all map to the
//     documented sealed-result types; query params honour the
//     documented contract (`file_path`, `limit`, `offset`).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/sandbox_fs_service.dart';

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

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

void main() {
  group('SandboxFsService.decodeEntries', () {
    test('bare list of strings', () {
      final entries = SandboxFsService.decodeEntries(
        const ['a.txt', 'b/', 'sub/leaf.dart'],
        parent: '/workspace/project/repo',
      );
      expect(entries, hasLength(3));
      expect(entries[0].name, 'a.txt');
      expect(entries[0].path, '/workspace/project/repo/a.txt');
      expect(entries[0].isDirectory, isFalse);

      expect(entries[1].name, 'b');
      expect(entries[1].path, '/workspace/project/repo/b');
      expect(entries[1].isDirectory, isTrue);

      // Strings containing `/` are honoured as full sandbox paths.
      expect(entries[2].name, 'leaf.dart');
      expect(entries[2].path, 'sub/leaf.dart');
      expect(entries[2].isDirectory, isFalse);
    });

    test('{entries: [...]} envelope with map rows', () {
      final entries = SandboxFsService.decodeEntries(
        {
          'entries': [
            {'name': 'src', 'type': 'directory'},
            {'name': 'README.md', 'type': 'file'},
            {'name': 'build', 'is_directory': true},
            {'filename': 'pubspec.yaml'},
          ],
        },
        parent: '/workspace/project/repo',
      );
      expect(entries, hasLength(4));
      expect(entries[0].name, 'src');
      expect(entries[0].isDirectory, isTrue);
      expect(entries[1].isDirectory, isFalse);
      expect(entries[2].name, 'build');
      expect(entries[2].isDirectory, isTrue);
      // `filename` is accepted as an alias for `name`.
      expect(entries[3].name, 'pubspec.yaml');
    });

    test('{files: [...]}, {items: [...]}, {children: [...]} accepted', () {
      for (final key in ['files', 'items', 'children']) {
        final entries = SandboxFsService.decodeEntries(
          {
            key: [
              {'name': 'one'},
            ],
          },
          parent: '/x',
        );
        expect(entries, hasLength(1), reason: 'key=$key');
        expect(entries.single.name, 'one');
      }
    });

    test('explicit path wins over synthesized parent + leaf', () {
      final entries = SandboxFsService.decodeEntries(
        {
          'entries': [
            {'name': 'foo.dart', 'path': '/different/place/foo.dart'},
          ],
        },
        parent: '/workspace/project/repo',
      );
      expect(entries.single.path, '/different/place/foo.dart');
    });

    test('rows missing both name and path are dropped', () {
      final entries = SandboxFsService.decodeEntries(
        {
          'entries': [
            {'random': 1},
            {'name': 'kept'},
          ],
        },
        parent: '/x',
      );
      expect(entries, hasLength(1));
      expect(entries.single.name, 'kept');
    });

    test('null / non-list data → empty', () {
      expect(
        SandboxFsService.decodeEntries(null, parent: '/'),
        isEmpty,
      );
      expect(
        SandboxFsService.decodeEntries(42, parent: '/'),
        isEmpty,
      );
      expect(
        SandboxFsService.decodeEntries(
          {'unrelated': 'value'},
          parent: '/',
        ),
        isEmpty,
      );
    });
  });

  group('SandboxFsService.list', () {
    test('200 happy path — sends file_path/limit/offset, returns Ok',
        () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'entries': [
              {'name': 'lib', 'type': 'directory'},
              {'name': 'README.md'},
            ],
          }));
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example/',
        conversationId: 'conv-1',
        directory: '/workspace/project/repo',
        limit: 50,
        offset: 0,
      );
      expect(result, isA<SandboxFsListOk>());
      final ok = result as SandboxFsListOk;
      expect(ok.entries, hasLength(2));
      expect(ok.entries[0].isDirectory, isTrue);
      // Short page → no more.
      expect(ok.hasMore, isFalse);

      final opts = adapter.lastOptions!;
      expect(opts.uri.path, '/api/v1/conversation/conv-1/file');
      expect(opts.uri.queryParameters['file_path'],
          '/workspace/project/repo');
      expect(opts.uri.queryParameters['limit'], '50');
      expect(opts.uri.queryParameters['offset'], '0');
    });

    test('hasMore: explicit has_more=true wins over page length', () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'has_more': true,
            'entries': [
              {'name': 'a'},
            ],
          }));
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: 'c',
        directory: '/x',
        limit: 50,
      );
      expect((result as SandboxFsListOk).hasMore, isTrue);
    });

    test('hasMore: total+offset envelope', () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'total': 120,
            'offset': 50,
            'entries': List.generate(
              50,
              (i) => {'name': 'f$i'},
            ),
          }));
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: 'c',
        directory: '/x',
        limit: 50,
        offset: 50,
      );
      // offset(50) + returned(50) = 100 < total(120) → more.
      expect((result as SandboxFsListOk).hasMore, isTrue);
    });

    test('hasMore: full page implies maybe-more (fallback)', () async {
      final entries = List.generate(50, (i) => {'name': 'f$i'});
      final adapter =
          _CapturingAdapter((options) async => _json({'entries': entries}));
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: 'c',
        directory: '/x',
        limit: 50,
      );
      expect((result as SandboxFsListOk).hasMore, isTrue);
    });

    test('401 / 403 → SandboxFsListUnauthorized', () async {
      for (final status in [401, 403]) {
        final adapter = _CapturingAdapter(
          (options) async => _json({'detail': 'nope'}, status: status),
        );
        final svc = SandboxFsService(dio: _buildDio(adapter));
        final result = await svc.list(
          baseUrl: 'https://oh.example',
          conversationId: 'c',
          directory: '/',
        );
        expect(result, isA<SandboxFsListUnauthorized>(),
            reason: 'status $status');
      }
    });

    test('404 → SandboxFsListNotFound with server-supplied message',
        () async {
      final adapter = _CapturingAdapter(
        (options) async =>
            _json({'detail': 'no such directory'}, status: 404),
      );
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: 'c',
        directory: '/nope',
      );
      expect(result, isA<SandboxFsListNotFound>());
      expect((result as SandboxFsListNotFound).message, 'no such directory');
    });

    test('5xx → SandboxFsListError', () async {
      final adapter = _CapturingAdapter(
        (options) async => _json({'error': 'boom'}, status: 502),
      );
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: 'c',
        directory: '/x',
      );
      expect(result, isA<SandboxFsListError>());
      expect((result as SandboxFsListError).message, contains('boom'));
    });

    test('empty conversation id → error without HTTP', () async {
      var called = false;
      final adapter = _CapturingAdapter((options) async {
        called = true;
        return _json({});
      });
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: 'https://oh.example',
        conversationId: '   ',
        directory: '/x',
      );
      expect(result, isA<SandboxFsListError>());
      expect(called, isFalse);
    });

    test('unconfigured baseUrl → error without HTTP', () async {
      var called = false;
      final adapter = _CapturingAdapter((options) async {
        called = true;
        return _json({});
      });
      final svc = SandboxFsService(dio: _buildDio(adapter));
      final result = await svc.list(
        baseUrl: '   ',
        conversationId: 'c',
        directory: '/x',
      );
      expect(result, isA<SandboxFsListError>());
      expect(called, isFalse);
    });
  });
}
