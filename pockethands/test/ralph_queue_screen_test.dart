// Widget tests for T-RP-K3.3 — `lib/screens/ralph_queue_screen.dart`.
//
// Covers the task's exit criteria — "widget tests cover render with
// empty/halted/running+queued states; each action fires the right API
// call":
//   - The screen fetches `GET /ralph/queue` (+ `GET /ralph/status`)
//     on mount and renders one row per pending PRD: title, tracker
//     count, added timestamp, position.
//   - The empty state renders when the queue has no entries.
//   - A `queue_halted` `/status` renders the yellow halted banner.
//   - The "Next up after current loop" strip renders when the active
//     loop is running and the queue is non-empty.
//   - Swipe-left removes a row and POSTs `/ralph/queue/remove`.
//   - "+ Add PRD" picks a PRD and POSTs `/ralph/queue/add`.
//   - "Clear all" opens a confirm modal and POSTs `/ralph/queue/clear`.
//   - A non-2xx `/ralph/queue` renders the error state with Retry.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/screens/ralph_queue_screen.dart';
import 'package:pockethands/services/file_attachment_service.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_dashboard_screen_test) ─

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
    // Longest-suffix-first so `/queue/remove` wins over `/queue`.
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

// ─── Fake PRD picker ────────────────────────────────────────────────

class _FakeFilePicker implements FileAttachmentService {
  _FakeFilePicker(this.file);

  /// Returned by [pickFile]. `null` simulates the user cancelling.
  final PickedFile? file;
  int calls = 0;

  @override
  Future<PickedFile?> pickFile() async {
    calls++;
    return file;
  }
}

// ─── Fixtures ───────────────────────────────────────────────────────

Map<String, dynamic> _entryJson({
  required String id,
  required String title,
  int trackerCount = 12,
  int position = 1,
  String status = 'pending',
}) =>
    <String, dynamic>{
      'id': id,
      'prd_path': '/abs/.ralph/queue/prds/20260520-$id.md',
      'prd_title': title,
      'prd_summary_first_line': 'Summary line for $title.',
      'tracker_count': trackerCount,
      'added_at': '2026-05-20T14:50:00Z',
      'status': status,
      'init_args': <String>[],
      'position': position,
    };

Map<String, dynamic> _queueJson({
  List<Map<String, dynamic>> entries = const <Map<String, dynamic>>[],
  String activeLoopStatus = 'running',
}) =>
    <String, dynamic>{
      'project_id': 'openhandapp',
      'queue_file': '/abs/.ralph/queue.json',
      'version': 1,
      'entries': entries,
      'active_loop_id': 'openhandapp-20260520-031234',
      'active_loop_status': activeLoopStatus,
      'auto_advance_enabled': true,
    };

Map<String, dynamic> _statusJson({
  bool queueHalted = false,
  String? queueHaltReason,
  int trackerDone = 2,
  int trackerTotal = 12,
  int runtimeSeconds = 0,
}) =>
    <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'status': queueHalted ? 'paused_question' : 'running',
      'iter_current': 3,
      'iter_total_done': 2,
      'iter_total_failed': 0,
      'tracker_done': trackerDone,
      'tracker_total': trackerTotal,
      'runtime_seconds': runtimeSeconds,
      'queue_halted': queueHalted,
      'queue_halt_reason': ?queueHaltReason,
      'queue_pending_count': 2,
    };

final List<Map<String, dynamic>> _twoEntries = <Map<String, dynamic>>[
  _entryJson(id: 'q-1-billing', title: 'Stripe billing webhooks', position: 1),
  _entryJson(
      id: 'q-2-notifs',
      title: 'Push notifications via FCM',
      trackerCount: 8,
      position: 2),
];

