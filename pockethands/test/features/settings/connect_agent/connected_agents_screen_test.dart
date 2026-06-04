// Widget tests for the "Connected agents" screen (GOCODE_NOTIFY §6.2).
//
// Acceptance covered:
//   - `GET /notify/keys` results render one row per connected agent (label +
//     a revoke button).
//   - An empty list renders the empty-state CTA.
//   - A list-fetch failure renders the error body; "Try again" re-fetches.
//   - Tapping Revoke → confirming the dialog calls `DELETE /notify/keys/{id}`
//     and removes the row; cancelling the dialog does NOT call revoke.
//
// Strategy mirrors connect_agent_screen_test: override
// [connectAgentServiceProvider] with a thin fake subclassing the concrete
// service (a throwaway Dio) so no real network/auth is touched.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/connect_agent/connect_agent_service.dart';
import 'package:pockethands/features/settings/connect_agent/connected_agents_screen.dart';

class _FakeConnectAgentService extends ConnectAgentService {
  _FakeConnectAgentService() : super(dio: Dio());

  /// Result each [listKeys] returns.
  ListKeysResult listResult = const ListKeysOk(<ConnectedAgent>[]);

  /// Result each [revokeKey] returns.
  RevokeKeyResult revokeResult = const RevokeKeyOk();

  final List<String> revokedIds = [];

  @override
  Future<ListKeysResult> listKeys({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return listResult;
  }

  @override
  Future<RevokeKeyResult> revokeKey({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    revokedIds.add(id);
    return revokeResult;
  }
}

Future<_FakeConnectAgentService> _pump(
  WidgetTester tester, {
  _FakeConnectAgentService? service,
}) async {
  final fake = service ?? _FakeConnectAgentService();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [connectAgentServiceProvider.overrideWithValue(fake)],
      // NoSplash avoids loading the `ink_sparkle.frag` shader, which trips an
      // unrelated SDK asset-version mismatch when an InkWell paints its ripple
      // on tap (e.g. the retry button) under FakeAsync.
      child: MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const ConnectedAgentsScreen(),
      ),
    ),
  );
  // Run the post-frame _load() + its awaited listKeys future.
  await tester.pump();
  await tester.pump();
  return fake;
}

void main() {
  testWidgets('renders one row per connected agent', (tester) async {
    final fake = _FakeConnectAgentService();
    fake.listResult = const ListKeysOk([
      ConnectedAgent(id: 'a1', label: 'MacBook Pro — Cursor'),
      ConnectedAgent(id: 'a2', label: 'Linux box — Claude Code'),
    ]);
    await _pump(tester, service: fake);

    expect(find.text('MacBook Pro — Cursor'), findsOneWidget);
    expect(find.text('Linux box — Claude Code'), findsOneWidget);
    expect(find.text('Revoke'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty list renders the empty-state CTA', (tester) async {
    await _pump(tester);

    expect(
      find.byKey(const ValueKey('connected-agents-empty')),
      findsOneWidget,
    );
    expect(find.text('Connect a device'), findsOneWidget);
  });

  testWidgets('list-fetch failure shows the error body; retry re-fetches', (
    tester,
  ) async {
    final fake = _FakeConnectAgentService();
    fake.listResult = const ListKeysError('Server unavailable.');
    await _pump(tester, service: fake);

    expect(find.text('Server unavailable.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    fake.listResult = const ListKeysOk([
      ConnectedAgent(id: 'a1', label: 'MacBook Pro — Cursor'),
    ]);
    await tester.tap(find.byKey(const ValueKey('connected-agents-retry')));
    await tester.pump();
    await tester.pump();

    expect(find.text('MacBook Pro — Cursor'), findsOneWidget);
  });

  testWidgets('confirming Revoke calls DELETE and removes the row', (
    tester,
  ) async {
    final fake = _FakeConnectAgentService();
    fake.listResult = const ListKeysOk([
      ConnectedAgent(id: 'a1', label: 'MacBook Pro — Cursor'),
      ConnectedAgent(id: 'a2', label: 'Linux box — Claude Code'),
    ]);
    await _pump(tester, service: fake);

    await tester.tap(
      find.byKey(const ValueKey('connected-agent-revoke-a1')),
    );
    await tester.pumpAndSettle();

    // Confirm in the dialog.
    await tester.tap(find.widgetWithText(FilledButton, 'Revoke'));
    await tester.pump();
    await tester.pump();

    expect(fake.revokedIds, ['a1']);
    expect(find.text('MacBook Pro — Cursor'), findsNothing);
    expect(find.text('Linux box — Claude Code'), findsOneWidget);
  });

  testWidgets('cancelling the Revoke dialog does not call DELETE', (
    tester,
  ) async {
    final fake = _FakeConnectAgentService();
    fake.listResult = const ListKeysOk([
      ConnectedAgent(id: 'a1', label: 'MacBook Pro — Cursor'),
    ]);
    await _pump(tester, service: fake);

    await tester.tap(
      find.byKey(const ValueKey('connected-agent-revoke-a1')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(fake.revokedIds, isEmpty);
    expect(find.text('MacBook Pro — Cursor'), findsOneWidget);
  });
}
