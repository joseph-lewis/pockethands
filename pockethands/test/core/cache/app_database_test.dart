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

  test('schema is at version 5 (Offline-Ask T-L6 added local_conversations + '
      'local_events)', () {
    expect(db.schemaVersion, 5);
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