Future<_FakeAdapter> _pumpQueue(
  WidgetTester tester, {
  required Map<String, dynamic> queueJson,
  int queueStatusCode = 200,
  int reorderStatusCode = 200,
  Map<String, dynamic>? statusJson,
  FileAttachmentService? picker,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/queue/add',
        _Reply.json(200, _entryJson(id: 'q-3-new', title: 'New PRD')))
    ..on(
        '/ralph/queue/remove',
        _Reply.json(200, <String, dynamic>{
          'removed': _entryJson(id: 'q-1-billing', title: 'Stripe billing'),
          'entries': <Map<String, dynamic>>[],
        }))
    ..on('/ralph/queue/clear',
        _Reply.json(200, const <String, Object>{'cleared': 2}))
    ..on(
        '/ralph/queue/reorder',
        _Reply.json(
          reorderStatusCode,
          reorderStatusCode == 200
              ? queueJson
              : const <String, dynamic>{
                  'reason': 'cannot_reorder_active',
                  'detail': 'the active PRD cannot be reordered',
                },
        ))
    ..on('/ralph/queue', _Reply.json(queueStatusCode, queueJson))
    ..on('/ralph/status',
        _Reply.json(200, statusJson ?? _statusJson()));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        if (picker != null)
          fileAttachmentServiceProvider.overrideWithValue(picker),
      ],
      child: MaterialApp(
        home: RalphQueueScreen(projectId: 'openhandapp', title: 'auth'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('renders the queue list from a stub-server fixture',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    expect(adapter.hit('/ralph/queue', 'GET'), isTrue);
    expect(find.byKey(const Key('ralph-queue-list')), findsOneWidget);
    expect(find.text('Stripe billing webhooks'), findsOneWidget);
    expect(find.text('Push notifications via FCM'), findsOneWidget);
    // Tracker count + position rendered per row.
    expect(find.textContaining('12 tasks'), findsOneWidget);
    expect(find.textContaining('8 tasks'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('renders the empty state when the queue has no entries',
      (tester) async {
    await _pumpQueue(tester, queueJson: _queueJson());
    expect(find.byKey(const Key('ralph-queue-empty')), findsOneWidget);
    expect(find.textContaining('queue is empty'), findsOneWidget);
    expect(find.byKey(const Key('ralph-queue-list')), findsNothing);
    // "Clear all" is disabled with nothing to clear.
    final clearBtn = tester.widget<OutlinedButton>(
      find.byKey(const Key('ralph-queue-clear-btn')),
    );
    expect(clearBtn.onPressed, isNull);
  });

  testWidgets('renders the halted banner when /status reports queue_halted',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
      statusJson: _statusJson(
        queueHalted: true,
        queueHaltReason: 'paused_max_failures',
      ),
    );
    expect(find.byKey(const Key('ralph-queue-halted-banner')), findsOneWidget);
    expect(find.textContaining('Queue halted'), findsOneWidget);
    expect(find.textContaining('paused_max_failures'), findsOneWidget);
  });

  testWidgets('renders the "Next up" strip when running and queue non-empty',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries, activeLoopStatus: 'running'),
    );
    expect(find.byKey(const Key('ralph-queue-next-up')), findsOneWidget);
    expect(find.textContaining('Next up after current loop'), findsOneWidget);
  });

  testWidgets('no "Next up" strip when the active loop is not running',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson:
          _queueJson(entries: _twoEntries, activeLoopStatus: 'completed'),
    );
    expect(find.byKey(const Key('ralph-queue-next-up')), findsNothing);
  });

  testWidgets(
      'swipe-left confirms then removes a row and POSTs /ralph/queue/remove',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    final row = find.byKey(const Key('ralph-queue-row-q-1-billing'));
    expect(row, findsOneWidget);
    // Swipe past the dismiss threshold; `pump` + `pump(1s)` drives the
    // dismiss animation so the Dismissible runs `confirmDismiss`, which now
    // pops the confirm dialog FIRST (PRD §4.5) — no POST yet.
    await tester.drag(row, const Offset(-800, 0));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Delete from queue?'), findsOneWidget);
    expect(adapter.hit('/ralph/queue/remove', 'POST'), isFalse);

    // Confirm — only now does it POST the removal.
    await tester.tap(find.widgetWithText(TextButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/queue/remove', 'POST'), isTrue);
  });

  testWidgets('swipe-left then Cancel leaves the row and does NOT POST',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    final row = find.byKey(const Key('ralph-queue-row-q-1-billing'));
    await tester.drag(row, const Offset(-800, 0));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Delete from queue?'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    // Dialog dismissed, no server call, row still present.
    expect(adapter.hit('/ralph/queue/remove', 'POST'), isFalse);
    expect(find.byKey(const Key('ralph-queue-row-q-1-billing')),
        findsOneWidget);
  });

  testWidgets(
      'trailing ✕ button shows the same confirm dialog and POSTs on confirm',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    // The remove icon button exists per pending row.
    expect(find.byIcon(Icons.remove_circle_outline), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('ralph-queue-remove-q-1-billing')));
    await tester.pumpAndSettle();

    // Same confirm copy as the swipe path.
    expect(find.text('Delete from queue?'), findsOneWidget);
    expect(adapter.hit('/ralph/queue/remove', 'POST'), isFalse);

    await tester.tap(find.widgetWithText(TextButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/queue/remove', 'POST'), isTrue);
  });

  testWidgets('"+ Add PRD" picks a PRD and POSTs /ralph/queue/add',
      (tester) async {
    final picker = _FakeFilePicker(PickedFile(
      bytes: Uint8List.fromList(
          utf8.encode('# New PRD\n\n- [ ] T1 do a thing\n')),
      name: 'new-prd.md',
    ));
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(),
      picker: picker,
    );

    await tester.tap(find.byKey(const Key('ralph-queue-add-btn')));
    await tester.pumpAndSettle();

    expect(picker.calls, 1);
    expect(adapter.hit('/ralph/queue/add', 'POST'), isTrue);
  });

  testWidgets('cancelled picker does not POST /ralph/queue/add',
      (tester) async {
    final picker = _FakeFilePicker(null);
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(),
      picker: picker,
    );

    await tester.tap(find.byKey(const Key('ralph-queue-add-btn')));
    await tester.pumpAndSettle();

    expect(picker.calls, 1);
    expect(adapter.hit('/ralph/queue/add', 'POST'), isFalse);
  });

  testWidgets('"Clear all" confirms then POSTs /ralph/queue/clear',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    final clearBtn = find.byKey(const Key('ralph-queue-clear-btn'));
    await tester.tap(clearBtn);
    await tester.pumpAndSettle();

    // Confirm modal up — cancel first, no POST.
    expect(find.text('Clear the entire queue?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/queue/clear', 'POST'), isFalse);

    // Re-open and confirm — scope the tap to the dialog's button so it
    // is not confused with the identically-labelled action-bar button.
    await tester.tap(clearBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Clear all'),
    ));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/queue/clear', 'POST'), isTrue);
  });

  testWidgets('renders the error state on a non-2xx /ralph/queue',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson: const <String, dynamic>{'detail': 'no project'},
      queueStatusCode: 404,
    );
    expect(find.byKey(const Key('ralph-queue-error')), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('pending list is a ReorderableListView with a drag handle '
      'per row', (tester) async {
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    // The list is reorderable (not a plain ListView)…
    expect(
      find.byKey(const Key('ralph-queue-list')),
      findsOneWidget,
    );
    expect(
      tester.widget(find.byKey(const Key('ralph-queue-list'))),
      isA<ReorderableListView>(),
    );
    // …and every pending row carries a drag handle bound to a
    // ReorderableDragStartListener.
    expect(find.byIcon(Icons.drag_handle), findsNWidgets(2));
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
  });

  testWidgets(
      'active entry is pinned at the top and is NOT draggable', (tester) async {
    final entries = <Map<String, dynamic>>[
      _entryJson(
          id: 'q-0-active',
          title: 'Currently running PRD',
          status: 'active',
          position: 0),
      _entryJson(
          id: 'q-1-billing', title: 'Stripe billing webhooks', position: 1),
      _entryJson(
          id: 'q-2-notifs',
          title: 'Push notifications via FCM',
          trackerCount: 8,
          position: 2),
    ];
    await _pumpQueue(tester, queueJson: _queueJson(entries: entries));

    // The active PRD renders as its own pinned card with a lock icon.
    expect(find.byKey(const Key('ralph-queue-active-row')), findsOneWidget);
    expect(find.text('Currently running PRD'), findsOneWidget);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);

    // Only the two PENDING rows are draggable — the active row has no
    // drag handle.
    expect(find.byIcon(Icons.drag_handle), findsNWidgets(2));
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));

    // The active entry is NOT inside the ReorderableListView (so it can
    // never be reordered) and is rendered above it.
    expect(
      find.descendant(
        of: find.byKey(const Key('ralph-queue-list')),
        matching: find.text('Currently running PRD'),
      ),
      findsNothing,
    );
    final activeTop =
        tester.getTopLeft(find.byKey(const Key('ralph-queue-active-row'))).dy;
    final listTop =
        tester.getTopLeft(find.byKey(const Key('ralph-queue-list'))).dy;
    expect(activeTop, lessThan(listTop));

    // Pending entries renumber from 1 (the active row shows no number).
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('reorder keeps the active entry pinned first', (tester) async {
    final entries = <Map<String, dynamic>>[
      _entryJson(
          id: 'q-0-active',
          title: 'Currently running PRD',
          status: 'active',
          position: 0),
      _entryJson(
          id: 'q-1-billing', title: 'Stripe billing webhooks', position: 1),
      _entryJson(
          id: 'q-2-notifs',
          title: 'Push notifications via FCM',
          trackerCount: 8,
          position: 2),
    ];
    await _pumpQueue(tester, queueJson: _queueJson(entries: entries));

    // Reorder the two pending rows; indices address the pending sublist.
    final list = tester.widget<ReorderableListView>(
      find.byKey(const Key('ralph-queue-list')),
    );
    // ignore: deprecated_member_use — exercises the widget's onReorder handler
    list.onReorder!(0, 2);
    await tester.pumpAndSettle();

    // Active stays pinned above both pending rows after the reorder.
    final activeTop =
        tester.getTopLeft(find.byKey(const Key('ralph-queue-active-row'))).dy;
    final notifsTop =
        tester.getTopLeft(find.text('Push notifications via FCM')).dy;
    final billingTop =
        tester.getTopLeft(find.text('Stripe billing webhooks')).dy;
    expect(activeTop, lessThan(notifsTop));
    expect(notifsTop, lessThan(billingTop));
  });

  testWidgets('dragging a pending row reorders the list optimistically',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    // Sanity: row 1 is the billing PRD, row 2 the notifs PRD.
    expect(find.text('Stripe billing webhooks'), findsOneWidget);
    expect(find.text('Push notifications via FCM'), findsOneWidget);

    // Invoke the reorder callback directly (moving index 0 below index 1)
    // — the gesture plumbing of ReorderableListView is exercised by the
    // framework's own tests; here we assert our handler reorders.
    final list = tester.widget<ReorderableListView>(
      find.byKey(const Key('ralph-queue-list')),
    );
    // ignore: deprecated_member_use — exercises the widget's onReorder handler
    list.onReorder!(0, 2);
    await tester.pumpAndSettle();

    // The notifs PRD now precedes the billing PRD on screen.
    final billingTop = tester
        .getTopLeft(find.text('Stripe billing webhooks'))
        .dy;
    final notifsTop =
        tester.getTopLeft(find.text('Push notifications via FCM')).dy;
    expect(notifsTop, lessThan(billingTop));
    // Positions renumber to follow the live drag order.
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('dragging POSTs /ralph/queue/reorder with the new pending order',
      (tester) async {
    final adapter = await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );

    final list = tester.widget<ReorderableListView>(
      find.byKey(const Key('ralph-queue-list')),
    );
    // Move billing (index 0) below notifs (index 1).
    // ignore: deprecated_member_use — exercises the widget's onReorder handler
    list.onReorder!(0, 2);
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/queue/reorder', 'POST'), isTrue);
    // The body carries the pending ids in their NEW front-to-back order.
    final req = adapter.requests.lastWhere(
      (r) => r.uri.path.endsWith('/ralph/queue/reorder'),
    );
    final body = req.data as Map<String, dynamic>;
    expect(body['project_id'], 'openhandapp');
    expect(body['ordered_ids'], <String>['q-2-notifs', 'q-1-billing']);
  });

  testWidgets('a server reorder reject rolls the list back and snackbars',
      (tester) async {
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
      reorderStatusCode: 400,
    );

    final list = tester.widget<ReorderableListView>(
      find.byKey(const Key('ralph-queue-list')),
    );
    // Optimistically move billing below notifs…
    // ignore: deprecated_member_use — exercises the widget's onReorder handler
    list.onReorder!(0, 2);
    await tester.pump(); // apply the optimistic setState
    final notifsTopOptimistic =
        tester.getTopLeft(find.text('Push notifications via FCM')).dy;
    final billingTopOptimistic =
        tester.getTopLeft(find.text('Stripe billing webhooks')).dy;
    expect(notifsTopOptimistic, lessThan(billingTopOptimistic));

    // …the server rejects, so the screen rolls back to the original order
    // (billing first) and shows a snackbar.
    await tester.pumpAndSettle();
    final billingTop =
        tester.getTopLeft(find.text('Stripe billing webhooks')).dy;
    final notifsTop =
        tester.getTopLeft(find.text('Push notifications via FCM')).dy;
    expect(billingTop, lessThan(notifsTop));
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('Could not save the new order'), findsOneWidget);
  });

  testWidgets(
      'each pending row shows an ETA-to-start subtitle when /status has '
      'tracker history', (tester) async {
    // tracker_done=4 of 12 over 3600s → 900s/task → 8 tasks left ≈ 2h for the
    // running PRD, plus a full-PRD offset for the 2nd pending entry.
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
      statusJson: _statusJson(
        trackerDone: 4,
        trackerTotal: 12,
        runtimeSeconds: 3600,
      ),
    );

    // One "ETA to start:" line per pending row, with a real estimate (not
    // the "—" no-history placeholder).
    expect(find.textContaining('ETA to start:'), findsNWidgets(2));
    expect(find.textContaining('ETA to start: ~'), findsNWidgets(2));
    expect(find.text('ETA to start: —'), findsNothing);
  });

  testWidgets(
      'pending rows still render an ETA line (—) when there is no runtime '
      'history yet', (tester) async {
    // Default status: tracker_total=12 but runtime_seconds=0 → not enough
    // history, so the value is "—" but the line is still present (PRD §4.4).
    await _pumpQueue(
      tester,
      queueJson: _queueJson(entries: _twoEntries),
    );
    expect(find.text('ETA to start: —'), findsNWidgets(2));
  });
}
