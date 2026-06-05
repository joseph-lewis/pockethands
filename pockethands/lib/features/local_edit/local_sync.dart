// Hybrid Local-EDIT PRD §4.6 / §G4 — DoD #4: "Local commits accumulate offline;
// on reconnect the user can push / open PR / hand off to a server chat, with a
// notify on completion."
//
// This is the deferred-sync layer ABOVE the diff-review controller
// (edit_review_controller.dart): once a turn's accepted hunks are materialised
// onto the working copy, this layer (a) COMMITS them to a local branch and
// accumulates those commits offline, and (b) holds a queue of deferred sync
// intents (push / open-PR / hand-off-to-server-chat) that drain when
// connectivity returns — firing a notify on each completion.
//
// PATTERN: this mirrors the shipped offline outbox (outbox_flusher.dart) — a
// durable-ish intent queue drained on the offline→online edge with a
// re-entrancy guard, oldest-first, keep-on-failure backoff — and the T-H1 SHIM
// model (edit_repo_service.dart): the REAL git commit backend (libgit2-FFI /
// pure-Dart git, §4.3) and the REAL push/PR/hand-off backend (server git-ops +
// conversation create) are INJECTED seams so this orchestration is fully
// unit-testable now with fakes, no live network and no git toolchain. The
// production backends are wired in T-H4 (commit) / T-H6 (sync); until then their
// providers are explicit `null` SHIMs (see local_sync_providers.dart).
//
// MODEL-AGNOSTIC + LANE-SAFE: nothing here touches the server Docker lane or the
// Offline-Ask read-only registry. It operates purely on a downloaded-for-edit
// working copy (T-H1) and the user's existing OAuth token plumbing (reused by
// the injected backend, never re-implemented here).

import 'package:flutter/foundation.dart';

/// The three deferred-sync actions the user can pick on reconnect (PRD §4.6):
/// push the local branch, open a PR for it, or hand the branch off to a fresh
/// server Docker chat to continue with full tooling.
enum SyncAction { push, openPr, handOff }

/// One commit accumulated on the local branch while offline (PRD §4.6 "commits
/// accumulate on a local branch"). The real SHA is produced by the injected
/// [LocalGitCommitter]; offline it simply piles up until a sync drains it.
@immutable
class LocalCommit {
  const LocalCommit({
    required this.sha,
    required this.repoKey,
    required this.branch,
    required this.message,
    this.createdAt,
  });

  /// Commit SHA reported by the local-git backend.
  final String sha;

  /// The downloaded-for-edit project this commit belongs to (T-H1 repo key).
  final String repoKey;

  /// The local branch the commit landed on.
  final String branch;

  /// First line of the commit message (what the UI shows in the pending list).
  final String message;

  /// When the commit was made (nullable so tests stay deterministic — the
  /// runtime stamps it).
  final DateTime? createdAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalCommit &&
          other.sha == sha &&
          other.repoKey == repoKey &&
          other.branch == branch &&
          other.message == message &&
          other.createdAt == createdAt);

  @override
  int get hashCode => Object.hash(sha, repoKey, branch, message, createdAt);

  @override
  String toString() =>
      'LocalCommit(sha: $sha, repoKey: $repoKey, branch: $branch, '
      'message: $message)';
}

/// Commits the accepted+materialised changes of an EDIT turn to a local branch
/// (PRD §G4 / T-H4). Abstracted so [LocalSyncService] is unit-testable with a
/// fake; the REAL backend (libgit2-FFI / pure-Dart git, §4.3) lands in T-H4 and
/// reuses the existing OAuth token for the later push — no new credential
/// surface, and tokens NEVER reach a log (PRD risk row).
abstract class LocalGitCommitter {
  /// Commit the current working-copy state of [repoRoot] onto [branch] with
  /// [message]. Returns the resulting [LocalCommit]. Throws to abort (the
  /// service surfaces the failure; nothing is accumulated).
  Future<LocalCommit> commit({
    required String repoRoot,
    required String repoKey,
    required String branch,
    required String message,
  });
}

/// A queued deferred-sync intent (PRD §4.6). Created while offline (or online,
/// to run immediately), held until a drain performs it.
@immutable
class SyncRequest {
  const SyncRequest({
    required this.repoKey,
    required this.branch,
    required this.action,
    this.title,
    this.body,
    this.targetBranch,
  });

  final String repoKey;

  /// The local branch to push / open a PR for / hand off.
  final String branch;
  final SyncAction action;

