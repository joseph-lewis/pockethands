// Gate-3 widget test: in **Ralph mode** the composer surfaces the inline Ralph
// status strip + a "View PRD" affordance once a loop is running; in Agent mode
// it does not (PRD §3.1 / §3.2 step 4).
//
// `_sendRalphMode` (chat_screen.dart) auto-starts a loop on synthesize; the
// strip then "surfaces itself on its next poll" — and View-PRD reveals the
// synthesized PRD on demand, never unprompted. The send mapper
// (composer_send_mode_test), the synthesize HTTP round-trip (ralph_api_test),
// the strip's own affordances (ralph_composer_status_strip_test) and the PRD
// sheet (ralph_prd_sheet_test) are each covered elsewhere; what this file adds
// is the INTEGRATION the bullet names: the strip is shown *because the composer
// is in Ralph mode* and a loop is live, and View-PRD reveals the PRD.
//
// We mount the EXACT gate ChatScreen uses (`composerModeController == ralph`
// → RalphComposerStatusStrip) rather than the whole ChatScreen, so the test is
// deterministic (no chat-event polling timers) while still exercising the real
// strip + real mode provider + real View-PRD path.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/composer_mode.dart';
import 'package:pockethands/features/conversations/ralph_composer_status_strip.dart';
import 'package:pockethands/features/conversations/ralph_prd_sheet.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

// ─── Path-keyed fake HTTP adapter (mirrors ralph_composer_status_strip_test) ──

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
    final keys = _rules.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final k in keys) {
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

Map<String, dynamic> _runningStatusJson() => <String, dynamic>{
      'loop_id': 'conv-1-20260531-174400',
      'status': 'running',
      'iter_current': 3,
      'iter_total_done': 2,
      'iter_total_failed': 0,
      'tracker_done': 2,
      'tracker_total': 7,
      'started_at': '2026-05-31T17:44:00.000Z',
      'last_commit_sha': 'beadfee',
      'last_commit_msg': 'synthesized plan iter 2',
      'runtime_seconds': 120,
    };

/// The EXACT gate ChatScreen uses to surface the strip (chat_screen.dart:
/// `if (composerModeController == ComposerMode.ralph) RalphComposerStatusStrip`).
/// Mounting just this keeps the test free of ChatScreen's event-poll timers.
class _RalphModeStripGate extends ConsumerWidget {
  const _RalphModeStripGate({required this.conversationId});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(composerModeControllerProvider(conversationId));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (mode == ComposerMode.ralph)
          RalphComposerStatusStrip(conversationId: conversationId),
      ],
    );
  }
}

Future<_FakeAdapter> _pumpGate(
  WidgetTester tester, {
  required ComposerMode mode,
}) async {
  const conversationId = 'conv-1';
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(200, _runningStatusJson()))
    ..on('/ralph/prd', _Reply.json(200, <String, dynamic>{
      'project_id': conversationId,
      'prd_markdown': '# Synthesized Plan\n\n- [ ] do the thing\n',
      'prd_title': 'Synthesized Plan',
    }));
  final store = InMemoryComposerModeStore(<String, ComposerMode>{
    'mode:$conversationId': mode,
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        composerModeStoreProvider.overrideWithValue(store),
        ralphStatusTilePollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: _RalphModeStripGate(conversationId: conversationId),
        ),
      ),
    ),
  );
  // Settle the mode controller's async bootstrap + the strip's first poll, then
  // the embedded tile's follow-up poll (mirrors the strip-test double settle).
  await tester.pumpAndSettle();
  await tester.pumpAndSettle();
  return adapter;
}

/// Unmount the tree so the strip's (and embedded tile's) `Timer.periodic`
/// poll timers are cancelled in `dispose()` — otherwise the test framework
/// flags "a Timer is still pending after the widget tree was disposed".
Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Ralph mode shows the strip + View-PRD when a loop is running',
      (tester) async {
    final adapter = await _pumpGate(tester, mode: ComposerMode.ralph);

    // The strip polled /ralph/status and rendered (loop is live).
    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsOneWidget);
    // It reuses RalphStatusTile and shows the Stream / View-PRD / Stop row.
    expect(find.byType(RalphStatusTile), findsOneWidget);
    expect(find.byKey(const ValueKey('ralph-strip-view-prd')), findsOneWidget);

    await _disposeTree(tester);
  });

  testWidgets('Agent mode does NOT mount the strip', (tester) async {
    await _pumpGate(tester, mode: ComposerMode.agent);

    // In the default Agent mode the strip is not mounted at all, so it never
    // polls and never shows a View-PRD affordance.
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsNothing);
    expect(find.byKey(const ValueKey('ralph-strip-view-prd')), findsNothing);
  });

  testWidgets('tapping View-PRD reveals the synthesized PRD (never unprompted)',
      (tester) async {
    final adapter = await _pumpGate(tester, mode: ComposerMode.ralph);

    // PRD is NOT fetched/shown until the explicit View-PRD tap (PRD §3.2 step 4).
    expect(adapter.hit('/ralph/prd', 'GET'), isFalse);
    expect(find.byKey(RalphPrdSheet.sheetKey), findsNothing);

    await tester.tap(find.byKey(const ValueKey('ralph-strip-view-prd')));
    await tester.pumpAndSettle();

    // The sheet opens and lazily fetches + renders the persisted PRD.
    expect(adapter.hit('/ralph/prd', 'GET'), isTrue);
    expect(find.byKey(RalphPrdSheet.sheetKey), findsOneWidget);
    expect(find.byKey(RalphPrdSheet.markdownKey), findsOneWidget);
    expect(find.text('Synthesized Plan'), findsWidgets);

    await _disposeTree(tester);
  });
}
