// Hybrid Local-EDIT PRD §4.6 / DoD #4 — Riverpod seam for the deferred-sync
// layer (local-commit accumulation + push/PR/hand-off on reconnect + notify).
//
// Mirrors two shipped patterns:
//   1. The T-H1 SHIM seam (edit_repo_providers.dart): the production local-git
//      commit backend (libgit2-FFI / pure-Dart git, §4.3) is decided in T-H4 and
//      the production push/PR/hand-off backend (server `GitOpsApi` +
//      conversation-create) is wired in T-H6. Until then both are explicit
//      `null` SHIMs so a UI shows a "sync coming soon" state instead of
//      pretending to push; tests override them with fakes.
//   2. The offline outbox controller (outbox_flusher.dart): a [Notifier] that
//      drains the deferred-sync queue on the CONFIRMED offline→online edge (plus
//      a best-effort app-start drain), firing the notify lane on each
//      completion. Reuses [connectivityControllerProvider] — never re-implements
//      connectivity.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/connectivity/connectivity_controller.dart';
import 'local_sync.dart';

/// SHIM (T-H4): the production local-git commit backend does not exist yet, so
/// the commit path has no engine. Stays `null` (unavailable) until T-H4 wires
/// libgit2-FFI / pure-Dart git; a surface shows a "coming soon" note instead of
/// pretending to commit. Tests override it with a fake [LocalGitCommitter].
final localGitCommitterProvider = Provider<LocalGitCommitter?>((ref) => null);

/// SHIM (T-H6): the production push/PR/hand-off backend (server `GitOpsApi` +
/// conversation-create over the active account's OAuth/JWT) is wired in T-H6.
/// Until then `null` (unavailable). Tests override it with a fake
/// [DeferredSyncBackend].
final deferredSyncBackendProvider =
    Provider<DeferredSyncBackend?>((ref) => null);

/// The notify hook fired once per completed sync (PRD §4.6 "notify on
/// completion"). Default is a no-op; the notify lane binds a real presenter in a
/// later wiring step, and tests override it to assert single-fire semantics.
final syncNotifyProvider = Provider<SyncNotify>((ref) => (_) {});

/// The deferred-sync service, or `null` while either backend SHIM is unwired.
/// Process-wide (commit log + sync queue accumulate across the session), so it's
/// a plain `Provider` whose instance is stable until a backend override changes.
final localSyncServiceProvider = Provider<LocalSyncService?>((ref) {
  final committer = ref.watch(localGitCommitterProvider);
  final backend = ref.watch(deferredSyncBackendProvider);
  if (committer == null || backend == null) return null;
  return LocalSyncService(
    committer: committer,
    backend: backend,
    notify: ref.watch(syncNotifyProvider),
  );
});

/// Mounts the deferred-sync triggers (PRD §4.6): one best-effort drain on app
/// start plus a drain on every CONFIRMED offline→online edge. Read once during
/// bootstrap so the triggers are live for the whole session (mirrors
/// [OutboxFlushController]).
class LocalSyncController extends Notifier<SyncDrainReport> {
  @override
  SyncDrainReport build() {
    // Drain on the offline→online edge only (not on unknown→online — the
    // app-start drain below covers first launch). Identical gating to the
    // outbox flusher so the two stay behaviourally consistent.
    ref.listen<ConnectivityStatus>(connectivityControllerProvider,
        (prev, next) {
      if ((prev?.isOffline ?? false) && next.isOnline) {
        unawaited(drainNow());
      }
    });
    unawaited(drainNow());
    return const SyncDrainReport(<SyncOutcome>[]);
  }

  /// Drain the queue against the live providers. No-op when the service is
  /// unwired (SHIM) or there is nothing queued. Passes the CONFIRMED-online
  /// signal so an offline drain defers rather than hammering a dead link.
  Future<void> drainNow() async {
    final service = ref.read(localSyncServiceProvider);
    if (service == null) return;
    if (!service.hasPendingSync) return;
    final online = !ref.read(connectivityControllerProvider).isOffline;
    final report = await service.drain(online: online);
    if (report.didAnything) state = report;
  }
}

final localSyncControllerProvider =
    NotifierProvider<LocalSyncController, SyncDrainReport>(
  LocalSyncController.new,
);
