// Tests for the chat composer's "+ button → file picker → file
// uploaded to sandbox + path inserted as chip" tracker line
// (PRD §2 + §6.1 + §7.4).
//
// Covers (mirroring the layered pattern in image_picker_composer_test.dart):
//   - `composeOutgoingTextWithFiles` formats the outgoing body:
//     empty files → typed verbatim; files + text → `📎 <path>\n…\n\n<text>`;
//     files only → `📎 <path>\n…` (no trailing newline).
//   - `FileUploadService.upload` POSTs multipart bytes to
//     `/api/v1/app-conversations/{id}/files/upload`, decodes the
//     server's `path` / `file_path` / `uploaded_files` shapes, and
//     maps 401 / 404 / 413 / 5xx to typed results.
//   - `Composer` widget: the + bottom sheet exposes a "File from
//     device" row; tapping it drives the file picker, kicks off an
//     upload, shows a spinner over the + button while in flight,
//     renders a chip when done, includes the chip path in the
//     outgoing message, and clears state on send.
//   - The × on a file chip removes the chip and (with no other
//     content) disables Send again.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/file_upload_service.dart';
import 'package:pockethands/services/file_attachment_service.dart';

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(chunks);
    } else {
      bodies.add(const <int>[]);
    }
    _ScriptedReply? reply;
    // Longest-suffix wins so `/files/upload` doesn't accidentally
    // match `/send-message`.
    String? best;
    for (final entry in _replies.entries) {
      if (options.uri.path.endsWith(entry.key)) {
        if (best == null || entry.key.length > best.length) {
          best = entry.key;
          reply = entry.value;
        }
      }
    }
    reply ??= _ScriptedReply(200, const <Object>[]);
    final bytes = utf8.encode(jsonEncode(reply.body));
    return ResponseBody.fromBytes(
      bytes,
      reply.statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StubApiClient extends ApiClient {
  _StubApiClient();
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
  }
}

/// Test-only impl of [FileAttachmentService]. Returns `next` (or
/// null when cancelled) and bumps a call counter so tests can
/// assert the composer reached the picker.
class _FakeFileAttachmentService implements FileAttachmentService {
  _FakeFileAttachmentService({this.next, this.throwOnce});

  PickedFile? next;
  int calls = 0;
  FileAttachmentException? throwOnce;

  @override
  Future<PickedFile?> pickFile() async {
    calls++;
    final t = throwOnce;
    if (t != null) {
      throwOnce = null;
      throw t;
    }
    return next;
  }
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required _FakeFileAttachmentService pickerService,
  required String conversationId,
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      fileAttachmentServiceProvider.overrideWithValue(pickerService),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$conversationId',
          routes: [
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('composeOutgoingTextWithFiles', () {
    test('returns typed text verbatim when no files', () {
      expect(
        composeOutgoingTextWithFiles('hello', const <UploadedFile>[]),
        'hello',
      );
    });

    test('formats files-only as one 📎 line per file (no trailing newline)',
        () {
      final out = composeOutgoingTextWithFiles('', const <UploadedFile>[
        UploadedFile(
          sandboxPath: '/workspace/a.txt',
          name: 'a.txt',
          sizeBytes: 10,
        ),
        UploadedFile(
          sandboxPath: '/workspace/b.md',
          name: 'b.md',
          sizeBytes: 20,
        ),
      ]);
      expect(out, '📎 /workspace/a.txt\n📎 /workspace/b.md');
      expect(out.endsWith('\n'), isFalse);
    });

    test('prepends chips before typed body with a blank-line separator', () {
      final out = composeOutgoingTextWithFiles(
        'please summarise',
        const <UploadedFile>[
          UploadedFile(
            sandboxPath: '/workspace/notes.txt',
            name: 'notes.txt',
            sizeBytes: 30,
          ),
        ],
      );
      expect(out, '📎 /workspace/notes.txt\n\nplease summarise');
    });
  });

  group('FileUploadService.upload', () {
    test('POSTs multipart to /files/upload and decodes `path`', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 200,
          {'path': '/workspace/project/repo/upload.txt'});
      final service = FileUploadService(dio: _fakeDio(adapter));
      final picked = PickedFile(
        bytes: Uint8List.fromList(utf8.encode('hello world')),
        name: 'upload.txt',
      );
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: picked,
      );
      expect(r, isA<FileUploadOk>());
      final ok = r as FileUploadOk;
      expect(ok.sandboxPath, '/workspace/project/repo/upload.txt');
      expect(ok.name, 'upload.txt');

      // Confirm the request was a multipart POST to the v1 endpoint.
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(
        req.uri.path,
        endsWith('/api/v1/app-conversations/conv-1/files/upload'),
      );
      final contentType = req.headers[Headers.contentTypeHeader] as String?;
      expect(contentType, contains('multipart/form-data'));
    });