  /// PR title/body ([SyncAction.openPr] only; ignored otherwise).
  final String? title;
  final String? body;

  /// PR/hand-off target branch (defaults handled by the backend when null).
  final String? targetBranch;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncRequest &&
          other.repoKey == repoKey &&
          other.branch == branch &&
          other.action == action &&
          other.title == title &&
          other.body == body &&
          other.targetBranch == targetBranch);

  @override
  int get hashCode =>
      Object.hash(repoKey, branch, action, title, body, targetBranch);

  @override
  String toString() =>
      'SyncRequest(repoKey: $repoKey, branch: $branch, action: $action)';
}

/// The outcome of attempting one [SyncRequest]. Sealed so callers
/// (controller/UI/tests) switch exhaustively.
@immutable
sealed class SyncOutcome {
  const SyncOutcome({required this.request});

  /// The request this outcome is for (so a drain report can correlate).
  final SyncRequest request;

  /// True for the terminal-success variants the notify lane announces.
  bool get isComplete => this is SyncPushed || this is SyncPrOpened || this is SyncHandedOff;
}

/// `SyncAction.push` succeeded — the branch is on the remote.
@immutable
class SyncPushed extends SyncOutcome {
  const SyncPushed({required super.request, required this.remote});
  final String remote;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncPushed &&
          other.request == request &&
          other.remote == remote);

  @override
  int get hashCode => Object.hash(request, remote);

  @override
  String toString() => 'SyncPushed(${request.branch} → $remote)';
}

/// `SyncAction.openPr` succeeded — a PR is open at [url].
@immutable
class SyncPrOpened extends SyncOutcome {
  const SyncPrOpened({
    required super.request,
    required this.url,
    required this.provider,
  });
  final String url;
  final String provider;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncPrOpened &&
          other.request == request &&
          other.url == url &&
          other.provider == provider);

  @override
  int get hashCode => Object.hash(request, url, provider);

  @override
  String toString() => 'SyncPrOpened($url)';
}

/// `SyncAction.handOff` succeeded — a fresh server Docker chat was created on
/// the pushed branch so the user can continue with full tooling (PRD §4.6).
@immutable
class SyncHandedOff extends SyncOutcome {
  const SyncHandedOff({required super.request, required this.conversationId});
  final String conversationId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncHandedOff &&
          other.request == request &&
          other.conversationId == conversationId);

  @override
  int get hashCode => Object.hash(request, conversationId);

  @override
  String toString() => 'SyncHandedOff($conversationId)';
}

/// The drain ran while offline — the request stays queued, no notify fires.
@immutable
class SyncDeferredOffline extends SyncOutcome {
  const SyncDeferredOffline({required super.request});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncDeferredOffline && other.request == request);

  @override
  int get hashCode => request.hashCode;

  @override
  String toString() => 'SyncDeferredOffline(${request.branch})';
}

/// The backend threw — the request stays queued for a later retry; no notify.
@immutable
class SyncFailed extends SyncOutcome {
  const SyncFailed({required super.request, required this.message});
  final String message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncFailed &&
          other.request == request &&
          other.message == message);

  @override
  int get hashCode => Object.hash(request, message);

  @override
  String toString() => 'SyncFailed(${request.branch}: $message)';
}

/// Performs ONE deferred-sync action against the server (PRD §4.6 / T-H6).
/// Abstracted so [LocalSyncService] is testable with a fake; the production impl
/// (deferred to T-H6) drives the existing `GitOpsApi` push/pull-request
/// endpoints and the conversation-create lane for hand-off, reusing the active
/// account's OAuth/JWT. Each method returns the matching success [SyncOutcome]
/// or THROWS on failure (the service maps a throw to [SyncFailed], keeps the
/// row queued, and stops the drain — backoff, mirroring the outbox flusher).
abstract class DeferredSyncBackend {
  Future<SyncPushed> push(SyncRequest request);
  Future<SyncPrOpened> openPullRequest(SyncRequest request);
  Future<SyncHandedOff> handOff(SyncRequest request);
}

/// Fired exactly once per COMPLETED sync (PRD §4.6 "notify on completion").
/// Production binds this to the notify lane; tests assert it fires once per
/// success and never on offline/failed drains.
typedef SyncNotify = void Function(SyncOutcome outcome);

/// A drain pass's outcomes, in queue order (for diagnostics/tests).
@immutable
class SyncDrainReport {
  const SyncDrainReport(this.outcomes);
  final List<SyncOutcome> outcomes;

