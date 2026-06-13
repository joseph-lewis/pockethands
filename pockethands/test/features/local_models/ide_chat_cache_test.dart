import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

void main() {
  test('insert and read back ide_chat_cache row', () async {
    final db = AppDatabase(NativeDatabase.memory());
    // Schema aligned with the IdeChatCache table (v7/D4.1): DateTime
    // `updatedAt` + `cachedAt`, not the earlier int `lastUpdatedAt`/`fetchedAt`
    // the stale test referenced (fixed during the 2026-06-13 merge).
    // Use LOCAL DateTimes: Drift's dateTime() column round-trips via
    // millisecondsSinceEpoch and reconstructs a LOCAL DateTime, so an isUtc
    // value would compare unequal across the storage boundary.
    final updated = DateTime.fromMillisecondsSinceEpoch(1000);
    final cached = DateTime.fromMillisecondsSinceEpoch(2000);
    await db.into(db.ideChatCache).insert(
          IdeChatCacheCompanion.insert(
            id: '123',
            accountId: 'a1',
            title: const Value('T'),
            transcriptJson: '{}',
            updatedAt: updated,
            cachedAt: cached,
          ),
        );
    final row = await (db.select(db.ideChatCache)
          ..where((t) => t.id.equals('123')))
        .getSingle();
    expect(row.id, '123');
    expect(row.accountId, 'a1');
    expect(row.title, 'T');
    expect(row.updatedAt, updated);
    expect(row.transcriptJson, '{}');
    expect(row.cachedAt, cached);
    await db.close();
  });
}
