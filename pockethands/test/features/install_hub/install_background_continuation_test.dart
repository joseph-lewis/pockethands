// T9 (a) — Android background-continuation code-path tests (PRD §3 / C5).
//
// C5 requires: "verify install/deploy continues while app is backgrounded
// (server does the work; on return the job row + SSE re-attach)." The a-leg of
// the a/b split is the CODE-PATH proof (no device); the b-leg (live-device
// Marionette) is HUMAN-class / budget-bound and deferred (see the follow-up
// note in the tracker + guardrails).
//
// The mechanism under test is entirely client-side and offline-testable: the
// backgrounded build/deploy job lives in the `background_jobs` drift table
// (survives dismissing the sheet AND the app being backgrounded/killed), and on
// return the Install Hub row RE-ATTACHES to `installing` purely by re-reading
// that table via [runningBackgroundJobsForRepoProvider] →
// [installRowStateProvider]. No in-memory job registry is consulted (§6), so
// backgrounding cannot lose the job.
//
// These tests exercise the REAL provider graph against a REAL in-memory drift
// database (NOT scripted [installRowStateProvider] overrides), so they prove the
// actual re-attach wiring — which is the point of C5.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart'
    show activeAccountIdProvider;
import 'package:pockethands/features/install_hub/install_manifest_service.dart';
import 'package:pockethands/features/install_hub/install_row_state.dart';

const _accountId = 'github:42';
const _repo = 'owner/repo';

/// A container whose account scope is fixed and whose drift database is a fresh
/// in-memory instance, so the row-state provider reads the SAME db this test
/// writes background jobs to.
ProviderContainer _containerWith(AppDatabase db) {
  final container = ProviderContainer(
    overrides: <Override>[
      activeAccountIdProvider.overrideWithValue(_accountId),
      appDatabaseProvider.overrideWithValue(db),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

InstallRowKey _apkRow({String moduleDir = 'app'}) => InstallRowKey(
      repoFullName: _repo,
      kind: InstallTargetKind.apk,
      moduleDir: moduleDir,
      manifestRef: 'build-99',
    );

/// Registers a running background job for [moduleDir], simulating a build/deploy
/// that was kicked off then left running while the app was backgrounded.
Future<void> _startBackgroundJob(
  AppDatabase db, {
  required String jobId,
  String kind = 'apk_build',
  String? moduleDir = 'app',
}) {
  return db.backgroundJobsDao.upsert(
    BackgroundJobsCompanion.insert(
      accountId: _accountId,
      jobId: jobId,
      kind: kind,
      repoFullName: _repo,
      gitProvider: 'github',
      startedAt: DateTime.now(),
      moduleDir: Value(moduleDir),
    ),
  );
}

/// Reads the current [InstallRowState] the provider computes, after letting the
/// underlying drift streams emit their first value.
Future<InstallRowState> _readRowState(
  ProviderContainer container,
  InstallRowKey key,
) async {
  // Prime the two family stream providers the row-state joins, then let the
  // event loop flush their first emission into the Provider.
  container.listen(installRowStateProvider(key), (_, _) {});
  await Future<void>.delayed(const Duration(milliseconds: 20));
  return container.read(installRowStateProvider(key));
}

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    // Force schema migration to the latest version (background_jobs present).
    await db.select(db.backgroundJobs).get();
  });

  tearDown(() async {
    await db.close();
  });

  group('C5 background-continuation code path (T9a)', () {
    test(
        'a job started before backgrounding re-attaches to installing on return',
        () async {
      // Arrange: a build was kicked off; the app is then backgrounded. The job
      // row persists in drift regardless of app lifecycle.
      await _startBackgroundJob(db, jobId: 'build_bg_1', moduleDir: 'app');

      // Act: the app returns to foreground → a FRESH provider container (as if
      // the Hub page was re-entered / the widget tree rebuilt) reads state.
      final container = _containerWith(db);
      final state = await _readRowState(container, _apkRow());

      // Assert: the row is back in `installing` purely from the persisted job.
      expect(state, InstallRowState.installing);
    });

    test('a repo-wide job (null moduleDir) re-attaches every row', () async {
      // A job with no moduleDir matches any row of the repo (repo-wide build).
      await _startBackgroundJob(db, jobId: 'build_bg_wide', moduleDir: null);

      final container = _containerWith(db);

      expect(
        await _readRowState(container, _apkRow(moduleDir: 'app')),
        InstallRowState.installing,
      );
      expect(
        await _readRowState(container, _apkRow(moduleDir: 'wear')),
        InstallRowState.installing,
      );
    });

    test('a job for a DIFFERENT module does not re-attach this row', () async {
      await _startBackgroundJob(db, jobId: 'build_bg_other', moduleDir: 'wear');

      final container = _containerWith(db);
      final state = await _readRowState(container, _apkRow(moduleDir: 'app'));

      // No installed row + no matching running job ⇒ installable.
      expect(state, InstallRowState.installable);
    });

    test(
        'when the backgrounded job completes the row leaves installing '
        '(no phantom ring after the server finished)', () async {
      await _startBackgroundJob(db, jobId: 'build_bg_2', moduleDir: 'app');
      final container = _containerWith(db);
      expect(
        await _readRowState(container, _apkRow()),
        InstallRowState.installing,
      );

      // The server finished while we were away → the job flips to completed.
      await db.backgroundJobsDao
          .markCompleted(_accountId, 'build_bg_2', 'https://example.com/apk');

      // A subsequent read (page re-entry / stream tick) no longer sees a
      // RUNNING job, so the row falls back to installable (nothing installed
      // in the drift installed_targets table in this test).
      expect(
        await _readRowState(container, _apkRow()),
        InstallRowState.installable,
      );
    });

    test('a job is account-fenced — another account never sees it', () async {
      await _startBackgroundJob(db, jobId: 'build_bg_3', moduleDir: 'app');

      // A container scoped to a DIFFERENT account must not re-attach.
      final otherContainer = ProviderContainer(
        overrides: <Override>[
          activeAccountIdProvider.overrideWithValue('github:999'),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(otherContainer.dispose);

      final state = await _readRowState(otherContainer, _apkRow());
      expect(state, InstallRowState.installable);
    });
  });
}