  int get completed => outcomes.where((o) => o.isComplete).length;
  int get failed => outcomes.whereType<SyncFailed>().length;
  int get deferred => outcomes.whereType<SyncDeferredOffline>().length;
  bool get didAnything => completed > 0 || failed > 0;
}

/// Accumulates offline local commits and drains the deferred-sync queue on
/// reconnect, firing [notify] on each completion (PRD §4.6 / DoD #4).
///
/// Backend-agnostic + model-agnostic: the local-git commit and the
/// push/PR/hand-off network calls are injected seams, so the SAME service drives
/// a libgit2 backend or a pure-Dart one, and a real `GitOpsApi` or a fake. The
/// queue + commit log are held in-memory here; the durable source of truth for
/// commits is the working copy's real `.git` (the backend's job).
class LocalSyncService {
  LocalSyncService({
    required this.committer,
    required this.backend,
    this.notify,
  });

  /// Commits accepted changes to the local branch (T-H4 backend).
  final LocalGitCommitter committer;

  /// Performs push / PR / hand-off (T-H6 backend).
  final DeferredSyncBackend backend;

  /// Fired once per completed sync. Null = no-op (e.g. before the notify lane is
  /// bound).
  final SyncNotify? notify;

  final List<LocalCommit> _commits = <LocalCommit>[];
  final List<SyncRequest> _queue = <SyncRequest>[];
  bool _draining = false;

  /// Local commits accumulated this session, oldest-first (PRD §4.6).
  List<LocalCommit> get pendingCommits => List.unmodifiable(_commits);

  /// Deferred-sync intents still queued, oldest-first.
  List<SyncRequest> get pendingSync => List.unmodifiable(_queue);

  bool get hasPendingSync => _queue.isNotEmpty;

  /// Commit [repoRoot]'s current accepted state onto [branch] and accumulate it.
  /// Returns the new [LocalCommit]; rethrows a backend failure (nothing is
  /// accumulated on failure).
  Future<LocalCommit> commitLocally({
    required String repoRoot,
    required String repoKey,
    required String branch,
    required String message,
  }) async {
    final commit = await committer.commit(
      repoRoot: repoRoot,
      repoKey: repoKey,
      branch: branch,
      message: message,
    );
    _commits.add(commit);
    return commit;
  }

  /// Queue a deferred-sync intent (push / PR / hand-off). De-duplicates an
  /// identical pending request so a double-tap doesn't enqueue twice.
  void enqueueSync(SyncRequest request) {
    if (_queue.contains(request)) return;
    _queue.add(request);
  }

  /// Drain the deferred-sync queue oldest-first (PRD §4.6, mirrors the outbox
  /// flusher). When [online] is false every queued request is reported
  /// [SyncDeferredOffline] and KEPT — there is no point hitting a dead link.
  /// When online, each request is performed via [backend]; a success is removed
  /// from the queue and [notify] fires once for it; a failure is reported
  /// [SyncFailed], KEPT queued, and STOPS the drain (backoff — the next
  /// →online/app-start trigger retries from the oldest). Never throws.
  Future<SyncDrainReport> drain({required bool online}) async {
    // Re-entrancy guard: collapse concurrent triggers to one drain so a request
    // is never performed (and notified) twice.
    if (_draining) return const SyncDrainReport(<SyncOutcome>[]);
    _draining = true;
    try {
      final outcomes = <SyncOutcome>[];
      if (!online) {
        for (final request in _queue) {
          outcomes.add(SyncDeferredOffline(request: request));
        }
        return SyncDrainReport(outcomes);
      }
      // Snapshot oldest-first; mutate _queue as each succeeds so a concurrent
      // enqueue lands after the in-flight set.
      final pending = List<SyncRequest>.from(_queue);
      for (final request in pending) {
        final SyncOutcome outcome;
        try {
          outcome = await _perform(request);
        } catch (e) {
          // Transport/server failure — keep the row, stop draining (backoff).
          outcomes.add(SyncFailed(request: request, message: e.toString()));
          return SyncDrainReport(outcomes);
        }
        _queue.remove(request);
        outcomes.add(outcome);
        // Notify exactly once per completed sync.
        notify?.call(outcome);
      }
      return SyncDrainReport(outcomes);
    } finally {
      _draining = false;
    }
  }

  Future<SyncOutcome> _perform(SyncRequest request) {
    switch (request.action) {
      case SyncAction.push:
        return backend.push(request);
      case SyncAction.openPr:
        return backend.openPullRequest(request);
      case SyncAction.handOff:
        return backend.handOff(request);
    }
  }
}
