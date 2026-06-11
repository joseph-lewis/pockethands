// Regression test for the "Connect another machine doesn't do anything" bug
// (2026-06-11). The tile in [NotifySettingsScreen]'s connected-machines group
// (and the sibling empty-state CTA on [ConnectedAgentsScreen]) used the LEGACY
// `Navigator.of(context).pushNamed(ConnectAgentScreen.routePath)`. The app is a
// go_router app whose root Navigator has no `onGenerateRoute`, so that call
// silently no-opped — tapping the button did nothing. The fix switches both
// call sites to `context.pushNamed(ConnectAgentScreen.routeName)`.
//
// This test mounts the screen behind a real [GoRouter] (the only harness that
// can exercise go_router navigation), registers a STUB destination at
// `ConnectAgentScreen.routeName`, taps the tile, and asserts the stub rendered.
// A plain-`MaterialApp` harness (used by the broader screen test) can't catch
// this regression because `context.pushNamed` would throw there — so this lives
// in its own go_router harness on purpose.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/settings/connect_agent/connect_agent_screen.dart';
import 'package:pockethands/features/settings/connect_agent/connect_agent_service.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_screen.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

/// Minimal canned-load fake so the screen builds without a wire.
class _FakeNotifyService extends NotifySettingsService {
  _FakeNotifyService() : super(dio: Dio());

  @override
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async =>
      NotifySettingsLoadOk(
        NotifySettingsResult(settings: NotifySettings.defaults()),
      );

  @override
  Future<NotifySettingsLoad> updateSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async =>
      NotifySettingsLoadOk(
        NotifySettingsResult(settings: NotifySettings.defaults()),
      );
}

/// Returns ONE connected machine so the group renders the list + the
/// "Connect another machine" tile (the empty-state path renders it too, but a
/// populated list is the screenshot the user reported the bug from).
class _FakeConnectAgentService extends ConnectAgentService {
  _FakeConnectAgentService() : super(dio: Dio());

  @override
  Future<ListKeysResult> listKeys({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      const ListKeysOk(<ConnectedAgent>[
        ConnectedAgent(id: 'm1', label: 'bigsmss-MacBook-Pro-5'),
      ]);
}

void main() {
  testWidgets(
    'tapping "Connect another machine" navigates to the connect-agent screen',
    (tester) async {
      // Tall surface so the connected-machines group (deep in the scroll) is
      // laid out and its tile is buildable for find/tap.
      tester.view.physicalSize = const Size(1400, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: NotifySettingsScreen.routePath,
        routes: [
          GoRoute(
            path: NotifySettingsScreen.routePath,
            name: NotifySettingsScreen.routeName,
            builder: (_, _) => const NotifySettingsScreen(),
          ),
          // STUB destination — proves the named push resolves. We do NOT build
          // the real ConnectAgentScreen (it would start a live pairing poll).
          GoRoute(
            path: ConnectAgentScreen.routePath,
            name: ConnectAgentScreen.routeName,
            builder: (_, _) => const Scaffold(
              body: Center(child: Text('CONNECT_AGENT_STUB')),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            notifySettingsServiceProvider
                .overrideWithValue(_FakeNotifyService()),
            connectAgentServiceProvider
                .overrideWithValue(_FakeConnectAgentService()),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // Pre-condition: we're on the notify screen, stub not yet shown.
      expect(find.byKey(const ValueKey('notify-connect-another-tile')),
          findsOneWidget);
      expect(find.text('CONNECT_AGENT_STUB'), findsNothing);

      await tester.ensureVisible(
        find.byKey(const ValueKey('notify-connect-another-tile')),
      );
      await tester.tap(
        find.byKey(const ValueKey('notify-connect-another-tile')),
      );
      await tester.pumpAndSettle();

      // The named push resolved → the connect-agent route is on top. Before the
      // fix this would still show the notify screen (the legacy Navigator
      // push no-opped) and this assertion would fail.
      expect(find.text('CONNECT_AGENT_STUB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
