// Tests for [ServerTranscriptionService] (PRD §3.3, task T8 — the
// real transcription client that replaces the always-empty stub).
//
// Covers:
//   - empty clip → '' WITHOUT any HTTP round-trip (recorder stub /
//     cancelled press shortcut).
//   - 200 { text } → trimmed text.
//   - 200 with missing / non-string text → ''.
//   - 200 with non-Map body → ''.
//   - 401 / 403 → MicButtonException('Sign in again to use voice')
//     (so the controller shows a SnackBar, never discards typed text).
//   - non-2xx → MicButtonException carrying the server detail / code.
//   - DioException (connection error) → MicButtonException (humanized,
//     non-empty) — typed text preserved.
//   - unconfigured baseUrl → MicButtonException, no HTTP call.
//   - wire shape: POST to /api/v1/transcription, multipart audio part,
//     conversation_id / cursor_context included only when supplied.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/mic_button_service.dart';
import 'package:pockethands/services/server_transcription_service.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;
  int callCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    callCount++;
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

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

RecordedClip _clip({
  List<int> bytes = const [1, 2, 3, 4],
  String mime = 'audio/aac',
}) {
  return RecordedClip(
    bytes: Uint8List.fromList(bytes),
    mimeType: mime,
    durationMs: 1200,
  );
}

void main() {
  group('ServerTranscriptionService.transcribe', () {
    test('empty clip → "" with NO network round-trip', () async {
      final adapter = _CapturingAdapter((_) async => _json({'text': 'nope'}));
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      final out = await svc.transcribe(_clip(bytes: const []));

      expect(out, '');
      expect(adapter.callCount, 0, reason: 'empty clip must not POST');
    });

    test('200 { text } → trimmed text', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json({'text': '  git diff HEAD  '}),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      final out = await svc.transcribe(_clip());

      expect(out, 'git diff HEAD');
    });

    test('200 with missing text → ""', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json(<String, Object>{'detectedLanguage': 'en'}),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(await svc.transcribe(_clip()), '');
    });

    test('200 with non-string text → ""', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json(<String, Object>{'text': 42}),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(await svc.transcribe(_clip()), '');
    });

    test('200 with non-Map body → ""', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json(<String>['unexpected', 'list']),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(await svc.transcribe(_clip()), '');
    });

    test('401 → MicButtonException("Sign in again to use voice")', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json({'detail': 'no'}, status: 401),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(
        () => svc.transcribe(_clip()),
        throwsA(
          isA<MicButtonException>().having(
            (e) => e.message,
            'message',
            'Sign in again to use voice',
          ),
        ),
      );
    });

    test('403 → same sign-in MicButtonException', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json({'detail': 'no'}, status: 403),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(
        () => svc.transcribe(_clip()),
        throwsA(
          isA<MicButtonException>().having(
            (e) => e.message,
            'message',
            'Sign in again to use voice',
          ),
        ),
      );
    });

    test('non-2xx surfaces server detail in MicButtonException', () async {
      final adapter = _CapturingAdapter(
        (_) async => _json({'detail': 'audio too long'}, status: 413),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(
        () => svc.transcribe(_clip()),
        throwsA(
          isA<MicButtonException>().having(
            (e) => e.message,
            'message',
            'audio too long',
          ),
        ),
      );
    });

    test('non-2xx without detail falls back to "Transcription failed (N)"',
        () async {
      final adapter = _CapturingAdapter(
        (_) async => _json(<String, Object>{}, status: 500),
      );
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(
        () => svc.transcribe(_clip()),
        throwsA(
          isA<MicButtonException>().having(
            (e) => e.message,
            'message',
            'Transcription failed (500)',
          ),
        ),
      );
    });

    test('connection failure → MicButtonException (non-empty), text kept',
        () async {
      final adapter = _CapturingAdapter((opts) async {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionError,
          error: 'boom',
        );
      });
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      expect(
        () => svc.transcribe(_clip()),
        throwsA(
          isA<MicButtonException>().having(
            (e) => e.message.isNotEmpty,
            'message non-empty',
            isTrue,
          ),
        ),
      );
    });

    test('unconfigured baseUrl → MicButtonException, no HTTP call', () async {
      final adapter = _CapturingAdapter((_) async => _json({'text': 'x'}));
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: '   ',
      );

      expect(() => svc.transcribe(_clip()), throwsA(isA<MicButtonException>()));
      expect(adapter.callCount, 0);
    });

    test('wire shape: POST /api/v1/transcription, multipart with audio',
        () async {
      final adapter = _CapturingAdapter((_) async => _json({'text': 'ok'}));
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
      );

      await svc.transcribe(_clip());

      expect(adapter.lastOptions!.method, 'POST');
      expect(
        adapter.lastOptions!.path,
        contains('/api/v1/transcription'),
      );
      final data = adapter.lastOptions!.data;
      expect(data, isA<FormData>());
      final form = data as FormData;
      expect(
        form.files.map((e) => e.key),
        contains('audio'),
        reason: 'audio part must be present',
      );
      // No optional context fields when none were supplied.
      expect(form.fields.map((e) => e.key), isNot(contains('conversation_id')));
      expect(form.fields.map((e) => e.key), isNot(contains('cursor_context')));
    });

    test('conversation_id + cursor_context included only when supplied',
        () async {
      final adapter = _CapturingAdapter((_) async => _json({'text': 'ok'}));
      final svc = ServerTranscriptionService(
        dio: _buildDio(adapter),
        baseUrl: 'http://example.test',
        conversationId: 'conv-123',
        cursorContext: 'final result = await handleUserAuthCallback(',
      );

      await svc.transcribe(_clip());

      final form = adapter.lastOptions!.data as FormData;
      final fields = {for (final f in form.fields) f.key: f.value};
      expect(fields['conversation_id'], 'conv-123');
      expect(
        fields['cursor_context'],
        'final result = await handleUserAuthCallback(',
      );
    });
  });
}
