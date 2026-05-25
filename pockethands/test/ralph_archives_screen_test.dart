// Widget tests for T-RP-K3.4 — `lib/screens/ralph_archives_screen.dart`.
//
// Covers the task's exit criteria — "widget test against a 3-archive
// fixture; tap navigates to the progress variant":
//   - The screen fetches `GET /ralph/review` (no `archive=`) on mount
//     and renders one row per archive: slug, tracker N/N, completion
//     timestamp, branch name.
//   - The empty state renders when there are no archives.
//   - A non-2xx `/ralph/review` renders the error state with Retry.
//   - Tapping a row invokes `onOpenArchive` with the tapped archive.
//   - With the default (null) `onOpenArchive`, tapping a row pushes a
//     `RalphProgressScreen` in archive mode — `archiveSlug` set to the
//     tapped slug, which makes the progress screen read
//     `GET /ralph/review?...&archive=<slug>`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/screens/ralph_archives_screen.dart';
import 'package:pockethands/screens/ralph_progress_screen.dart';
import 'package:pockethands/services/ralph_api.dart';

// ─── Scripted fake HTTP adapter ─────────────────────────────────────
//
// `/ralph/review` is one path serving two shapes: the archive LIST
// (no `archive=`) and a progress REPORT (`archive=<slug>`). The adapter
// branches on the `archive` query parameter so a row-tap test can drive
// the real progress-screen fetch too.

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));

  final int statusCode;
  final List<int> bytes;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({required this.listReply, required this.reportReply});

  final _Reply listReply;
  final _Reply reportReply;
  final List<RequestOptions> requests = <RequestOptions>[];

  bool hitList() => requests.any((r) =>
      r.uri.path.endsWith('/ralph/review') &&
      (r.uri.queryParameters['archive'] ?? '').isEmpty);

  bool hitReport(String slug) => requests.any((r) =>
      r.uri.path.endsWith('/ralph/review') &&
      r.uri.queryParameters['archive'] == slug);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final hasArchive =
        (options.uri.queryParameters['archive'] ?? '').isNotEmpty;
    final reply = hasArchive ? reportReply : listReply;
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

// ─── Fixtures ───────────────────────────────────────────────────────

Map<String, dynamic> _archiveJson({
  required String slug,
  required String completedAt,
  int trackerDone = 18,
  int trackerTotal = 18,
  required String branch,
}) =>
    <String, dynamic>{
      'slug': slug,
      'completed_at': completedAt,
      'tracker_done': trackerDone,
      'tracker_total': trackerTotal,
      'branch': branch,
    };

Map<String, dynamic> _archiveListJson(List<Map<String, dynamic>> archives) =>
    <String, dynamic>{
      'project_id': 'openhandapp',
      'archives': archives,
    };

final List<Map<String, dynamic>> _threeArchives = <Map<String, dynamic>>[
  _archiveJson(
    slug: 'auth-refactor',
    completedAt: '2026-05-20T08:14:22Z',
    branch: 'ralph/20260519-2200-auth-refactor',
  ),
  _archiveJson(
    slug: 'billing-stripe-webhooks',
    completedAt: '2026-05-20T11:03:45Z',
    trackerDone: 14,
    trackerTotal: 14,
    branch: 'ralph/20260520-0815-billing-stripe-webhooks',
  ),
  _archiveJson(
    slug: 'fcm-push-notifications',
    completedAt: '2026-05-21T02:41:09Z',
    trackerDone: 9,
    trackerTotal: 11,
    branch: 'ralph/20260521-0100-fcm-push',
  ),
];

/// A minimal `/progress`-shaped report for the `archive=<slug>` fetch.
const Map<String, dynamic> _reportJson = <String, dynamic>{
  'loop_id': 'openhandapp-archive',
  'header': <String, dynamic>{
    'project': 'openhandapp',
    'branch': 'ralph/20260519-2200-auth-refactor',
    'runner_kind': 'claude-tmux',
    'current_state': 'completed',
  },
  'progress': <String, dynamic>{
    'tasks_done': 18,
    'tasks_total': 18,
    'iters_run': 24,
  },
  'loop_status': <String, dynamic>{
    'pid_alive': false,
    'stop_file_present': false,
  },
  'commits': <Map<String, dynamic>>[],
};

