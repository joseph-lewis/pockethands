// ConnectivityController — the device-level network signal (PRD §4 / §5 T-C8,
// Issue #14). This is the FIRST half of the T-C8 "feels truly offline" pair:
// it answers "does this device have a network link at all?" independently of
// whether the configured server is reachable (that's [ServerStatusController]).
// T-C8b combines the two into the tri-state status dot; T-C8c uses the online
// signal to make the cache repositories skip the network when offline.
//
// DESIGN:
//   - [ConnectivitySource] is a thin abstraction over `connectivity_plus` so the
//     controller (and, later, every offline-gated repository) can be unit-tested
//     with a fake stream — the real plugin needs a platform channel that no test
//     harness provides. The default impl just delegates to `Connectivity()`.
//   - The controller is a [Notifier] (mirrors [ServerStatusController]); it
//     probes once on build, then tracks `onConnectivityChanged`. State starts at
//     [ConnectivityStatus.unknown] until the first probe/event resolves, so the
//     UI never flashes a wrong RED dot before we actually know.
//   - "Offline" follows the connectivity_plus contract: a result list that is
//     empty or contains only [ConnectivityResult.none] means no link. Any other
//     transport (wifi/mobile/ethernet/vpn/…) counts as online.
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Device network reachability. [unknown] is the pre-probe state — treat it as
/// "assume online" for gating decisions so a slow first probe never blocks a
/// network fetch (the repositories only hard-skip the network on a CONFIRMED
/// [offline], never on [unknown]).
enum ConnectivityStatus { unknown, online, offline }

extension ConnectivityStatusX on ConnectivityStatus {
  /// True only when we have CONFIRMED there is no network link. [unknown] is not
  /// offline — callers that gate the network on this must fall through to a
  /// fetch while the first probe is still in flight.
  bool get isOffline => this == ConnectivityStatus.offline;

  /// True when there is (or is presumed to be) a network link. [unknown] counts
  /// as online so pre-probe reads behave like today's network-first code.
  bool get isOnline => this != ConnectivityStatus.offline;
}

/// Maps a raw connectivity_plus result list to our tri-state's online/offline.
/// Per the plugin contract an empty list or a sole [ConnectivityResult.none]
/// means "no connectivity"; anything else is a live transport.
ConnectivityStatus connectivityStatusFromResults(
  List<ConnectivityResult> results,
) {
  final hasLink = results.any((r) => r != ConnectivityResult.none);
  return hasLink ? ConnectivityStatus.online : ConnectivityStatus.offline;
}

/// Thin seam over `connectivity_plus`, injectable for tests. Wraps exactly the
/// two members the controller needs so a fake can drive both the initial probe
/// and subsequent transitions without a platform channel.
abstract class ConnectivitySource {
  Future<List<ConnectivityResult>> checkConnectivity();
  Stream<List<ConnectivityResult>> get onConnectivityChanged;
}

/// Production [ConnectivitySource] delegating to the real plugin.
class PluginConnectivitySource implements ConnectivitySource {
  PluginConnectivitySource([Connectivity? connectivity])
      : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() =>
      _connectivity.checkConnectivity();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _connectivity.onConnectivityChanged;
}

/// Overridable in tests with a fake source; defaults to the real plugin.
final connectivitySourceProvider = Provider<ConnectivitySource>((ref) {
  return PluginConnectivitySource();
});

/// Emits the device's current [ConnectivityStatus]. Probes once on mount and
/// then mirrors `onConnectivityChanged`. The subscription is cancelled on
/// dispose so a popped/rebuilt tree never leaks a listener.
class ConnectivityController extends Notifier<ConnectivityStatus> {
  StreamSubscription<List<ConnectivityResult>>? _sub;

  @override
  ConnectivityStatus build() {
    final source = ref.watch(connectivitySourceProvider);
    ref.onDispose(() {
      _sub?.cancel();
      _sub = null;
    });
    _sub = source.onConnectivityChanged.listen(
      (results) {
        state = connectivityStatusFromResults(results);
      },
      // A stream error (e.g. a missing platform channel under flutter_test, or
      // a transient plugin glitch) must not surface as an unhandled async error
      // now that the whole Home tree watches this controller via
      // [connectionStatusProvider]. Swallow it and keep the last known state; a
      // later event (or the initial probe) corrects us.
      onError: (_) {},
    );
    unawaited(_probe(source));
    return ConnectivityStatus.unknown;
  }

  Future<void> _probe(ConnectivitySource source) async {
    try {
      final results = await source.checkConnectivity();
      state = connectivityStatusFromResults(results);
    } catch (_) {
      // A failed probe must not crash the app or wedge the UI on [unknown]
      // forever — treat an unreadable link as online so behaviour matches the
      // pre-T-C8 network-first code (the server pill still shows real
      // reachability). A later stream event will correct us if truly offline.
      state = ConnectivityStatus.online;
    }
  }
}

final connectivityControllerProvider =
    NotifierProvider<ConnectivityController, ConnectivityStatus>(
  ConnectivityController.new,
);
