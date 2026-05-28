// Widget test for [MergeDialog] (Settings → Linked Providers,
// PRD §0 Scenario C / AC-F5 / T-LE-F5).
//
// AC-F5: the three-button conflict dialog (Keep current / Migrate /
// Cancel) each maps to the corresponding `/merge` call — and the test
// asserts the API call.
//
// Strategy (mirrors linked_providers_service_test.dart): install a
// capturing [HttpClientAdapter] under a real [Dio] and override
// `linkedProvidersServiceProvider` with a [LinkedProvidersService] built
// on it. Tapping a button drives the REAL stack — dialog →
// LinkedProvidersController.merge → LinkedProvidersService.merge → Dio —
// so we assert the actual `POST /api/v1/auth/linked-providers/merge`
// request and its `strategy` / `orphan_provider_id` body, not a stub.
//
// The controller's build()/refresh() also fire GET on the same adapter;
// the handler answers both verbs so the merge round-trip settles.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_service.dart';
import 'package:pockethands/features/settings/linked_providers/widgets/merge_dialog.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> allOptions = <RequestOptions>[];

  /// Every captured `POST .../merge` request, in call order.
  List<RequestOptions> get mergePosts => allOptions
      .where((o) => o.method == 'POST' && o.path.contains('/merge'))
      .toList(growable: false);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    allOptions.add(options);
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

/// Default handler: 200 merge result for POST /merge, 200 providers list
/// for the controller's GET (build + refresh). Override per-test for the
/// failure cases.
Future<ResponseBody> _okHandler(RequestOptions opts) async {
  if (opts.method == 'POST' && opts.path.contains('/merge')) {
    return _json(<String, Object>{
      'canonical_user_id': 'github:111',
      'orphan_archived_to': 'gitlab:7891011.orphan-1779876600',
    });
  }
  // GET /api/v1/auth/linked-providers
  return _json(<String, Object>{
    'providers': <Map<String, Object>>[
      {'kind': 'github', 'username': 'octocat'},
      {'kind': 'gitlab', 'username': 'glab-user'},
    ],
  });
}

Widget _harness(_CapturingAdapter adapter, {int? orphanChats = 3}) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return ProviderScope(
    overrides: [
      linkedProvidersServiceProvider.overrideWithValue(
        LinkedProvidersService(dio: dio),
      ),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => MergeDialog.show(
                context,
                orphanProviderId: 'gitlab:7891011',
                orphanChats: orphanChats,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  group('MergeDialog (AC-F5 / T-LE-F5)', () {
    testWidgets('renders the three conflict buttons', (tester) async {
      final adapter = _CapturingAdapter(_okHandler);
      await tester.pumpWidget(_harness(adapter));
      await _openDialog(tester);

      expect(find.byKey(MergeDialog.keepCurrentKey), findsOneWidget);
      expect(find.byKey(MergeDialog.migrateKey), findsOneWidget);
      expect(find.byKey(MergeDialog.cancelKey), findsOneWidget);
      expect(find.text('Keep current account'), findsOneWidget);
      expect(find.text('Migrate data'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      // Orphan-chat count surfaces in the explanatory copy.
      expect(find.textContaining('3 chats'), findsOneWidget);
    });

    testWidgets('Keep current → POST /merge strategy=abandon_orphan',
        (tester) async {
      final adapter = _CapturingAdapter(_okHandler);
      await tester.pumpWidget(_harness(adapter));
      await _openDialog(tester);

      await tester.tap(find.byKey(MergeDialog.keepCurrentKey));
      await tester.pumpAndSettle();

      expect(adapter.mergePosts, hasLength(1));
      final body = adapter.mergePosts.single.data as Map;
      expect(body['strategy'], 'abandon_orphan');
      expect(body['orphan_provider_id'], 'gitlab:7891011');
      // Dialog closed on success.
      expect(find.byKey(MergeDialog.keepCurrentKey), findsNothing);
    });

    testWidgets('Migrate → POST /merge strategy=migrate_into_current',
        (tester) async {
      final adapter = _CapturingAdapter(_okHandler);
      await tester.pumpWidget(_harness(adapter));
      await _openDialog(tester);

      await tester.tap(find.byKey(MergeDialog.migrateKey));
      await tester.pumpAndSettle();

      expect(adapter.mergePosts, hasLength(1));
      final body = adapter.mergePosts.single.data as Map;
      expect(body['strategy'], 'migrate_into_current');
      expect(body['orphan_provider_id'], 'gitlab:7891011');
      expect(find.byKey(MergeDialog.migrateKey), findsNothing);
    });

    testWidgets('Cancel → no /merge call, dialog closes', (tester) async {
      final adapter = _CapturingAdapter(_okHandler);
      await tester.pumpWidget(_harness(adapter));
      await _openDialog(tester);

      await tester.tap(find.byKey(MergeDialog.cancelKey));
      await tester.pumpAndSettle();

      expect(adapter.mergePosts, isEmpty);
      expect(find.byKey(MergeDialog.cancelKey), findsNothing);
    });

    testWidgets('merge failure keeps the dialog open and shows a SnackBar',
        (tester) async {
      // 409 → reasonMergeInFlight; the dialog should stay open so the
      // user can retry, and surface the server message.
      final adapter = _CapturingAdapter((opts) async {
        if (opts.method == 'POST' && opts.path.contains('/merge')) {
          return _json(
            <String, Object>{'reason': 'merge_in_flight'},
            status: 409,
          );
        }
        return _okHandler(opts);
      });
      await tester.pumpWidget(_harness(adapter));
      await _openDialog(tester);

      await tester.tap(find.byKey(MergeDialog.keepCurrentKey));
      await tester.pumpAndSettle();

      expect(adapter.mergePosts, hasLength(1));
      // Still open.
      expect(find.byKey(MergeDialog.keepCurrentKey), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
    });
  });
}
