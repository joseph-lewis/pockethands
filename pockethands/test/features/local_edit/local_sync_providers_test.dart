// Hybrid Local-EDIT PRD §4.6 / DoD #4 — the deferred-sync Riverpod seam:
//   - the SHIM providers leave the service `null` until both backends are wired,
//   - [LocalSyncController] drains the queue on the CONFIRMED offline→online
//     edge (mirroring the outbox flusher) and stays a no-op while offline / when
//     the queue is empty / when the service is a SHIM.
//
// Connectivity is driven through a fake [ConnectivitySource] so the edge is
// deterministic with no platform channel.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/local_edit/local_sync.dart';
import 'package:pockethands/features/local_edit/local_sync_providers.dart';

class _FakeConnectivitySource implements ConnectivitySource {
  final StreamController<List<ConnectivityResult>> _c =
      StreamController<List<ConnectivityResult>>.broadcast();
  void emit(List<ConnectivityResult> r) => _c.add(r);
  Future<void> close() => _c.close();
  @override
  // Start CONFIRMED offline so the offline→online edge is exercisable.
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.none];
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => _c.stream;
}

class _RecordingCommitter implements LocalGitCommitter {
  @override
  Future<LocalCommit> commit({
    required String repoRoot,
    required String repoKey,
    required String branch,
    required String message,
  }) async =>
      LocalCommit(sha: 'x', repoKey: repoKey, branch: branch, message: message);
}

class _RecordingBackend implements DeferredSyncBackend {
  final List<SyncRequest> pushed = <SyncRequest>[];
  @override
  Future<SyncPushed> push(SyncRequest request) async {
    pushed.add(request);
    return SyncPushed(request: request, remote: 'origin');
  }

  @override
  Future<SyncPrOpened> openPullRequest(SyncRequest request) async =>
      SyncPrOpened(request: request, url: 'u', provider: 'github');

  @override
  Future<SyncHandedOff> handOff(SyncRequest request) async =>
      SyncHandedOff(request: request, conversationId: 'c');
}

void main() {
  test('service provider is null while either backend is a SHIM', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(localSyncServiceProvider), isNull);
  });

  test('service provider wires once both backends are overridden', () {
    final container = ProviderContainer(overrides: [
      localGitCommitterProvider.overrideWithValue(_RecordingCommitter()),
      deferredSyncBackendProvider.overrideWithValue(_RecordingBackend()),
    ]);
    addTearDown(container.dispose);
    expect(container.read(localSyncServiceProvider), isNotNull);
  });

  test('controller drains the queue on the offline→online edge', () async {
    final source = _FakeConnectivitySource(); // starts offline (none)
    addTearDown(source.close);
    final backend = _RecordingBackend();
    final notified = <SyncOutcome>[];
    final container = ProviderContainer(overrides: [
      connectivitySourceProvider.overrideWithValue(source),
      localGitCommitterProvider.overrideWithValue(_RecordingCommitter()),
      deferredSyncBackendProvider.overrideWithValue(backend),
      syncNotifyProvider.overrideWithValue(notified.add),
    ]);
    addTearDown(container.dispose);

    // Settle the initial probe to CONFIRMED offline first so the app-start
    // drain defers rather than treating the pre-probe `unknown` as online.
    container.read(connectivityControllerProvider);
    await pumpEventQueue();
    expect(container.read(connectivityControllerProvider).isOffline, isTrue);

    // Queue a sync intent while offline, then mount the controller.
    final service = container.read(localSyncServiceProvider)!;
    service.enqueueSync(const SyncRequest(
        repoKey: 'github:o/r', branch: 'edit/feat', action: SyncAction.push));
    container.read(localSyncControllerProvider);
    await pumpEventQueue();
    expect(backend.pushed, isEmpty, reason: 'no drain while offline');

    // Flip online — the edge fires a drain.
    source.emit([ConnectivityResult.wifi]);
    await pumpEventQueue();

    expect(backend.pushed, hasLength(1));
    expect(service.pendingSync, isEmpty);
    expect(notified.single, isA<SyncPushed>());
  });

  test('controller is a safe no-op when nothing is queued', () async {
    final source = _FakeConnectivitySource();
    addTearDown(source.close);
    final container = ProviderContainer(overrides: [
      connectivitySourceProvider.overrideWithValue(source),
      localGitCommitterProvider.overrideWithValue(_RecordingCommitter()),
      deferredSyncBackendProvider.overrideWithValue(_RecordingBackend()),
    ]);
    addTearDown(container.dispose);
    container.read(localSyncControllerProvider);
    await pumpEventQueue();
    source.emit([ConnectivityResult.wifi]);
    await pumpEventQueue();
    // No throw, report stays empty.
    expect(container.read(localSyncControllerProvider).didAnything, isFalse);
  });
}
