// Offline prompt outbox flusher (PRD §4.6 / §5 T-C9, Issue #14). Drains the
// durable [OutboxRepository] to the server when connectivity returns. This is
// the "auto-flush on reconnect" half of the offline-enqueue pair: the composer
// buffers a prompt while offline; this flusher POSTs it once a link is back, at
// which point the message becomes a normal server-side message and the existing
// events poll reconciles the queued bubble away.
//
// DRAIN CONTRACT (PRD §4.6 + tracker T-C9):
//   - OLDEST-FIRST: rows come back FIFO (by surrogate id) so the user's offline
//     messages land in the order they were typed.
//   - DELETE-ON-SUCCESS: a delivered row is deleted inside the same step that
//     POSTed it, so a re-entrant drain (app-start + reconnect firing at once)
//     can never double-send it (R4).
//   - RE-ENTRANCY GUARD: a single [_flushing] latch means two triggers collapse
//     to one in-flight drain — the second is a no-op, not a duplicate POST.
//   - BACKOFF ON FAILURE: a network/transport failure bumps the row's `attempts`
//     and STOPS the drain (we don't hammer the rest of the queue on a flaky
//     link); the next →online / app-start trigger retries from the oldest row.
//     A row that has exhausted [kOutboxMaxAttempts] is skipped (not retried,
//     not deleted) so a single poison prompt can't wedge the whole queue.
//   - 10/CONV CAP: at most [kOutboxPerConversationCap] prompts are flushed for
//     any one conversation per drain (mirrors the server's pending cap).
//   - AUTH STOP: a 401/403 means the session is gone — stop the drain and keep
//     every row buffered for after the user re-authenticates.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import '../../core/server/server_config.dart';
import 'outbox_repository.dart';
import 'send_message_service.dart';

/// PRD §4.6 "capped retry": after this many failed flush attempts a row is left
/// queued but no longer retried automatically (it would need a manual resend),
/// so one undeliverable prompt can't block younger ones forever.
const int kOutboxMaxAttempts = 5;

/// The send seam the flusher drives. Decoupled from [SendMessageService] /
/// baseUrl so unit tests inject a fake without a Dio. Returns the same typed
/// [SendMessageResult] the composer's immediate-send path uses.
typedef OutboxSend = Future<SendMessageResult> Function({
  required String conversationId,
  required String text,
});

/// Outcome of one [OutboxFlusher.flush] pass — purely informational
/// (surfaced via [OutboxFlushController] state for diagnostics/tests).
class OutboxFlushReport {
  const OutboxFlushReport({
    this.sent = 0,
    this.failed = 0,
    this.skipped = 0,
  });

  /// Rows successfully POSTed + deleted this drain.
  final int sent;

  /// Rows whose POST failed this drain (kept queued, `attempts` bumped).
  final int failed;

  /// Rows skipped this drain (exhausted attempts or over the 10/conv cap).
  final int skipped;

  bool get didAnything => sent > 0 || failed > 0;
}

class OutboxFlusher {
  OutboxFlusher({required this.repo, required this.send});

  final OutboxRepository repo;
  final OutboxSend send;

  bool _flushing = false;

  /// Drain the outbox for [scope] oldest-first. A null scope (signed out) or an
  /// already-running drain is a no-op. Never throws.
  Future<OutboxFlushReport> flush({required String? scope}) async {
    if (scope == null) return const OutboxFlushReport();
    // Re-entrancy guard: collapse concurrent triggers to one drain so a row is
    // never POSTed twice (R4 — no duplicate flush).
    if (_flushing) return const OutboxFlushReport();
    _flushing = true;
    try {
      final rows = await repo.pending(scope); // oldest-first
      var sent = 0;
      var failed = 0;
      var skipped = 0;
      final sentPerConv = <String, int>{};
      for (final row in rows) {
        // Poison-row guard: stop auto-retrying a row that has failed too often
        // so it can't wedge the queue; younger rows behind it still get a turn.
        if (row.attempts >= kOutboxMaxAttempts) {
          skipped++;
          continue;
        }
        // 10/conv cap: don't flush an 11th for the same conversation this drain.
        final already = sentPerConv[row.conversationId] ?? 0;
        if (already >= kOutboxPerConversationCap) {
          skipped++;
          continue;
        }

        final result = await send(
          conversationId: row.conversationId,
          text: row.body,
        );

        switch (result) {
          case SendMessageOk():
            await repo.delete(row.id); // delete-on-success → no double-send
            sentPerConv[row.conversationId] = already + 1;
            sent++;
          case SendMessageUnauthorized():
            // Session gone — keep everything buffered for after re-auth.
            return OutboxFlushReport(
              sent: sent,
              failed: failed,
              skipped: skipped,
            );
          case SendMessageBusy():
          case SendMessageError():
            // Transport/server failure — bump attempts, keep the row, and stop
            // draining (backoff). The next →online/app-start trigger retries
            // from the oldest row.
            await repo.markFailure(
              row.id,
              row.attempts + 1,
              _message(result),
            );
            failed++;
            return OutboxFlushReport(
              sent: sent,
              failed: failed,
              skipped: skipped,
            );
        }
      }
      return OutboxFlushReport(sent: sent, failed: failed, skipped: skipped);
    } finally {
      _flushing = false;
    }
  }

  static String? _message(SendMessageResult r) => switch (r) {
        SendMessageBusy(:final message) => message,
        SendMessageError(:final message) => message,
        _ => null,
      };
}

@immutable
class OutboxFlushState {
  const OutboxFlushState({this.lastReport});

  /// The most recent drain's outcome, or `null` before the first flush.
  final OutboxFlushReport? lastReport;
}

/// Mounts the flusher's triggers (PRD §4.6): one best-effort drain on app
/// start (when this Notifier first builds) plus a drain on every confirmed
/// offline→online edge. Read once during bootstrap (see `GoCodeApp.initState`)
/// so the triggers are live for the whole session.
class OutboxFlushController extends Notifier<OutboxFlushState> {
  @override
  OutboxFlushState build() {
    // Drain on the offline→online edge. Only a CONFIRMED offline→online
    // transition kicks a flush — we don't flush on unknown→online (the initial
    // probe), since the app-start drain below already covers first launch.
    ref.listen<ConnectivityStatus>(connectivityControllerProvider,
        (prev, next) {
      if ((prev?.isOffline ?? false) && next.isOnline) {
        unawaited(flushNow());
      }
    });
    // App-start drain: deliver anything left queued from a previous offline
    // session as soon as we're up (fire-and-forget; offline is a no-op).
    unawaited(flushNow());
    return const OutboxFlushState();
  }

  /// Run one drain against the live providers. Skips entirely when offline
  /// (no point POSTing into a dead link) or signed out.
  Future<void> flushNow() async {
    final scope = ref.read(cacheScopeProvider);
    if (scope == null) return;
    if (ref.read(connectivityControllerProvider).isOffline) return;

    final flusher = OutboxFlusher(
      repo: ref.read(outboxRepositoryProvider),
      send: ({required conversationId, required text}) {
        final service = ref.read(sendMessageServiceProvider);
        final baseUrl = ref.read(serverConfigProvider).baseUrl;
        return service.send(
          baseUrl: baseUrl,
          conversationId: conversationId,
          text: text,
        );
      },
    );
    final report = await flusher.flush(scope: scope);
    if (report.didAnything) {
      state = OutboxFlushState(lastReport: report);
    }
  }
}

final outboxFlushControllerProvider =
    NotifierProvider<OutboxFlushController, OutboxFlushState>(
  OutboxFlushController.new,
);