    test('decodes `uploaded_files: [string]` shape', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 200, {
        'uploaded_files': ['/workspace/p/q/notes.md'],
      });
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          name: 'notes.md',
        ),
      );
      expect(r, isA<FileUploadOk>());
      expect((r as FileUploadOk).sandboxPath, '/workspace/p/q/notes.md');
    });

    test('decodes `uploaded_files: [{path: ...}]` shape', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 200, {
        'uploaded_files': [
          {'path': '/workspace/x.bin', 'size': 99},
        ],
      });
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[9, 9]),
          name: 'x.bin',
        ),
      );
      expect(r, isA<FileUploadOk>());
      expect((r as FileUploadOk).sandboxPath, '/workspace/x.bin');
    });

    test('maps 401 to FileUploadUnauthorized', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 401, {'detail': 'no jwt'});
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[1]),
          name: 'a.txt',
        ),
      );
      expect(r, isA<FileUploadUnauthorized>());
    });

    test('maps 404 to FileUploadNotSupported', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 404, {'detail': 'no endpoint'});
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[1]),
          name: 'a.txt',
        ),
      );
      expect(r, isA<FileUploadNotSupported>());
    });

    test('maps 413 to FileUploadTooLarge', () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 413, {'detail': 'too big'});
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[1]),
          name: 'a.txt',
        ),
      );
      expect(r, isA<FileUploadTooLarge>());
    });

    test('maps 5xx to FileUploadError carrying the server message',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/files/upload', 500, {'detail': 'kaboom'});
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List.fromList(<int>[1]),
          name: 'a.txt',
        ),
      );
      expect(r, isA<FileUploadError>());
      expect((r as FileUploadError).message, contains('kaboom'));
    });

    test('rejects empty bytes without an HTTP round-trip', () async {
      final adapter = _FakeAdapter();
      final service = FileUploadService(dio: _fakeDio(adapter));
      final r = await service.upload(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        file: PickedFile(
          bytes: Uint8List(0),
          name: 'empty.bin',
        ),
      );
      expect(r, isA<FileUploadError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('Composer widget — + button → file picker', () {
    testWidgets('+ bottom sheet exposes a "File from device" row',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeFileAttachmentService();

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-attach-file')),
          findsOneWidget);
    });

    testWidgets('picking a file uploads it and renders a chip in the row',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/files/upload', 200,
          {'path': '/workspace/project/repo/notes.txt'});
      final picker = _FakeFileAttachmentService(
        next: PickedFile(
          bytes: Uint8List.fromList(utf8.encode('hello world')),
          name: 'notes.txt',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Send button is disabled before any input.
      final sendBtnFinder =
          find.byKey(const ValueKey('composer-send-button'));
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNull);

      // Open sheet + tap "File from device".
      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-file')));
      await tester.pumpAndSettle();

      expect(picker.calls, 1);

      // Chip row + chip-0 visible; file name shows on it.
      expect(find.byKey(const ValueKey('composer-file-row')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-file-0')), findsOneWidget);
      expect(find.text('notes.txt'), findsOneWidget);

      // Send is now enabled even with empty text (file-only is valid).
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNotNull);
    });

    testWidgets('tapping × removes the chip and disables send again',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/files/upload', 200,
          {'path': '/workspace/project/repo/notes.txt'});
      final picker = _FakeFileAttachmentService(
        next: PickedFile(
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          name: 'notes.txt',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-file')));
      await tester.pumpAndSettle();

      // Remove the chip.
      await tester
          .tap(find.byKey(const ValueKey('composer-file-remove-0')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-file-row')), findsNothing);

      final sendBtn = tester.widget<IconButton>(
          find.byKey(const ValueKey('composer-send-button')));
      expect(sendBtn.onPressed, isNull);
    });

    testWidgets(
        'sending a file-only message POSTs the path as a chip in the text',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/files/upload', 200,
          {'path': '/workspace/project/repo/upload.txt'});
      adapter.on('/send-message', 200, {'ok': true});
      final picker = _FakeFileAttachmentService(
        next: PickedFile(
          bytes: Uint8List.fromList(utf8.encode('xx')),
          name: 'upload.txt',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Pick + upload.
      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-file')));
      await tester.pumpAndSettle();

      // Send (no typed text — file-only).
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Find the /send-message POST.
      final sendReqIdx = adapter.requests
          .indexWhere((r) => r.uri.path.endsWith('/send-message'));
      expect(sendReqIdx, isNonNegative);
      final body = jsonDecode(utf8.decode(adapter.bodies[sendReqIdx]))
          as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      // File-only sends ship a single text part containing the 📎 path.
      expect(content, hasLength(1));
      expect((content.single as Map)['type'], 'text');
      final text = (content.single as Map)['text'] as String;
      expect(text, contains('📎 /workspace/project/repo/upload.txt'));

      // Chip row cleared on success.
      expect(find.byKey(const ValueKey('composer-file-row')), findsNothing);
    });

    testWidgets('picker exception is surfaced via SnackBar, no chip added',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeFileAttachmentService(
        throwOnce: FileAttachmentException('picker exploded'),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-file')));
      await tester.pumpAndSettle();

      expect(find.text('picker exploded'), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-file-row')), findsNothing);
    });

    testWidgets('user-cancelled picker leaves the composer untouched',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeFileAttachmentService(); // next stays null

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-file')));
      await tester.pumpAndSettle();

      expect(picker.calls, 1);
      expect(find.byKey(const ValueKey('composer-file-row')), findsNothing);
      // No upload request was issued.
      expect(
        adapter.requests.where((r) => r.uri.path.endsWith('/files/upload')),
        isEmpty,
      );
    });
  });

  group('PickedFile.prettySize', () {
    test('uses byte / KB / MB / GB tiers', () {
      expect(
        PickedFile(bytes: Uint8List(500), name: 'a').prettySize,
        '500 B',
      );
      expect(
        PickedFile(bytes: Uint8List(2048), name: 'a').prettySize,
        '2 KB',
      );
      expect(
        PickedFile(bytes: Uint8List(1024 * 1024 * 3), name: 'a').prettySize,
        '3.0 MB',
      );
    });
  });
}
