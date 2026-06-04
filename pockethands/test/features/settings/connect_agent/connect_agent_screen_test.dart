// Widget tests for the "Connect a coding agent" screen (GOCODE_NOTIFY §6.1).
//
// Acceptance covered:
//   - After pair/start succeeds, the 6-digit code + the copyable
//     `npx @gocode/notify@latest login --code <code>` one-liner render.
//   - The copy button writes the install command to the clipboard.
//   - A pair/start failure renders the error body; "Try again" re-mints.
//   - Polling `/notify/keys` flips the screen to the claimed success state
//     when a NEW key (not in the baseline) appears.
//
// Strategy mirrors memory_screen_test: override [connectAgentServiceProvider]
// with a thin fake subclassing the concrete service (a throwaway Dio) so no
// real network/auth is touched. The default ServerConfig base URL is fine —
// the fake ignores it.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/connect_agent/connect_agent_screen.dart';
import 'package:pockethands/features/settings/connect_agent/connect_agent_service.dart';

class _FakeConnectAgentService extends ConnectAgentService {
  _FakeConnectAgentService() : super(dio: Dio());

  /// Result the next [startPairing] returns. Default: a valid future-dated
  /// code so the screen lands on the "showing" state.
  PairStartResult startResult = PairStartOk(
    PairCode(
      code: '123456',
      expiresAt: DateTime.now().add(const Duration(minutes: 10)),
      cliHint: 'gocode-notify login --code 123456',
    ),
  );

  /// Agents returned by each [listKeys] poll. Mutate between pumps to simulate
  /// a claim arriving.
  List<ConnectedAgent> keys = const [];

  int startCalls = 0;

  @override
  Future<PairStartResult> startPairing({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    startCalls++;
    return startResult;
  }

  @override
  Future<ListKeysResult> listKeys({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return ListKeysOk(keys);
  }
}

Future<_FakeConnectAgentService> _pumpScreen(WidgetTester tester) async {
  final fake = _FakeConnectAgentService();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [connectAgentServiceProvider.overrideWithValue(fake)],
      // NoSplash avoids loading the `ink_sparkle.frag` shader, which trips an
      // unrelated SDK asset-version mismatch when an InkWell paints its ripple
      // on tap (copy / generate buttons) under FakeAsync.
      child: MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const ConnectAgentScreen(),
      ),
    ),
  );
  // Run the post-frame _generate() + its awaited startPairing future.
  await tester.pump();
  await tester.pump();
  return fake;
}

/// Dispose the screen so its periodic ticker is cancelled before the test
/// ends (avoids a "Timer is still pending" failure).
Future<void> _disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
}

void main() {
  testWidgets('renders the 6-digit code + npx install one-liner', (
    tester,
  ) async {
    await _pumpScreen(tester);

    expect(find.byKey(const ValueKey('connect-agent-code')), findsOneWidget);
    expect(find.text('123456'), findsOneWidget);
    expect(
      find.text('npx @trygocode/notify@latest login --code 123456'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('connect-agent-copy')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _disposeScreen(tester);
  });

  testWidgets('copy button writes the install command to the clipboard', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await _pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey('connect-agent-copy')));
    await tester.pump();

    expect(copied, 'npx @trygocode/notify@latest login --code 123456');

    await _disposeScreen(tester);
  });

  testWidgets('pair/start failure shows the error body; retry re-mints', (
    tester,
  ) async {
    final fake = _FakeConnectAgentService();
    fake.startResult = const PairStartError('Server unavailable.');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [connectAgentServiceProvider.overrideWithValue(fake)],
        child: MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: const ConnectAgentScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Server unavailable.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    // Next attempt succeeds → the code renders.
    fake.startResult = PairStartOk(
      PairCode(
        code: '654321',
        expiresAt: DateTime.now().add(const Duration(minutes: 10)),
        cliHint: '',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('connect-agent-generate')));
    await tester.pump();
    await tester.pump();

    expect(find.text('654321'), findsOneWidget);
    expect(fake.startCalls, 2);

    await _disposeScreen(tester);
  });

  testWidgets('flips to claimed when a new key appears in the poll', (
    tester,
  ) async {
    final fake = await _pumpScreen(tester);

    // First poll (at tick 3) establishes the baseline: one pre-existing key.
    fake.keys = const [ConnectedAgent(id: 'old', label: 'Old laptop')];
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const ValueKey('connect-agent-claimed')), findsNothing);

    // A NEW key (not in the baseline) arrives → success state.
    fake.keys = const [
      ConnectedAgent(id: 'old', label: 'Old laptop'),
      ConnectedAgent(id: 'new', label: 'MacBook Pro — Cursor'),
    ];
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.byKey(const ValueKey('connect-agent-claimed')), findsOneWidget);
    expect(find.text('MacBook Pro — Cursor'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Ticker is cancelled on claim — no pending timer to clean up.
  });
}
