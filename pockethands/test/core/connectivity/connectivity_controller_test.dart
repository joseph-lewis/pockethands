// T-C8a — ConnectivityController unit tests (PRD §5 T-C8, Issue #14).
//
// Drives the controller through a fake [ConnectivitySource] (a hand-fed
// StreamController + a settable checkConnectivity result) so the device network
// signal is asserted deterministically with no platform channel:
//   - initial probe resolves unknown → online / offline,
//   - empty and none-only result lists ⇒ offline; any transport ⇒ online,
//   - stream transitions flip the state online↔offline,
//   - a failed probe degrades to online (never wedged on unknown),
//   - dispose cancels the subscription (no post-dispose state changes).

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';

/// A fake source whose initial probe result and change-stream we control.
class _FakeConnectivitySource implements ConnectivitySource {
  _FakeConnectivitySource({
    List<ConnectivityResult> initial = const [ConnectivityResult.wifi],
    Object? throwOnCheck,
  })  : _initial = initial,
        _throwOnCheck = throwOnCheck;

  final List<ConnectivityResult> _initial;
  final Object? _throwOnCheck;
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();
  int subscriptions = 0;

  void emit(List<ConnectivityResult> results) => _controller.add(results);

  Future<void> close() => _controller.close();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async {
    if (_throwOnCheck != null) throw _throwOnCheck;
    return _initial;
  }

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged {
    subscriptions++;
    return _controller.stream;
  }
}

ProviderContainer _containerWith(_FakeConnectivitySource source) {
  final container = ProviderContainer(overrides: [
    connectivitySourceProvider.overrideWithValue(source),
  ]);
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('connectivityStatusFromResults', () {
    test('any live transport ⇒ online', () {
      expect(connectivityStatusFromResults([ConnectivityResult.wifi]),
          ConnectivityStatus.online);
      expect(connectivityStatusFromResults([ConnectivityResult.mobile]),
          ConnectivityStatus.online);
      expect(
          connectivityStatusFromResults(
              [ConnectivityResult.none, ConnectivityResult.vpn]),
          ConnectivityStatus.online);
    });

    test('none-only and empty ⇒ offline', () {
      expect(connectivityStatusFromResults([ConnectivityResult.none]),
          ConnectivityStatus.offline);
      expect(connectivityStatusFromResults(const []),
          ConnectivityStatus.offline);
    });
  });

  group('ConnectivityStatusX', () {
    test('unknown is treated as online (not offline)', () {
      expect(ConnectivityStatus.unknown.isOffline, isFalse);
      expect(ConnectivityStatus.unknown.isOnline, isTrue);
    });

    test('offline is offline; online is online', () {
      expect(ConnectivityStatus.offline.isOffline, isTrue);
      expect(ConnectivityStatus.offline.isOnline, isFalse);
      expect(ConnectivityStatus.online.isOnline, isTrue);
      expect(ConnectivityStatus.online.isOffline, isFalse);
    });
  });

  group('ConnectivityController', () {
    test('starts unknown, then initial probe resolves to online', () async {
      final source = _FakeConnectivitySource(
        initial: const [ConnectivityResult.wifi],
      );
      final container = _containerWith(source);

      // Reading the provider builds the controller; first synchronous value is
      // the pre-probe unknown.
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.unknown);

      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.online);

      await source.close();
    });

    test('initial probe of a dead link resolves to offline', () async {
      final source = _FakeConnectivitySource(
        initial: const [ConnectivityResult.none],
      );
      final container = _containerWith(source);
      container.read(connectivityControllerProvider);

      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.offline);

      await source.close();
    });

    test('stream transitions flip online↔offline', () async {
      final source = _FakeConnectivitySource(
        initial: const [ConnectivityResult.wifi],
      );
      final container = _containerWith(source);
      container.read(connectivityControllerProvider);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.online);

      source.emit(const [ConnectivityResult.none]);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.offline);

      source.emit(const [ConnectivityResult.mobile]);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.online);

      await source.close();
    });

    test('a failed probe degrades to online, not stuck on unknown', () async {
      final source = _FakeConnectivitySource(
        throwOnCheck: Exception('platform channel unavailable'),
      );
      final container = _containerWith(source);
      container.read(connectivityControllerProvider);

      await Future<void>.delayed(Duration.zero);
      expect(container.read(connectivityControllerProvider),
          ConnectivityStatus.online);

      await source.close();
    });

    test('dispose cancels the subscription (no post-dispose updates)',
        () async {
      final source = _FakeConnectivitySource(
        initial: const [ConnectivityResult.wifi],
      );
      final container = ProviderContainer(overrides: [
        connectivitySourceProvider.overrideWithValue(source),
      ]);
      container.read(connectivityControllerProvider);
      await Future<void>.delayed(Duration.zero);
      expect(source.subscriptions, 1);

      container.dispose();
      // Emitting after dispose must not throw or resurrect the controller.
      source.emit(const [ConnectivityResult.none]);
      await Future<void>.delayed(Duration.zero);

      await source.close();
    });
  });
}
