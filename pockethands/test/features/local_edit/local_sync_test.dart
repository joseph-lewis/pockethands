// Hybrid Local-EDIT PRD §4.6 / DoD #4 — the deferred-sync layer: local commits
// accumulate offline; on reconnect the queue drains (push / open-PR / hand-off)
// firing a notify on each completion. Backends are injected fakes (no live
// network, no git toolchain) so the FULL accumulate→queue→drain→notify
// orchestration is exercised deterministically.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_edit/local_sync.dart';

/// Fake committer: produces a deterministic SHA per call, or throws when armed.
class _FakeCommitter implements LocalGitCommitter {
  int _n = 0;
  bool throwNext = false;
  final List<String> messages = <String>[];

  @override
  Future<LocalCommit> commit({
    required String repoRoot,
    required String repoKey,
    required String branch,
    required String message,
  }) async {
    if (throwNext) {
      throwNext = false;
      throw StateError('commit backend down');
    }
    messages.add(message);
    return LocalCommit(
      sha: 'sha${_n++}',
      repoKey: repoKey,
      branch: branch,
      message: message,
    );
  }
}

/// Fake sync backend: records calls and either succeeds or throws per action.
class _FakeBackend implements DeferredSyncBackend {
  final List<SyncRequest> pushed = <SyncRequest>[];
  final List<SyncRequest> prs = <SyncRequest>[];
  final List<SyncRequest> handoffs = <SyncRequest>[];
  bool failPush = false;

  @override
  Future<SyncPushed> push(SyncRequest request) async {
    if (failPush) throw StateError('non_fast_forward');
    pushed.add(request);
    return SyncPushed(request: request, remote: 'origin');
  }

  @override
  Future<SyncPrOpened> openPullRequest(SyncRequest request) async {
    prs.add(request);
    return SyncPrOpened(
      request: request,
      url: 'https://example.test/pr/1',
      provider: 'github',
    );
  }

  @override
  Future<SyncHandedOff> handOff(SyncRequest request) async {
    handoffs.add(request);
    return SyncHandedOff(request: request, conversationId: 'conv-1');
  }
}

void main() {
  late _FakeCommitter committer;
  late _FakeBackend backend;
  late List<SyncOutcome> notified;
  late LocalSyncService service;

  setUp(() {
    committer = _FakeCommitter();
    backend = _FakeBackend();
    notified = <SyncOutcome>[];
    service = LocalSyncService(
      committer: committer,
      backend: backend,
      notify: notified.add,
    );
  });

  SyncRequest req(SyncAction action, {String branch = 'edit/feat'}) =>
      SyncRequest(repoKey: 'github:o/r', branch: branch, action: action);

  group('local commit accumulation', () {
    test('commits accumulate offline oldest-first', () async {
      await service.commitLocally(
          repoRoot: '/r', repoKey: 'github:o/r', branch: 'edit/feat', message: 'one');
      await service.commitLocally(
          repoRoot: '/r', repoKey: 'github:o/r', branch: 'edit/feat', message: 'two');
      expect(service.pendingCommits.map((c) => c.message), ['one', 'two']);
      expect(service.pendingCommits.map((c) => c.sha), ['sha0', 'sha1']);
    });

    test('a failed commit accumulates nothing and rethrows', () async {
      committer.throwNext = true;
      await expectLater(
        service.commitLocally(
            repoRoot: '/r',
            repoKey: 'github:o/r',
            branch: 'edit/feat',
            message: 'x'),
        throwsStateError,
      );
      expect(service.pendingCommits, isEmpty);
    });
  });

  group('drain — offline defers', () {
    test('offline drain keeps every request queued and never notifies', () async {
      service.enqueueSync(req(SyncAction.push));
      final report = await service.drain(online: false);
      expect(report.outcomes.single, isA<SyncDeferredOffline>());
      expect(report.completed, 0);
      expect(report.deferred, 1);
      expect(service.hasPendingSync, isTrue); // still queued
      expect(notified, isEmpty);
    });
  });

  group('drain — online performs + notifies once', () {
    test('push drains, dequeues, and notifies exactly once', () async {
      service.enqueueSync(req(SyncAction.push));
      final report = await service.drain(online: true);
      expect(report.outcomes.single, isA<SyncPushed>());
      expect(backend.pushed, hasLength(1));
      expect(service.pendingSync, isEmpty);
      expect(notified, hasLength(1));
      expect(notified.single, isA<SyncPushed>());
    });

    test('openPr routes to the PR backend method', () async {
      service.enqueueSync(req(SyncAction.openPr));
      final report = await service.drain(online: true);
      expect(report.outcomes.single, isA<SyncPrOpened>());
      expect(backend.prs, hasLength(1));
      expect(backend.pushed, isEmpty);
      expect(notified.single, isA<SyncPrOpened>());
    });

    test('handOff routes to the hand-off backend method', () async {
      service.enqueueSync(req(SyncAction.handOff));
      final report = await service.drain(online: true);
      final out = report.outcomes.single;
      expect(out, isA<SyncHandedOff>());
      expect((out as SyncHandedOff).conversationId, 'conv-1');
      expect(backend.handoffs, hasLength(1));
    });

    test('multiple queued requests drain oldest-first, each notified once',
        () async {
      service.enqueueSync(req(SyncAction.push, branch: 'a'));
      service.enqueueSync(req(SyncAction.openPr, branch: 'b'));
      final report = await service.drain(online: true);
      expect(report.completed, 2);
      expect(service.pendingSync, isEmpty);
      expect(notified, hasLength(2));
      expect(notified[0], isA<SyncPushed>());
      expect(notified[1], isA<SyncPrOpened>());
    });
  });

  group('drain — failure backoff', () {
    test('a failed request stays queued, stops the drain, and is not notified',
        () async {
      backend.failPush = true;
      service.enqueueSync(req(SyncAction.push, branch: 'a'));
      service.enqueueSync(req(SyncAction.openPr, branch: 'b'));
      final report = await service.drain(online: true);
      // Push fails first → SyncFailed and the drain stops before the PR.
      expect(report.outcomes.single, isA<SyncFailed>());
      expect(report.failed, 1);
      expect(service.pendingSync, hasLength(2)); // both kept (backoff)
      expect(notified, isEmpty); // nothing completed
    });

    test('a retry after the backend recovers drains the kept queue', () async {
      backend.failPush = true;
      service.enqueueSync(req(SyncAction.push));
      await service.drain(online: true);
      expect(service.hasPendingSync, isTrue);
      backend.failPush = false;
      final report = await service.drain(online: true);
      expect(report.completed, 1);
      expect(service.pendingSync, isEmpty);
      expect(notified.single, isA<SyncPushed>());
    });
  });

  group('enqueue de-dup', () {
    test('an identical pending request is not enqueued twice', () async {
      service.enqueueSync(req(SyncAction.push));
      service.enqueueSync(req(SyncAction.push));
      expect(service.pendingSync, hasLength(1));
    });
  });

  test('a null notify hook is a safe no-op on completion', () async {
    final s = LocalSyncService(committer: committer, backend: backend);
    s.enqueueSync(req(SyncAction.push));
    final report = await s.drain(online: true);
    expect(report.completed, 1);
    expect(s.pendingSync, isEmpty);
  });
}