Future<_FakeAdapter> _pump(
  WidgetTester tester, {
  required Map<String, dynamic> listJson,
  int listStatusCode = 200,
  void Function(BuildContext, RalphArchive)? onOpenArchive,
}) async {
  final adapter = _FakeAdapter(
    listReply: _Reply.json(listStatusCode, listJson),
    reportReply: _Reply.json(200, _reportJson),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      ],
      child: MaterialApp(
        home: RalphArchivesScreen(
          projectId: 'openhandapp',
          title: 'openhandapp',
          onOpenArchive: onOpenArchive,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('renders the archive list from a 3-archive fixture',
      (tester) async {
    final adapter =
        await _pump(tester, listJson: _archiveListJson(_threeArchives));

    expect(adapter.hitList(), isTrue);
    expect(find.byKey(const Key('ralph-archives-list')), findsOneWidget);

    // One row per archive, each with slug + branch + tracker count.
    expect(find.text('auth-refactor'), findsOneWidget);
    expect(find.text('billing-stripe-webhooks'), findsOneWidget);
    expect(find.text('fcm-push-notifications'), findsOneWidget);
    expect(find.text('ralph/20260519-2200-auth-refactor'), findsOneWidget);
    expect(find.textContaining('18/18 tasks'), findsOneWidget);
    expect(find.textContaining('14/14 tasks'), findsOneWidget);
    expect(find.textContaining('9/11 tasks'), findsOneWidget);
    // The completion timestamp is rendered on every row.
    expect(find.textContaining('completed'), findsNWidgets(3));
  });

  testWidgets('renders the empty state when there are no archives',
      (tester) async {
    await _pump(tester,
        listJson: _archiveListJson(const <Map<String, dynamic>>[]));
    expect(find.byKey(const Key('ralph-archives-empty')), findsOneWidget);
    expect(find.textContaining('No archives yet'), findsOneWidget);
    expect(find.byKey(const Key('ralph-archives-list')), findsNothing);
  });

  testWidgets('renders the error state on a non-2xx /ralph/review',
      (tester) async {
    await _pump(
      tester,
      listJson: const <String, dynamic>{'detail': 'no project'},
      listStatusCode: 404,
    );
    expect(find.byKey(const Key('ralph-archives-error')), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('tapping a row invokes onOpenArchive with that archive',
      (tester) async {
    RalphArchive? opened;
    await _pump(
      tester,
      listJson: _archiveListJson(_threeArchives),
      onOpenArchive: (_, archive) => opened = archive,
    );

    await tester.tap(
        find.byKey(const Key('ralph-archives-row-billing-stripe-webhooks')));
    await tester.pumpAndSettle();

    expect(opened, isNotNull);
    expect(opened!.slug, 'billing-stripe-webhooks');
    expect(opened!.branch, 'ralph/20260520-0815-billing-stripe-webhooks');
  });

  testWidgets('default row tap navigates to the progress-screen variant',
      (tester) async {
    final adapter =
        await _pump(tester, listJson: _archiveListJson(_threeArchives));

    await tester
        .tap(find.byKey(const Key('ralph-archives-row-auth-refactor')));
    await tester.pumpAndSettle();

    // The archive-mode progress screen is now on top, and it fetched
    // its report via `GET /ralph/review?archive=auth-refactor`.
    final progress = tester.widget<RalphProgressScreen>(
        find.byType(RalphProgressScreen));
    expect(progress.archiveSlug, 'auth-refactor');
    expect(progress.projectId, 'openhandapp');
    expect(adapter.hitReport('auth-refactor'), isTrue);
  });
}
