// Regression tests for [AnswerRoundService.submit] — the client half of the
// agent-question → user-answer flow (PRD §2.2 acceptance: "Answering still
// works exactly as before — no regression to submit / optimistic echo /
// 401-403-404 handling").
//
// Deliverable 2 (questions polish) only touched chat-scroll + a pending-question
// indicator; it deliberately did NOT rebuild the answer system. These tests lock
// in the status-code → typed-result mapping the inline [QuestionCard] depends on,
// so the polish work can't silently break answering:
//   - 2xx  → AnswerRoundOk        (card locks, summary is echoed optimistically),
//   - 401  → AnswerRoundUnauthorized (card stops spinning; interceptor bounces),
//   - 403  → AnswerRoundFailure   ("can no longer be answered from here"),
//   - 404  → AnswerRoundFailure   ("no longer awaiting an answer"),
//   - 5xx  → AnswerRoundFailure   ("HTTP 500"),
//   - net  → AnswerRoundFailure   (humanized connection error).
// It also asserts the wire payload (schema/round_id/answers) and the path the
// POST lands on, since the success branch is what triggers the optimistic echo.
//
// Strategy mirrors test/features/conversations/git_branches_service_test.dart: a
// fake HttpClientAdapter under a fresh Dio so the production validateStatus +
// status-mapping path runs end-to-end.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/answer_round_service.dart';
import 'package:pockethands/services/structured_questions.dart';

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
const String _conversationId = 'conv-123';

AnswerRoundService _service(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return AnswerRoundService(dio: dio);
}

AnswerRound _answer() => const AnswerRound(
      roundId: 'qr_1',
      answers: <Answer>[
        Answer(questionId: 'q1', selectedOptionIds: <String>['o2']),
      ],
    );

Future<AnswerRoundResult> _submitWith(_FakeAdapter adapter) {
  return _service(adapter).submit(
    baseUrl: _baseUrl,
    conversationId: _conversationId,
    answer: _answer(),
  );
}

void main() {
  group('AnswerRoundService.submit — status-code mapping', () {
    test('2xx → AnswerRoundOk, and posts the wire payload to the right path',
        () async {
      final adapter = _FakeAdapter((_) async => _json(<String, dynamic>{
            'status': 'ok',
          }));
      final result = await _submitWith(adapter);

      expect(result, isA<AnswerRoundOk>());

      // The POST must land on the conversation-scoped answer-round route…
      final opts = adapter.lastOptions!;
      expect(opts.method, 'POST');
      expect(
        opts.uri.path,
        '/api/v1/conversation/$_conversationId/answer-round',
      );

      // …carrying the `pockethands.answer.v1` body the server correlates by
      // round_id. (The success branch is what drives the optimistic echo, so
      // an intact payload here == answering "works exactly as before".)
      final body = opts.data as Map<String, dynamic>;
      expect(body['schema'], kAnswerRoundSchema);
      expect(body['round_id'], 'qr_1');
      final answers = body['answers'] as List<dynamic>;
      expect(answers, hasLength(1));
      expect((answers.first as Map)['question_id'], 'q1');
      expect((answers.first as Map)['selected_option_ids'], <String>['o2']);
    });

    test('201 is also accepted as success', () async {
      final adapter = _FakeAdapter(
        (_) async => _json(<String, dynamic>{'status': 'created'}, status: 201),
      );
      expect(await _submitWith(adapter), isA<AnswerRoundOk>());
    });

    test('401 → AnswerRoundUnauthorized', () async {
      final adapter = _FakeAdapter(
        (_) async => _json(<String, dynamic>{'detail': 'nope'}, status: 401),
      );
      expect(await _submitWith(adapter), isA<AnswerRoundUnauthorized>());
    });

    test('403 → AnswerRoundFailure with the "answered from here" message',
        () async {
      final adapter = _FakeAdapter(
        (_) async => _json(<String, dynamic>{'detail': 'forbidden'},
            status: 403),
      );
      final result = await _submitWith(adapter);
      expect(result, isA<AnswerRoundFailure>());
      expect(
        (result as AnswerRoundFailure).message,
        contains('can no longer be answered'),
      );
    });

    test('404 → AnswerRoundFailure with the "no longer awaiting" message',
        () async {
      final adapter = _FakeAdapter(
        (_) async => _json(<String, dynamic>{'detail': 'gone'}, status: 404),
      );
      final result = await _submitWith(adapter);
      expect(result, isA<AnswerRoundFailure>());
      expect(
        (result as AnswerRoundFailure).message,
        contains('no longer awaiting an answer'),
      );
    });

    test('5xx → AnswerRoundFailure carrying the HTTP code', () async {
      final adapter = _FakeAdapter(
        (_) async => _json(<String, dynamic>{'detail': 'boom'}, status: 500),
      );
      final result = await _submitWith(adapter);
      expect(result, isA<AnswerRoundFailure>());
      expect((result as AnswerRoundFailure).message, contains('500'));
    });
  });

  group('AnswerRoundService.submit — transport + guards', () {
    test('a connection error is humanized into AnswerRoundFailure', () async {
      final adapter = _FakeAdapter(
        (options) async => throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ),
      );
      final result = await _submitWith(adapter);
      expect(result, isA<AnswerRoundFailure>());
      expect(
        (result as AnswerRoundFailure).message,
        contains('Could not reach the server'),
      );
    });

    test('an empty conversation id fails fast without hitting the network',
        () async {
      final adapter = _FakeAdapter((_) async {
        fail('network must not be touched for an empty conversation id');
      });
      final result = await _service(adapter).submit(
        baseUrl: _baseUrl,
        conversationId: '   ',
        answer: _answer(),
      );
      expect(result, isA<AnswerRoundFailure>());
      expect(adapter.lastOptions, isNull);
    });

    test('an unconfigured base url fails fast without hitting the network',
        () async {
      final adapter = _FakeAdapter((_) async {
        fail('network must not be touched for an unconfigured base url');
      });
      final result = await _service(adapter).submit(
        baseUrl: '   ',
        conversationId: _conversationId,
        answer: _answer(),
      );
      expect(result, isA<AnswerRoundFailure>());
      expect(adapter.lastOptions, isNull);
    });
  });
}
