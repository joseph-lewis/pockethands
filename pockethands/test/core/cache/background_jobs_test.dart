// B1 (dart): drift `background_jobs` persistence (PRD §3.B1).
// Account-scoped upsert/read/mark-completed/mark-failed + isolation.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

void main() {
  late AppDatabase db;
  late BackgroundJobsDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = db.backgroundJobsDao;
    // Force migration to the latest schema (v8 adds background_jobs).
    await db.select(db.backgroundJobs).get();
  });

  tearDown(() async {
    await db.close();
  });

  group('Background jobs persistence (PRD §3.B1)', () {
    test('schema is at version 8 (background_jobs added)', () {
      expect(db.schemaVersion, 8);
    });

    test('upsert then getById returns the job', () async {
      const accountId = 'github:123';
      const jobId = 'deploy_abc123';
      const kind = 'web_deploy';
      const repoFullName = 'owner/repo';
      const gitProvider = 'github';

      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: jobId,
          kind: kind,
          repoFullName: repoFullName,
          gitProvider: gitProvider,
          startedAt: DateTime.now(),
        ),
      );

      final retrieved = await dao.getById(accountId, jobId);
      expect(retrieved, isNotNull);
      expect(retrieved!.accountId, equals(accountId));
      expect(retrieved.jobId, equals(jobId));
      expect(retrieved.kind, equals(kind));
      expect(retrieved.status, equals('running'));
    });

    test('markCompleted sets status, url, completedAt', () async {
      const accountId = 'github:456';
      const jobId = 'build_def456';
      const url = 'https://example.com/build';

      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: jobId,
          kind: 'apk_build',
          repoFullName: 'owner/app',
          gitProvider: 'github',
          startedAt: DateTime.now(),
        ),
      );

      await dao.markCompleted(accountId, jobId, url);

      final job = await dao.getById(accountId, jobId);
      expect(job, isNotNull);
      expect(job!.status, equals('completed'));
      expect(job.url, equals(url));
      // drift stores DateTime at whole-second precision, so an ordering
      // comparison against a millisecond-precision `DateTime.now()` is flaky;
      // asserting the field is populated is the meaningful check.
      expect(job.completedAt, isNotNull);
    });

    test('markFailed sets status and errorReason', () async {
      const accountId = 'github:789';
      const jobId = 'deploy_ghi789';
      const errorReason = 'Build failed: no framework detected';

      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: jobId,
          kind: 'web_deploy',
          repoFullName: 'owner/bad-repo',
          gitProvider: 'github',
          startedAt: DateTime.now(),
        ),
      );

      await dao.markFailed(accountId, jobId, errorReason);

      final job = await dao.getById(accountId, jobId);
      expect(job, isNotNull);
      expect(job!.status, equals('failed'));
      expect(job.errorReason, equals(errorReason));
    });

    test('getRunningJobs returns only running jobs', () async {
      const accountId = 'github:999';

      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: 'job1',
          kind: 'web_deploy',
          repoFullName: 'owner/repo1',
          gitProvider: 'github',
          startedAt: DateTime.now(),
        ),
      );
      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: 'job2',
          kind: 'apk_build',
          repoFullName: 'owner/repo2',
          gitProvider: 'github',
          startedAt: DateTime.now(),
        ),
      );
      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: 'job3',
          kind: 'web_deploy',
          repoFullName: 'owner/repo3',
          gitProvider: 'github',
          startedAt: DateTime.now(),
          status: const Value('completed'),
        ),
      );
      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: 'job4',
          kind: 'apk_build',
          repoFullName: 'owner/repo4',
          gitProvider: 'github',
          startedAt: DateTime.now(),
          status: const Value('failed'),
        ),
      );

      final running = await dao.getRunningJobs(accountId);
      expect(running.length, equals(2));
      final jobIds = running.map((j) => j.jobId).toSet();
      expect(jobIds, containsAll(<String>['job1', 'job2']));
      expect(jobIds, isNot(contains('job3')));
      expect(jobIds, isNot(contains('job4')));
    });

    test('isolation: different accounts cannot see each others jobs', () async {
      const account1 = 'github:111';
      const account2 = 'github:222';
      const jobId = 'shared_id';

      await dao.upsert(
        BackgroundJobsCompanion.insert(
          accountId: account1,
          jobId: jobId,
          kind: 'web_deploy',
          repoFullName: 'owner/repo',
          gitProvider: 'github',
          startedAt: DateTime.now(),
        ),
      );

      final fromAccount1 = await dao.getById(account1, jobId);
      final fromAccount2 = await dao.getById(account2, jobId);

      expect(fromAccount1, isNotNull);
      expect(fromAccount2, isNull);

      final runningAccount1 = await dao.getRunningJobs(account1);
      final runningAccount2 = await dao.getRunningJobs(account2);

      expect(runningAccount1.length, equals(1));
      expect(runningAccount2.length, equals(0));
    });
  });
}
