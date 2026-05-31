// Widget tests for the "View PRD" markdown sheet
// (lib/features/conversations/ralph_prd_sheet.dart, PRD §3.2 step 4 / Phase 3).
//
// Covers:
//   - initialMarkdown path: renders the supplied PRD without any network hit.
//   - fetch path: lazily GETs `/ralph/prd` and renders the persisted PRD.
//   - 404 path: shows the friendly "still being written" message + Retry.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/ralph_prd_sheet.dart';

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));
  final int statusCode;
  final List<int> bytes;
}

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final Map<String, _Reply> _rules = <String, _Reply>{};

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  bool hit(String suffix, String method) => requests.any(
        (r) => r.uri.path.endsWith(suffix) && r.method == method,
      );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    _Reply? reply;
    for (final k in _rules.keys) {
      if (options.uri.path.endsWith(k)) {
        reply = _rules[k];
        break;
      }
    }
    reply ??= _Reply.json(200, const <String, Object>{});
    return ResponseBody.fromBytes(
      reply.bytes,
      reply.statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _pump(WidgetTester tester, _FakeAdapter adapter, Widget body) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      ],
      child: MaterialApp(home: Scaffold(body: body)),
    ),
  );
}

void main() {
  testWidgets('initialMarkdown renders without a network fetch',
      (tester) async {
    final adapter = _FakeAdapter();
    await _pump(
      tester,
      adapter,
      const RalphPrdSheet(
        projectId: 'conv-1',
        initialMarkdown: '# My Plan\n\n- [ ] do the thing\n',
        initialTitle: 'My Plan',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(RalphPrdSheet.sheetKey), findsOneWidget);
    expect(find.byKey(RalphPrdSheet.markdownKey), findsOneWidget);
    expect(find.byType(MarkdownBody), findsOneWidget);
    // No PRD fetch when the text was supplied up front.
    expect(adapter.hit('/ralph/prd', 'GET'), isFalse);
    // "My Plan" shows in the header AND as the rendered H1.
    expect(find.text('My Plan'), findsWidgets);
  });

  testWidgets('with no initial text, fetches GET /ralph/prd and renders it',
      (tester) async {
    final adapter = _FakeAdapter()
      ..on('/ralph/prd', _Reply.json(200, <String, dynamic>{
        'project_id': 'conv-1',
        'prd_markdown': '# Fetched Plan\n\n- [ ] task\n',
        'prd_title': 'Fetched Plan',
      }));
    await _pump(
      tester,
      adapter,
      const RalphPrdSheet(projectId: 'conv-1'),
    );
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/prd', 'GET'), isTrue);
    expect(find.byKey(RalphPrdSheet.markdownKey), findsOneWidget);
    expect(find.text('Fetched Plan'), findsWidgets);
  });

  testWidgets('a 404 shows the friendly still-drafting message + Retry',
      (tester) async {
    final adapter = _FakeAdapter()
      ..on('/ralph/prd',
          _Reply.json(404, <String, dynamic>{'detail': 'no PRD persisted'}));
    await _pump(
      tester,
      adapter,
      const RalphPrdSheet(projectId: 'conv-1'),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('ralph-prd-sheet-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('ralph-prd-sheet-retry')), findsOneWidget);
    expect(find.byKey(RalphPrdSheet.markdownKey), findsNothing);
  });
}
