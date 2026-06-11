// Background jobs provider (PRD §3.B1) — persists build/deploy jobs
// that run after dismissing the sheet. Account-scoped.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/cache/app_database.dart';

/// Provider for the BackgroundJobs DAO.
final backgroundJobsDaoProvider =
    Provider<BackgroundJobsDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return db.backgroundJobsDao;
});

/// Helper to register a background job when "Run in background" is tapped.
Future<void> registerBackgroundJob(
  WidgetRef ref,
  String accountId,
  String jobId,
  String kind,
  String repoFullName,
  String gitProvider, {
  String? gitRef,
  String? moduleDir,
}) {
  return ref.read(backgroundJobsDaoProvider).upsert(
        BackgroundJobsCompanion.insert(
          accountId: accountId,
          jobId: jobId,
          kind: kind,
          repoFullName: repoFullName,
          gitProvider: gitProvider,
          ref: Value(gitRef),
          moduleDir: Value(moduleDir),
          startedAt: DateTime.now(),
        ),
      );
}
