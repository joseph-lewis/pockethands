// T-C8b — tri-state connection status truth table (PRD §5 T-C8, Issue #14).
//
// [deriveConnectionStatus] folds the device link signal ([ConnectivityStatus])
// and the server reachability probe ([ServerStatus]) into the single tri-state
// the Home status pill paints GREEN / AMBER / RED. These tests pin the FULL
// 3×4 truth table plus the [connectionStatusProvider] wiring so a future change
// to either input controller can't silently flip the dot's meaning.
//
// The cardinal rule (PRD §5 T-C8): a CONFIRMED offline device link wins over
// everything else, so airplane mode flips the dot RED within ~1s without
// waiting on the up-to-30s-stale server probe. [ConnectivityStatus.unknown] is
// "presumed online" so the dot never flashes RED before the first probe.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/home/home_screen.dart';

/// A [ConnectivityController] that ignores the platform and just reports a fixed
/// status — lets the provider wiring test drive the truth table with no plugin.
class _FixedConnectivity extends ConnectivityController {
  _FixedConnectivity(this._value);
  final ConnectivityStatus _value;
  @override
  ConnectivityStatus build() => _value;
}

/// A [ServerStatusController] that reports a fixed status and never probes /
/// never starts a timer — keeps the wiring test off the network.
class _FixedServerStatus extends ServerStatusController {
  _FixedServerStatus(this._status);
  final ServerStatus _status;
  @override
  ServerStatusState build() => ServerStatusState(status: _status);
}

void main() {
  group('deriveConnectionStatus — confirmed-offline link wins', () {
    // Whatever the server probe last said, a CONFIRMED-offline device link is
    // RED. This is the fast airplane-mode path.
    for (final server in ServerStatus.values) {
      test('offline + server=$server ⇒ offline (RED)', () {
        expect(
          deriveConnectionStatus(ConnectivityStatus.offline, server),
          ConnectionStatus.offline,
        );
      });
    }
  });

  group('deriveConnectionStatus — reachable server is GREEN under a live link',
      () {
    test('online + reachable ⇒ onlineReachable (GREEN)', () {
      expect(
        deriveConnectionStatus(
            ConnectivityStatus.online, ServerStatus.reachable),
        ConnectionStatus.onlineReachable,
      );
    });

    test('unknown (presumed online) + reachable ⇒ onlineReachable (GREEN)', () {
      expect(
        deriveConnectionStatus(
            ConnectivityStatus.unknown, ServerStatus.reachable),
        ConnectionStatus.onlineReachable,
      );
    });
  });

  group('deriveConnectionStatus — link up but server not confirmed is AMBER',
      () {
    for (final connectivity in const [
      ConnectivityStatus.online,
      ConnectivityStatus.unknown,
    ]) {
      for (final server in const [
        ServerStatus.unknown,
        ServerStatus.probing,
        ServerStatus.unreachable,
      ]) {
        test('$connectivity + $server ⇒ onlineUnreachable (AMBER)', () {
          expect(
            deriveConnectionStatus(connectivity, server),
            ConnectionStatus.onlineUnreachable,
          );
        });
      }
    }
  });

  group('connectionStatusProvider — wires both controllers', () {
    ProviderContainer containerFor(
      ConnectivityStatus connectivity,
      ServerStatus server,
    ) {
      final container = ProviderContainer(overrides: [
        connectivityControllerProvider
            .overrideWith(() => _FixedConnectivity(connectivity)),
        serverStatusControllerProvider
            .overrideWith(() => _FixedServerStatus(server)),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    test('offline link ⇒ offline even when the server reads reachable', () {
      final container =
          containerFor(ConnectivityStatus.offline, ServerStatus.reachable);
      expect(container.read(connectionStatusProvider),
          ConnectionStatus.offline);
    });

    test('online + reachable ⇒ onlineReachable', () {
      final container =
          containerFor(ConnectivityStatus.online, ServerStatus.reachable);
      expect(container.read(connectionStatusProvider),
          ConnectionStatus.onlineReachable);
    });

    test('online + unreachable ⇒ onlineUnreachable', () {
      final container =
          containerFor(ConnectivityStatus.online, ServerStatus.unreachable);
      expect(container.read(connectionStatusProvider),
          ConnectionStatus.onlineUnreachable);
    });

    test('unknown link + unknown server ⇒ onlineUnreachable (no false RED)', () {
      final container =
          containerFor(ConnectivityStatus.unknown, ServerStatus.unknown);
      expect(container.read(connectionStatusProvider),
          ConnectionStatus.onlineUnreachable);
    });
  });
}
