import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

void main() {
  test('insert and read back ide_chat_cache row', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.into(db.ideChatCache).insert(
          IdeChatCacheCompanion.insert(
            id: '123',
            accountId: 'a1',
            title: 'T',
            lastUpdatedAt: 1000,
            transcriptJson: '{}',
            fetchedAt: 2000,
          ),
        );
    final row = await (db.select(db.ideChatCache)
          ..where((t) => t.id.equals('123')))
        .getSingle();
    expect(row.id, '123');
    expect(row.accountId, 'a1');
    expect(row.title, 'T');
    expect(row.lastUpdatedAt, 1000);
    expect(row.transcriptJson, '{}');
    expect(row.fetchedAt, 2000);
    await db.close();
  });
}
