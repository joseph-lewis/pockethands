// autopilotLoopActiveProvider — exposes whether an Autopilot (Ralph) loop is
// currently live for a given conversation, so the chat page can re-theme its
// chrome to the orange Autopilot brand WITHOUT the removed Agent⇄Ralph toggle
// (PRD §6.4 "Orange Autopilot chrome (preserve, re-trigger)").
//
// Background: the orange chat theme used to key off the per-conversation
// `ComposerMode.ralph` flag set by the manual toggle. Phase 5 removes that
// toggle, so the orange identity is re-keyed off the only thing that should
// drive it now — "is an Autopilot loop active for this conversation?".
//
// The poll + predicate intentionally mirror the composer status strip: it polls
// `GET /ralph/status` on the shared status-tile cadence and maps the result
// through [ralphStripVisibleForStatus] — the same "a loop is live" predicate the
// strip uses — so the orange chrome appears for exactly the states the live-loop
// UI already surfaces (running / paused / awaiting-you / …) and collapses back
// to the neutral theme when the loop ends or no loop exists.
//
// `autoDispose.family` means the poll runs only while a chat for the given
// conversation is on screen and stops as soon as it leaves — a quiet, repo-less
// chat polls just like the existing strip/pill do, with no manual lifecycle.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/ralph_api.dart';
import '../../widgets/ralph_status_tile.dart';
import 'ralph_composer_status_strip.dart';

/// Streams `true` while an Autopilot loop is live for [conversationId], `false`
/// otherwise. Re-polls on [ralphStatusTilePollIntervalProvider]'s cadence.
///
/// Failure handling matches the strip/pill: a `404` (no loop) → `false`; any
/// other transient error (network blip, 5xx, statusCode 0) keeps the last known
/// value so the orange chrome doesn't flicker mid-poll.
final autopilotLoopActiveProvider =
    StreamProvider.autoDispose.family<bool, String>((ref, conversationId) {
  final api = ref.watch(ralphApiProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final interval = ref.watch(ralphStatusTilePollIntervalProvider);

  // Poll on a cancellable [Timer.periodic] cadence (mirrors the strip/tile,
  // which use a State-owned timer cancelled in `dispose`). Driving the cadence
  // off a real timer that `ref.onDispose` cancels — rather than an async
  // generator suspended on `Future.delayed` — means there is NO timer left
  // pending when the provider auto-disposes as the chat leaves the tree. The
  // generator form leaked its in-flight `delayed` timer past disposal, tripping
  // `!timersPending` in every widget test that mounts (and unmounts) the chat.
  final controller = StreamController<bool>();
  var active = false;
  Timer? timer;

  Future<void> poll() async {
    try {
      final s = await api.status(baseUrl: baseUrl, projectId: conversationId);
      active = ralphStripVisibleForStatus(s);
    } on RalphApiException catch (e) {
      if (e.statusCode == 404) {
        active = false;
      }
      // Any other error is transient — keep the last known value.
    } catch (_) {
      // Keep the last known value on an unexpected failure.
    }
    if (!controller.isClosed) controller.add(active);
  }

  unawaited(poll());
  timer = Timer.periodic(interval, (_) => unawaited(poll()));

  ref.onDispose(() {
    timer?.cancel();
    unawaited(controller.close());
  });

  return controller.stream;
});
