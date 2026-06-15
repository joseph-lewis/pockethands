// T-C1 build-gate smoke test for the offline cache database (PRD §4.1).
//
// Proves the drift-generated code compiles and the `cache_meta` table round-trips
// through an in-memory sqlite3 instance. No feature tables exist yet (those land
// in T-C3) — this only guards the native-dep foundation.
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('schema is at version 8 (install-deploy-appbar PRD tasks added '
      'installed_targets + background_jobs tables)', () {
    expect(db.schemaVersion, 8);
  });

  test('v6 offline_edit_repos table exists and round-trips a row', () async {
    await db.into(db.offlineEditRepos).insert(
          const OfflineEditReposCompanion(
            accountId: Value('acct-1'),
            repoKey: Value('github:owner/repo'),
            rootPath: Value('/tmp/wc/owner-repo'),
          ),
        );

    final rows = await db.select(db.offlineEditRepos).get();

    expect(rows, hasLength(1));
    expect(rows.single.accountId, 'acct-1');
    expect(rows.single.repoKey, 'github:owner/repo');
    expect(rows.single.rootPath, '/tmp/wc/owner-repo');
    // Column defaults from the v6 table definition.
    expect(rows.single.fileCount, 0);
    expect(rows.single.bytes, 0);
    expect(rows.single.status, 'ready');
  });

  test('cache_meta round-trips a key/value row', () async {
    await db.into(db.cacheMeta).insert(
          const CacheMetaCompanion(
            key: Value('schema_seed'),
            value: Value('ok'),
          ),
        );

    final rows = await db.select(db.cacheMeta).get();

    expect(rows, hasLength(1));
    expect(rows.single.key, 'schema_seed');
    expect(rows.single.value, 'ok');
    expect(rows.single.updatedAt, isNull);
  });

  test('cache_meta upserts on the primary key', () async {
    await db.into(db.cacheMeta).insertOnConflictUpdate(
          const CacheMetaCompanion(key: Value('k'), value: Value('first')),
        );
    await db.into(db.cacheMeta).insertOnConflictUpdate(
          const CacheMetaCompanion(key: Value('k'), value: Value('second')),
        );

    final rows = await db.select(db.cacheMeta).get();

    expect(rows, hasLength(1));
    expect(rows.single.value, 'second');
  });
}
